import Foundation

enum LocalContent {
    static func clean(_ html: String) -> String {
        let breaks = html.replacingOccurrences(of: #"(?i)<\s*(?:br\b[^>]*|/\s*(?:p|li|div|h[1-6]))\s*>"#,
                                               with: "\n", options: .regularExpression)
        let text = breaks.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        return Transfer.entities(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func page(_ html: String, source: URL? = nil, at date: Date) throws -> Item {
        guard html.range(of: #"(?i)<(?:html|head|body|title|meta|article|script)\b"#, options: .regularExpression) != nil else {
            throw RevisitError.invalidFile
        }
        let metadata = meta(html)
        let structured = jsonLD(html)
        let article = structured.first { types($0).contains(where: { $0.contains("article") || $0.contains("posting") }) }
        let headTitle = captures(#"(?is)<title\b[^>]*>(.*?)</title\s*>"#, html).first
        let title = cleanedFirst([metadata["og:title"], metadata["twitter:title"], article?["headline"] as? String,
                                  headTitle, structured.lazy.compactMap { $0["name"] as? String }.first])
        let linkTags = captures(#"(?is)(<link\b[^>]*>)"#, html)
        let canonical = linkTags.first { Transfer.attribute("rel", in: $0)?.lowercased() == "canonical" }
            .flatMap { Transfer.attribute("href", in: $0) }
        let url = source ?? [metadata["og:url"], canonical, article?["url"] as? String]
            .compactMap { $0.flatMap { Item.webURL(Transfer.entities($0)) } }.first

        let relevant = captures(#"(?is)<article\b[^>]*>(.*?)</article\s*>"#, html).first
            ?? captures(#"(?is)<main\b[^>]*>(.*?)</main\s*>"#, html).first
            ?? captures(#"(?is)<body\b[^>]*>(.*?)</body\s*>"#, html).first
        let body = relevant.map {
            clean($0.replacingOccurrences(of: #"(?is)<(script|style|nav|footer|noscript|template)\b[^>]*>.*?</\1\s*>"#,
                                         with: "", options: .regularExpression))
        } ?? ""
        let description = cleanedFirst([metadata["og:description"], metadata["twitter:description"],
                                        metadata["description"], article?["description"] as? String])
        let rawBody = cleanedFirst([article?["articleBody"] as? String, body])
        let text = CaptureText.clipped([description, rawBody].filter { !$0.isEmpty }.joined(separator: "\n\n"), bytes: 160_000)
        guard url != nil || !text.isEmpty || !title.isEmpty else { throw RevisitError.invalidFile }
        let shortTitle = CaptureText.clipped(title, bytes: 8_192)
        var item = url.map { Item.link($0, title: shortTitle, text: text, date: date) }
            ?? Item(kind: .text, title: shortTitle, text: text.isEmpty ? title : text, savedAt: date)
        item.recipe = structured.lazy.compactMap { recipeJSON($0) }.first ?? recipe(in: text)
        item.place = structured.lazy.compactMap { placeJSON($0) }.first ?? place(in: text, url: item.sourceURL)
        apply(to: &item)
        return item
    }

    static func apply(to item: inout Item) {
        if item.sourceURL != nil, item.title.isEmpty || item.title == item.sourceURL?.host {
            let heading = lines(item.text).first { !$0.localizedCaseInsensitiveContains("http") && $0.count >= 4 }
            if let heading {
                item.title = CaptureText.clipped(heading, bytes: 400)
                item.titleIsInferred = true
            }
        }
        if item.recipe == nil { item.recipe = recipe(in: item.text) }
        if item.place == nil { item.place = place(in: item.text, url: item.sourceURL) }
        if item.manualGroup != true {
            if item.recipe != nil { item.group = BuiltIn.recipe.rawValue }
            else if item.place != nil { item.group = BuiltIn.place.rawValue }
        }
    }

    static func enrich(_ target: inout Item, from incoming: Item) {
        if target.title.isEmpty || target.title == target.sourceURL?.host
            || (target.titleIsInferred == true && incoming.titleIsInferred != true && !incoming.title.isEmpty) {
            target.title = incoming.title
            target.titleIsInferred = incoming.titleIsInferred
        }
        if incoming.text.utf8.count > target.text.utf8.count { target.text = incoming.text }
        if target.recipe == nil { target.recipe = incoming.recipe }
        if target.place == nil { target.place = incoming.place }
        apply(to: &target)
    }

    static func summary(_ item: Item) -> String? {
        let candidates = lines(item.text).filter { $0 != item.title && !$0.hasPrefix("http") }
        let useful = candidates.isEmpty && item.text == item.title && item.text.count > 35 ? [item.text] : candidates
        let text = useful.prefix(3).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return text.count > 320 ? String(text.prefix(320)) + "…" : text
    }

    static func recipe(in text: String) -> SavedRecipe? {
        let ingredientKeys = ["ingredients", "ingredient", "食材", "用料", "原料", "材料"]
        let instructionKeys = ["instructions", "directions", "method", "steps", "做法", "步驟", "步骤", "作り方", "手順"]
        var ingredients: [String] = []
        var steps: [String] = []
        var section = 0
        for line in lines(text).prefix(200) {
            let key = line.components(separatedBy: CharacterSet(charactersIn: ":：（(")).first?
                .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            if ingredientKeys.contains(key) { section = 1; continue }
            if instructionKeys.contains(key) { section = 2; continue }
            let content = line.replacingOccurrences(of: #"^\s*(?:[-•*]\s*|\d{1,2}[.)、]\s*)"#,
                                                    with: "", options: .regularExpression)
            if !content.isEmpty {
                if section == 1 { ingredients.append(CaptureText.clipped(content, bytes: 4_000)) }
                if section == 2 { steps.append(CaptureText.clipped(content, bytes: 4_000)) }
            }
        }
        let recipe = SavedRecipe(ingredients: Array(ingredients.prefix(80)), steps: Array(steps.prefix(80)))
        return recipe.valid ? recipe : nil
    }

    static func place(in text: String, url: URL?) -> SavedPlace? {
        if let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let host = (parts.host ?? "").lowercased()
            let maps = host == "maps.apple.com" || host == "maps.google.com"
                || ((host == "google.com" || host == "www.google.com") && parts.path.hasPrefix("/maps"))
            if maps {
                let queries = parts.queryItems ?? []
                let candidates = ["ll", "coordinate", "query", "q", "destination", "daddr", "address"]
                    .compactMap { key in queries.first(where: { $0.name == key })?.value }
                let pathCoordinates = captures(#"/@([+-]?\d+(?:\.\d+)?,[+-]?\d+(?:\.\d+)?)"#, parts.path)
                let name = candidates.first { coordinates($0) == nil }
                    ?? captures(#"/place/([^/]+)"#, parts.path).first?.replacingOccurrences(of: "+", with: " ")
                for candidate in candidates + pathCoordinates {
                    if let saved = coordinates(candidate, label: name) { return saved }
                }
                if let name, !name.isEmpty { return SavedPlace(label: CaptureText.clipped(name, bytes: 2_000)) }
            }
        }
        if let explicit = captures(#"(?m)^\s*(?:📍\s*|(?:地址|地點|地点|住所|Address|Location)\s*[:：]\s*)([^\r\n]+)"#,
                                   text, options: [.caseInsensitive]).first {
            let label = CaptureText.clipped(explicit, bytes: 2_000)
            return coordinates(label) ?? SavedPlace(label: label)
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue),
              let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return SavedPlace(label: CaptureText.clipped(String(text[range]), bytes: 2_000))
    }

    private static func coordinates(_ value: String, label: String? = nil) -> SavedPlace? {
        let pair = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard pair.count == 2, value.split(separator: ",", omittingEmptySubsequences: false).count == 2 else { return nil }
        let place = SavedPlace(label: CaptureText.clipped(label ?? value, bytes: 2_000), latitude: pair[0], longitude: pair[1])
        return place.valid ? place : nil
    }

    private static func placeJSON(_ object: [String: Any]) -> SavedPlace? {
        let address = object["address"] as? [String: Any]
        let label = cleanedFirst([address.map { value in
            ["streetAddress", "addressLocality", "addressRegion", "postalCode", "addressCountry"]
                .compactMap { value[$0] as? String }.joined(separator: ", ")
        }, object["address"] as? String, object["name"] as? String])
        if let geo = object["geo"] as? [String: Any],
           let lat = (geo["latitude"] as? NSNumber)?.doubleValue ?? (geo["latitude"] as? String).flatMap({ Double($0) }),
           let lon = (geo["longitude"] as? NSNumber)?.doubleValue ?? (geo["longitude"] as? String).flatMap({ Double($0) }) {
            return coordinates("\(lat),\(lon)", label: label.isEmpty ? nil : label)
        }
        guard object["address"] != nil || types(object).contains(where: { ["place", "restaurant", "localbusiness"].contains($0) }),
              !label.isEmpty else { return nil }
        return SavedPlace(label: CaptureText.clipped(label, bytes: 2_000))
    }

    private static func recipeJSON(_ object: [String: Any]) -> SavedRecipe? {
        guard types(object).contains("recipe") else { return nil }
        let ingredients = (object["recipeIngredient"] as? [String] ?? []).map(clean)
        func instructions(_ value: Any, depth: Int) -> [String] {
            guard depth < 8 else { return [] }
            if let text = value as? String { return lines(clean(text)) }
            if let items = value as? [Any] { return items.prefix(80).flatMap { instructions($0, depth: depth + 1) } }
            if let node = value as? [String: Any] {
                if let steps = node["itemListElement"] { return instructions(steps, depth: depth + 1) }
                return [cleanedFirst([node["text"] as? String, node["name"] as? String])]
            }
            return []
        }
        let steps = object["recipeInstructions"].map { instructions($0, depth: 0) } ?? []
        let bounded: ([String]) -> [String] = { list in
            list.filter { !$0.isEmpty }.prefix(80).map { CaptureText.clipped($0, bytes: 4_000) }
        }
        let recipe = SavedRecipe(ingredients: bounded(ingredients), steps: bounded(steps))
        return recipe.valid ? recipe : nil
    }

    private static func jsonLD(_ html: String) -> [[String: Any]] {
        let scripts = captures(#"(?is)(<script\b[^>]*>.*?</script\s*>)"#, html)
        var result: [[String: Any]] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 8, result.count < 200 else { return }
            if let objects = value as? [Any] {
                for object in objects.prefix(200) { visit(object, depth: depth + 1) }
            } else if let object = value as? [String: Any] {
                result.append(object)
                for key in ["@graph", "mainEntity", "location"] {
                    if let nested = object[key] { visit(nested, depth: depth + 1) }
                }
            }
        }
        for script in scripts.prefix(100) {
            guard let openingEnd = script.firstIndex(of: ">"),
                  let closing = script.range(of: "</script", options: [.caseInsensitive, .backwards]),
                  Transfer.attribute("type", in: String(script[..<openingEnd]))?.lowercased() == "application/ld+json",
                  let value = try? JSONSerialization.jsonObject(with: Data(script[script.index(after: openingEnd)..<closing.lowerBound].utf8))
            else { continue }
            visit(value, depth: 0)
        }
        return result
    }

    private static func types(_ object: [String: Any]) -> [String] {
        (object["@type"] as? [String] ?? (object["@type"] as? String).map { [$0] } ?? [])
            .map { $0.split(separator: "/").last?.lowercased() ?? $0.lowercased() }
    }

    private static func meta(_ html: String) -> [String: String] {
        var result: [String: String] = [:]
        for tag in captures(#"(?is)(<meta\b(?:"[^"]*"|'[^']*'|[^'">])*>)"#, html).prefix(200) {
            guard let name = Transfer.attribute("property", in: tag) ?? Transfer.attribute("name", in: tag),
                  let value = Transfer.attribute("content", in: tag), !value.isEmpty else { continue }
            result[name.lowercased()] = value
        }
        return result
    }

    private static func cleanedFirst(_ values: [String?]) -> String {
        values.compactMap { $0.map(clean) }.first { !$0.isEmpty } ?? ""
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func captures(_ pattern: String, _ value: String, options: NSRegularExpression.Options = []) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        return expression.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap {
            Range($0.range(at: 1), in: value).map { String(value[$0]) }
        }
    }
}
