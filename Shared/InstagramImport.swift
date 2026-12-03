import Compression
import Foundation

enum InstagramImport {
    private static let filenames = ["saved_posts.json", "saved_posts.html", "saved_media.json", "saved_media.html"]

    static func archive(_ url: URL, at date: Date) throws -> ImportPreview {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size >= 22 else { throw RevisitError.invalidFile }
        let tailSize = Int(min(size, 65_557))
        let tail = try read(handle, at: size - UInt64(tailSize), count: tailSize)
        guard let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
            tail.zipNumber($0, 4) == 0x06054b50 && $0 + 22 + tail.zipNumber($0 + 20, 2) == tail.count
        }), tail.zipNumber(end + 4, 4) == 0 else { throw RevisitError.invalidFile }
        let entries = tail.zipNumber(end + 10, 2)
        let directorySize = tail.zipNumber(end + 12, 4)
        let directoryStart = UInt64(tail.zipNumber(end + 16, 4))
        guard entries == tail.zipNumber(end + 8, 2), entries < 65_535,
              directorySize <= Transfer.importLimit, directoryStart + UInt64(directorySize) <= size - UInt64(tailSize - end) else {
            throw RevisitError.tooLarge
        }
        let directory = try read(handle, at: directoryStart, count: directorySize)
        var offset = 0
        var documents: [(name: String, flags: Int, method: Int, crc: Int, size: Int, packed: Int, local: UInt64)] = []
        for _ in 0..<entries {
            guard directory.count - offset >= 46, directory.zipNumber(offset, 4) == 0x02014b50 else {
                throw RevisitError.invalidFile
            }
            let nameLength = directory.zipNumber(offset + 28, 2)
            let end = offset + 46 + nameLength
            let next = end + directory.zipNumber(offset + 30, 2) + directory.zipNumber(offset + 32, 2)
            guard next <= directory.count else { throw RevisitError.invalidFile }
            let path = String(decoding: directory[(offset + 46)..<end], as: UTF8.self)
            let name = path.split(separator: "/").last.map(String.init)?.lowercased() ?? ""
            if filenames.contains(name), !path.hasPrefix("/"), !path.contains("\\"),
               !path.split(separator: "/").contains("..") {
                guard documents.count < 32 else { throw RevisitError.tooLarge }
                documents.append((name, directory.zipNumber(offset + 8, 2), directory.zipNumber(offset + 10, 2),
                                  directory.zipNumber(offset + 16, 4), directory.zipNumber(offset + 24, 4),
                                  directory.zipNumber(offset + 20, 4), UInt64(directory.zipNumber(offset + 42, 4))))
            }
            offset = next
        }
        guard !documents.isEmpty else { throw RevisitError.invalidFile }
        var result = ImportPreview(candidates: [], invalid: 0)
        var total = 0
        for entry in documents.sorted(by: { $0.name.hasSuffix(".json") && !$1.name.hasSuffix(".json") }) {
            guard entry.flags & 1 == 0, entry.packed <= Transfer.importLimit,
                  entry.size <= Transfer.importLimit - total, entry.local + 30 <= directoryStart else {
                throw RevisitError.tooLarge
            }
            let header = try read(handle, at: entry.local, count: 30)
            guard header.zipNumber(0, 4) == 0x04034b50, header.zipNumber(8, 2) == entry.method else {
                throw RevisitError.invalidFile
            }
            let start = entry.local + 30 + UInt64(header.zipNumber(26, 2) + header.zipNumber(28, 2))
            guard start + UInt64(entry.packed) <= directoryStart else { throw RevisitError.invalidFile }
            let packed = try read(handle, at: start, count: entry.packed)
            let content = try unpack(packed, method: entry.method, size: entry.size)
            guard Self.crc(content) == UInt32(entry.crc) else { throw RevisitError.invalidFile }
            let preview = try Transfer.preview(content, as: .instagram, at: date)
            result.candidates += preview.candidates
            result.invalid += preview.invalid
            total += entry.size
            guard result.candidates.count + result.invalid <= Transfer.rowLimit else { throw RevisitError.tooLarge }
        }
        return result
    }

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw RevisitError.invalidFile }
        return data
    }

    private static func unpack(_ packed: Data, method: Int, size: Int) throws -> Data {
        if method == 0, packed.count == size { return packed }
        guard method == 8, size > 0, !packed.isEmpty else { throw RevisitError.invalidFile }
        let capacity = size + 1
        var bytes = Data(count: capacity)
        let written = bytes.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) -> Int in
            packed.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Int in
                guard let out = output.bindMemory(to: UInt8.self).baseAddress,
                      let source = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(out, capacity, source, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw RevisitError.invalidFile }
        return Data(bytes.prefix(written))
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { crc, _ in
            (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0)
        }
    }

    private static func crc(_ data: Data) -> UInt32 {
        data.reduce(0xffff_ffff) { crc, byte in
            (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xff)]
        } ^ 0xffff_ffff
    }

    static func document(_ text: String, at date: Date) throws -> ImportPreview {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.hasPrefix("<") { return try html(input, at: date) }
        let data = Data(input.utf8)
        let root = try JSONSerialization.jsonObject(with: data)
        let rows: [[String: Any]]
        if let object = root as? [String: Any], let posts = object["saved_saved_media"] as? [[String: Any]] {
            rows = posts
        } else if let object = root as? [String: Any], object["string_map_data"] is [String: Any] {
            rows = [object]
        } else if let posts = root as? [[String: Any]], posts.isEmpty || posts.contains(where: { $0["string_map_data"] != nil }) {
            rows = posts
        } else {
            throw RevisitError.invalidFile
        }
        guard rows.count <= Transfer.rowLimit else { throw RevisitError.tooLarge }
        var preview = ImportPreview(candidates: [], invalid: 0)
        for row in rows {
            let map = row["string_map_data"] as? [String: Any] ?? [:]
            let entry = (map["Saved on"] as? [String: Any]) ?? map.keys.sorted().lazy
                .compactMap { map[$0] as? [String: Any] }.first { $0["href"] is String }
            let seconds = (entry?["timestamp"] as? NSNumber)?.doubleValue
            let saved = seconds.flatMap { $0.isFinite && $0 > 0 && $0 <= date.timeIntervalSince1970
                ? Date(timeIntervalSince1970: $0) : nil }
            let title = row["title"] as? String ?? entry?["value"] as? String ?? ""
            add(entry?["href"] as? String ?? "", title: title, saved: saved, fallback: date, into: &preview)
        }
        return preview
    }

    private static func html(_ input: String, at date: Date) throws -> ImportPreview {
        let regex = try NSRegularExpression(pattern: #"(?is)<a\b([^>]*)>(.*?)</a\s*>"#)
        let source = input as NSString
        let hits = regex.matches(in: input, range: NSRange(location: 0, length: source.length))
        guard hits.count <= Transfer.rowLimit else { throw RevisitError.tooLarge }
        let datePattern = try NSRegularExpression(pattern: #"(?i)\b[a-z]{3,9} \d{1,2}, \d{4}(?: \d{1,2}:\d{2}(?::\d{2})? [ap]m)?\b|\b\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2}(?::\d{2})?Z?)?\b"#)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        var result = ImportPreview(candidates: [], invalid: 0)
        for (index, hit) in hits.enumerated() {
            guard let href = Transfer.attribute("href", in: source.substring(with: hit.range(at: 1))),
                  let url = postURL(Transfer.entities(href)) else { continue }
            let start = NSMaxRange(hit.range)
            let next = index + 1 < hits.count ? hits[index + 1].range.location : source.length
            let context = LocalContent.clean(source.substring(with: NSRange(location: start, length: min(next - start, 1_200))))
            let found = datePattern.firstMatch(in: context, range: NSRange(context.startIndex..., in: context))
                .flatMap { Range($0.range, in: context) }.map { String(context[$0]) }
            let saved = found.flatMap { value in
                ["MMM d, yyyy h:mm:ss a", "MMM d, yyyy h:mm a", "MMM d, yyyy",
                 "yyyy-MM-dd'T'HH:mm:ssX", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"].lazy
                    .compactMap { format -> Date? in
                        formatter.dateFormat = format
                        return formatter.date(from: value)
                    }.first
            }.flatMap { $0 <= date ? $0 : nil }
            add(url.absoluteString, title: LocalContent.clean(source.substring(with: hit.range(at: 2))),
                saved: saved, fallback: date, into: &result)
        }
        guard !result.candidates.isEmpty || input.localizedCaseInsensitiveContains("saved posts") else {
            throw RevisitError.invalidFile
        }
        return result
    }

    private static func postURL(_ value: String) -> URL? {
        guard let url = Item.webURL(value), let host = url.host?.lowercased(),
              host == "instagram.com" || host.hasSuffix(".instagram.com"),
              let kind = url.path.split(separator: "/").first, ["p", "reel", "reels", "tv"].contains(kind),
              url.path.split(separator: "/").count >= 2 else { return nil }
        return url
    }

    private static func add(_ href: String, title: String, saved: Date?, fallback: Date, into preview: inout ImportPreview) {
        guard let url = postURL(href) else { preview.invalid += 1; return }
        var item = Item.link(url, title: CaptureText.clipped(title, bytes: 8_192), date: saved ?? fallback)
        item.importedWithoutDate = saved == nil
        if item.valid { preview.candidates.append(item) } else { preview.invalid += 1 }
    }
}

private extension Data {
    func zipNumber(_ offset: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | (Int(self[startIndex + offset + $1]) << ($1 * 8)) }
    }
}
