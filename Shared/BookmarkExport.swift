import Foundation

enum BookmarkFormat: Equatable {
    case html, csv

    var suffix: String { self == .html ? "html" : "csv" }

    func data(_ items: [Item]) -> Data {
        let active = CollectionActions.ordered(items.filter { $0.trashedAt == nil })
        switch self {
        case .html:
            let groups = Dictionary(grouping: active.filter { $0.sourceURL != nil }) { $0.group ?? BuiltIn.other.rawValue }
            var output = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
            <TITLE>Saved &amp; Revisit</TITLE>
            <H1>Saved &amp; Revisit</H1>
            <DL><p>
            """
            for name in groups.keys.sorted() {
                output += "\n<DT><H3>" + Self.escape(BuiltIn(rawValue: name)?.title ?? name) + "</H3>\n<DL><p>"
                for item in groups[name] ?? [] {
                    guard let url = item.sourceURL else { continue }
                    let seconds = String(format: "%.0f", item.savedAt.timeIntervalSince1970.rounded(.down))
                    output += "\n<DT><A HREF=\"" + Self.escape(url.absoluteString) + "\" ADD_DATE=\"" + seconds
                        + "\">" + Self.escape(item.displayTitle) + "</A>"
                }
                output += "\n</DL><p>"
            }
            return Data((output + "\n</DL><p>\n").utf8)
        case .csv:
            let formatter = ISO8601DateFormatter()
            var rows = ["Title,URL,Group,Tags,Saved at,Text,Note,Filename"]
            for item in active {
                let group = item.group ?? BuiltIn.other.rawValue
                let values = [item.displayTitle, item.sourceURL?.absoluteString ?? "", BuiltIn(rawValue: group)?.title ?? group,
                              (item.tags ?? []).joined(separator: ", "), formatter.string(from: item.savedAt),
                              item.text, item.note ?? "", item.file?.name ?? ""]
                rows.append(values.map(Self.cell).joined(separator: ","))
            }
            return Data(("\u{FEFF}" + rows.joined(separator: "\r\n") + "\r\n").utf8)
        }
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func cell(_ value: String) -> String {
        let first = value.drop(while: \.isWhitespace).first
        let formula = first.map { "=+-@".contains($0) } ?? false
        return "\"" + (formula ? "'" : "") + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
