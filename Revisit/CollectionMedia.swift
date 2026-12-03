import Foundation
import NaturalLanguage
import UIKit
import Vision

enum CollectionShare {
    static func text(_ item: Item) -> String {
        var seen = Set<String>()
        return [item.displayTitle, item.text, item.note ?? "", item.sourceURL?.absoluteString ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n\n")
    }

    static func folder(_ name: String, state: Library, repository: Repository) throws -> Data {
        var shared = Library()
        shared.items = CollectionActions.ordered(state.activeItems.filter { state.group($0) == name }).map {
            var item = $0
            item.action = nil
            item.actionAt = nil
            item.laterUntil = nil
            item.pinnedAt = nil
            item.reminder = nil
            return item
        }
        guard !shared.items.isEmpty else { throw RevisitError.empty }
        if BuiltIn(rawValue: name) == nil { shared.groups = [name] }
        return try Transfer.backup(from: shared, repository: repository, folder: true)
    }

    static func temporary(_ data: Data, name: String) throws -> URL {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("RevisitShares", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let old = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])
        for entry in old where ((try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .now)
            < Date.now.addingTimeInterval(-86_400) {
            try? manager.removeItem(at: entry)
        }
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name, isDirectory: false)
        try data.write(to: url, options: .atomic)
        return url
    }
}

enum LinkCode {
    static func url(_ message: String?) -> URL? {
        guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines),
              message.utf8.count <= 16_384, !message.contains(where: \.isWhitespace) else { return nil }
        return Item.webURL(message)
    }

    static func read(_ data: Data) throws -> URL? {
        guard data.count <= JPEG.maximumInput else { throw RevisitError.tooLarge }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(data: data).perform([request])
        return (request.results ?? []).lazy.compactMap { url($0.payloadStringValue) }.first
    }
}

struct CollectionAnswer: Identifiable {
    let source: Item
    let quote: String
    var id: UUID { source.id }
}

enum CollectionQuestions {
    private static let stop: Set<String> = Set(("""
    what how which when where why is are did does do it i my me find about the a an can you to for in of some with show saved
    的 了 是 我 有 哪 哪些 什么 什麼 怎麼 怎么 如何 請 请 幫 帮 找 哪裡 哪里 收藏 こと もの どこ 何 です ます の を に が は いつ どう
    """).split(whereSeparator: \.isWhitespace).map(String.init))

    static func answer(_ question: String, items: [Item], repository: Repository? = nil,
                       cancelled: () -> Bool = { false }) -> [CollectionAnswer] {
        let query = CaptureText.clipped(question, bytes: 600)
        let words = Set(tokens(query)).subtracting(stop)
        let lowered = query.lowercased()
        let wantsPlace = ["where", "address", "地址", "どこ", "哪裡", "哪里", "在哪", "住所"].contains { lowered.contains($0) }
        let wantsRecipe = ["ingredient", "recipe", "step", "食材", "材料", "做法", "レシピ", "作り方"].contains { lowered.contains($0) }
        guard !words.isEmpty || wantsPlace || wantsRecipe else { return [] }
        let embedding = NLLanguageRecognizer.dominantLanguage(for: query).flatMap { NLEmbedding.sentenceEmbedding(for: $0) }
        var hits: [(answer: CollectionAnswer, score: Int)] = []
        for item in items where item.trashedAt == nil {
            if cancelled() { return [] }
            let saved = [item.title, item.note ?? "", item.text, (item.tags ?? []).joined(separator: " "),
                         item.place?.label ?? "", item.sourceURL?.host ?? ""].joined(separator: " ")
            let base = Set(tokens(CaptureText.clipped(saved, bytes: 32_000)))
            let image = repository.map { TextSearch.recognized(item, repository: $0) } ?? ""
            let overlap = words.intersection(base.union(tokens(image))).count
            let place = item.place?.label
            let ingredients = item.recipe?.ingredients.joined(separator: " · ")
            let steps = item.recipe?.steps.joined(separator: "\n")
            let asksSteps = ["step", "做法", "歩", "步骤", "步驟", "作り方"].contains { lowered.contains($0) }
            let inferred = wantsPlace ? place : (wantsRecipe ? (asksSteps ? steps : ingredients) : nil)
            let threshold = words.count >= 4 ? 2 : 1
            guard overlap >= threshold || (inferred != nil && words.subtracting(intentWords).isEmpty) else { continue }
            let body = [item.text, item.note ?? "", image].filter { !$0.isEmpty }.joined(separator: "\n")
            let ranked = sentences(body).map { sentence -> (String, Int) in
                let matches = words.intersection(tokens(sentence)).count
                guard matches > 0, let embedding else { return (sentence, matches * 10) }
                let distance = embedding.distance(between: query, and: String(sentence.prefix(500)), distanceType: .cosine)
                let similarity = distance.isFinite ? max(0, min(1, 1 - distance)) : 0
                return (sentence, matches * 10 + Int(similarity * 8))
            }
            let evidence = ranked.max { $0.1 < $1.1 }?.0
            let quote = inferred ?? evidence ?? item.displayTitle
            hits.append((CollectionAnswer(source: item, quote: String(quote.prefix(600))), overlap * 4 + (inferred == nil ? 0 : 3)))
        }
        return hits.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.answer.source.savedAt != $1.answer.source.savedAt { return $0.answer.source.savedAt > $1.answer.source.savedAt }
            return $0.answer.id.uuidString < $1.answer.id.uuidString
        }.prefix(4).map(\.answer)
    }

    private static let intentWords: Set<String> = ["address", "location", "recipe", "recipes", "ingredient", "ingredients",
                                                    "steps", "step", "地址", "住所", "食材", "材料", "做法", "レシピ", "作り方"]

    private static func tokens(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).map {
            CollectionActions.tagKey(String(text[$0]))
        }.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
    }

    private static func sentences(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).prefix(200).flatMap { line -> [String] in
            let clip = String(line.prefix(4_000))
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = clip
            return tokenizer.tokens(for: clip.startIndex..<clip.endIndex).map { String(clip[$0]) }
        }
    }
}
