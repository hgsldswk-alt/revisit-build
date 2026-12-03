import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct IncomingItem {
    var item: Item
    var image: Data?
    var file: Data? = nil
}

enum JPEG {
    static let maximumEdge = 2048
    static let maximumInput = 64 * 1024 * 1024

    static func prepare(_ data: Data) throws -> Data {
        guard data.count <= maximumInput else { throw RevisitError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumEdge
              ] as CFDictionary) else { throw RevisitError.invalidImage }
        let buffer = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw RevisitError.invalidImage }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw RevisitError.invalidImage }
        return buffer as Data
    }

    static func valid(_ data: Data) -> Bool {
        guard data.count <= 12 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), type as String == UTType.jpeg.identifier,
              let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = details[kCGImagePropertyPixelWidth] as? Int,
              let height = details[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...maximumEdge).contains(width) && (1...maximumEdge).contains(height)
            && CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}

struct Repository {
    static let group = "group.com.hgsldswk.revisit"
    static let widgetKind = "RevisitWidget"
    let root: URL
    private let files = FileManager.default
    private var ledger: URL { root.appendingPathComponent("Library.json") }
    private var widgetLedger: URL { root.appendingPathComponent("Widget.json") }
    private var inbox: URL { root.appendingPathComponent("Incoming", isDirectory: true) }
    private var attachments: URL { root.appendingPathComponent("Attachments", isDirectory: true) }

    static func shared() throws -> Self {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw RevisitError.container
        }
        return Self(root: root)
    }

    private func locked<T>(_ work: () throws -> T) throws -> T {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let lockURL = root.appendingPathComponent("Library.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, mode_t(S_IRUSR | S_IWUSR))
        guard descriptor >= 0 else { throw RevisitError.storage }
        defer { _ = close(descriptor) }
        var acquired = false
        for _ in 0..<60 {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { acquired = true; break }
            guard errno == EINTR || errno == EWOULDBLOCK else { throw RevisitError.storage }
            usleep(25_000)
        }
        guard acquired else { throw RevisitError.storage }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try work()
    }

    private func read() throws -> Library {
        guard files.fileExists(atPath: ledger.path) else { return Library() }
        return try JSONDecoder().decode(Library.self, from: Data(contentsOf: ledger))
    }

    private func pending() throws -> [(URL, [Item])] {
        guard files.fileExists(atPath: inbox.path) else { return [] }
        return try files.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0, try JSONDecoder().decode([Item].self, from: Data(contentsOf: $0))) }
    }

    func change<T>(_ update: (inout Library) throws -> T) throws -> (Library, T) {
        try locked {
            var state = try self.read()
            let previous = state
            let batches = try self.pending()
            for (_, items) in batches { state.merge(items, updatingContent: true) }
            let output = try update(&state)
            if state != previous {
                try JSONEncoder().encode(state).write(to: self.ledger, options: .atomic)
                let retained = Set(state.items.flatMap { [$0.attachment, $0.file?.path].compactMap { $0 } })
                for path in Set(previous.items.flatMap({ [$0.attachment, $0.file?.path].compactMap { $0 } }))
                    .subtracting(retained) {
                    if let url = self.assetURL(path) { try? self.files.removeItem(at: url) }
                }
            }
            if state != previous || !self.files.fileExists(atPath: self.widgetLedger.path) {
                self.publishWidget(state)
            }
            for (path, _) in batches { try? self.files.removeItem(at: path) }
            return (state, output)
        }
    }

    private func publishWidget(_ state: Library) {
        do {
            try JSONEncoder().encode(WidgetData(state)).write(to: widgetLedger, options: .atomic)
        } catch {
            try? files.removeItem(at: widgetLedger)
        }
    }

    func readForWidget() throws -> WidgetData {
        try JSONDecoder().decode(WidgetData.self, from: Data(contentsOf: widgetLedger))
    }

    func attachmentURL(_ path: String?) -> URL? {
        guard let path, Item.validAttachment(path) else { return nil }
        return root.appendingPathComponent(path)
    }

    func fileURL(_ file: SavedFile) -> URL? {
        file.valid ? root.appendingPathComponent(file.path) : nil
    }

    private func assetURL(_ path: String) -> URL? {
        attachmentURL(path) ?? fileURL(SavedFile(path: path, name: "Attachment"))
    }

    private func saveJPEG(_ data: Data, path: String) throws {
        guard let destination = attachmentURL(path) else { throw RevisitError.invalidImage }
        try files.createDirectory(at: attachments, withIntermediateDirectories: true)
        if !files.fileExists(atPath: destination.path) {
            try data.write(to: destination, options: .atomic)
        }
    }

    func enqueue(_ values: [IncomingItem]) throws {
        let prepared = try values.map { input -> IncomingItem in
            var input = input
            if let image = input.image {
                let jpeg = try JPEG.prepare(image)
                input.image = jpeg
                input.item.attachment = "Attachments/" + Item.digest(jpeg) + ".jpg"
            }
            if let file = input.file {
                guard !file.isEmpty, file.count <= SavedFile.limit, let asset = input.item.file,
                      asset.path == "Files/" + Item.digest(file) else { throw RevisitError.invalidFile }
            }
            guard input.item.kind != .file || input.file != nil else { throw RevisitError.invalidFile }
            guard input.item.valid else { throw RevisitError.unsupported }
            return input
        }
        guard !prepared.isEmpty else { throw RevisitError.unsupported }
        try locked {
            var known = try self.read()
            for (_, items) in try self.pending() { known.merge(items, updatingContent: true) }
            var indexed = Dictionary(known.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let fresh = prepared.filter { entry in
                if var existing = indexed[entry.item.key] {
                    guard existing.trashedAt == nil else { return false }
                    LocalContent.enrich(&existing, from: entry.item)
                    guard existing != indexed[entry.item.key] else { return false }
                    indexed[entry.item.key] = existing
                } else {
                    indexed[entry.item.key] = entry.item
                }
                return true
            }
            guard !fresh.isEmpty else { return }
            try self.files.createDirectory(at: self.inbox, withIntermediateDirectories: true)
            for entry in fresh {
                if let data = entry.image, let path = entry.item.attachment {
                    try self.saveJPEG(data, path: path)
                }
                if let file = entry.item.file, let data = entry.file {
                    try self.saveFile(data, file: file)
                }
            }
            let batch = self.inbox.appendingPathComponent(UUID().uuidString + ".json")
            try JSONEncoder().encode(fresh.map(\.item)).write(to: batch, options: .atomic)
        }
    }

    func attachmentData(_ path: String) throws -> Data {
        guard let url = assetURL(path) else { throw RevisitError.invalidFile }
        return try Data(contentsOf: url)
    }

    private func saveFile(_ data: Data, file: SavedFile) throws {
        guard let destination = fileURL(file) else { throw RevisitError.invalidFile }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !files.fileExists(atPath: destination.path) { try data.write(to: destination, options: .atomic) }
    }

    func restoreAttachments(_ media: [String: Data], for items: [Item]) throws {
        for name in Set(items.compactMap(\.attachment)) {
            guard let data = media[name] else { throw RevisitError.invalidImage }
            try saveJPEG(data, path: name)
        }
        var paths = Set<String>()
        for file in items.compactMap(\.file) where paths.insert(file.path).inserted {
            guard let data = media[file.path] else { throw RevisitError.invalidFile }
            try saveFile(data, file: file)
        }
    }
}
