import SwiftUI
import UniformTypeIdentifiers
import UIKit
import WidgetKit

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let input = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let screen = ShareScreen(input: input) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        }
        let host = UIHostingController(rootView: screen)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }
}

private struct ShareScreen: View {
    let input: [NSExtensionItem]
    let close: () -> Void
    @State private var saved = false
    @State private var finished = false
    @State private var running = false
    @State private var failure: RevisitError?

    private let ink = Color(red: 38/255, green: 70/255, blue: 83/255)
    private let paper = Color(red: 251/255, green: 247/255, blue: 242/255)

    var body: some View {
        VStack(spacing: 16) {
            if saved {
                Image(systemName: "checkmark.circle.fill").font(.largeTitle).accessibilityHidden(true)
                Text(L.t("capture.saved")).font(.title2.bold()).accessibilityIdentifier("capture.saved")
            } else if let failure {
                Image(systemName: "exclamationmark.circle").font(.largeTitle).accessibilityHidden(true)
                Text(L.t("capture.failed")).font(.title2.bold())
                Text(failure.message).multilineTextAlignment(.center).accessibilityIdentifier("capture.error")
                action("action.retry", id: "capture.retry") { Task { await self.save() } }
                action("action.close", id: "capture.close") { self.finish() }
            } else {
                ProgressView(L.t("capture.saving")).tint(ink).accessibilityIdentifier("capture.saving")
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(paper.ignoresSafeArea()).foregroundStyle(ink).tint(ink).preferredColorScheme(.light)
        .task { await self.save() }
    }

    private func action(_ key: String, id: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(L.t(key)).font(.body.weight(.semibold)).frame(minWidth: 86, minHeight: 44)
                .padding(.horizontal, 8).contentShape(Rectangle())
        }.buttonStyle(.bordered).accessibilityIdentifier(id)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        close()
    }

    private func save() async {
        guard !running, !saved, !finished else { return }
        running = true
        failure = nil
        defer { running = false }
        do {
            let values = try await ProviderReader.read(input)
            try await Task.detached(priority: .userInitiated) {
                try Repository.shared().enqueue(values)
            }.value
            saved = true
            try? await Task.sleep(for: .milliseconds(950))
            finish()
        } catch {
            failure = error as? RevisitError ?? .storage
        }
    }
}

@MainActor
private enum ProviderReader {
    static func read(_ inputs: [NSExtensionItem]) async throws -> [IncomingItem] {
        var collected: [IncomingItem] = []
        var imageBytes = 0
        var fileBytes = 0
        for input in inputs {
            let title = clipped(input.attributedTitle?.string ?? "", byteCount: 8_192)
            let context = clipped(input.attributedContentText?.string ?? "", byteCount: 160_000)
            let providers = input.attachments ?? []
            guard providers.count <= 40, collected.count <= 40 - providers.count else { throw RevisitError.tooLarge }
            let start = collected.count
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier),
                   let value = try? await load(provider, type: .propertyList),
                   let outer = value as? NSDictionary,
                   let fields = outer[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: String],
                   let html = fields["html"], html.utf8.count <= 4 * 1024 * 1024,
                   let url = fields["url"].flatMap(Item.webURL),
                   let item = try? LocalContent.page(html, source: url, at: .now) {
                    collected.append(IncomingItem(item: item, image: nil))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let value = try? await load(provider, type: .url),
                   let url = Item.webURL((value as? URL)?.absoluteString ?? string(value) ?? "") {
                    collected.append(IncomingItem(item: .link(url, title: title, text: context), image: nil))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    let data = try await image(provider)
                    guard data.count <= JPEG.maximumInput - imageBytes else { throw RevisitError.tooLarge }
                    imageBytes += data.count
                    let item = Item(kind: .image, title: title, text: context)
                    collected.append(IncomingItem(item: item, image: data))
                } else if !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                          provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    let value: NSSecureCoding
                    do { value = try await load(provider, type: .plainText) } catch { throw RevisitError.unsupported }
                    guard let text = string(value) else { throw RevisitError.unsupported }
                    if let item = fromText(text, title: title) { collected.append(IncomingItem(item: item, image: nil)) }
                } else if let identifier = provider.registeredTypeIdentifiers.first(where: {
                    guard let type = UTType($0) else { return false }
                    return type.conforms(to: .fileURL) || (type.conforms(to: .data) && !type.conforms(to: .url))
                }) {
                    let (data, name) = try await file(provider, identifier: identifier)
                    guard data.count <= SavedFile.limit - fileBytes else { throw RevisitError.tooLarge }
                    fileBytes += data.count
                    let saved = SavedFile.make(name: name, data: data)
                    let item = Item(kind: .file, title: title, text: context, file: saved)
                    collected.append(IncomingItem(item: item, image: nil, file: data))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    throw RevisitError.unsupported
                }
            }
            if providers.isEmpty, let item = fromText(context, title: title) {
                collected.append(IncomingItem(item: item, image: nil))
            }
            let added = Array(start..<collected.count)
            let parents = added.filter { collected[$0].item.sourceURL != nil }
            let plain = added.filter { collected[$0].item.kind == .text }
            if Set(parents.map({ collected[$0].item.key })).count == 1, let link = parents.first, plain.count == 1,
               let index = plain.first {
                let message = collected[index].item.text
                if CaptureText.reminder(in: message) != nil {
                    collected[link].item.text = clipped([message, collected[link].item.text].filter { !$0.isEmpty }
                        .joined(separator: "\n"), byteCount: 160_000)
                    collected.remove(at: index)
                }
            }
        }
        guard !collected.isEmpty else { throw RevisitError.unsupported }
        var indexByKey: [String: Int] = [:]
        var output: [IncomingItem] = []
        for var item in collected {
            LocalContent.apply(to: &item.item)
            guard item.item.sourceURL != nil else { output.append(item); continue }
            let key = item.item.key
            if let index = indexByKey[key] {
                LocalContent.enrich(&output[index].item, from: item.item)
            } else {
                indexByKey[key] = output.count
                output.append(item)
            }
        }
        return output
    }

    private static func clipped(_ value: String, byteCount: Int) -> String {
        var bytes = 0
        return String(value.prefix { character in
            bytes += String(character).utf8.count
            return bytes <= byteCount
        })
    }

    private static func fromText(_ value: String, title: String) -> Item? {
        CaptureText.input(value, title: title)
    }

    private static func string(_ item: NSSecureCoding) -> String? {
        if let string = item as? String { return string }
        if let string = item as? NSAttributedString { return string.string }
        if let data = item as? Data { return String(data: data, encoding: .utf8) }
        return nil
    }

    private static func load(_ provider: NSItemProvider, type: UTType) async throws -> NSSecureCoding {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, failure in
                if let item { continuation.resume(returning: item) }
                else { continuation.resume(throwing: failure ?? RevisitError.unsupported) }
            }
        }
    }

    private static func image(_ provider: NSItemProvider) async throws -> Data {
        let identifier = provider.registeredTypeIdentifiers.first {
            UTType($0)?.conforms(to: .image) == true && $0 != UTType.image.identifier
        } ?? UTType.image.identifier
        do {
            return try await withCheckedThrowingContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: identifier) { file, failure in
                    do {
                        guard let file else { throw failure ?? RevisitError.invalidImage }
                        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                        guard size <= JPEG.maximumInput else { throw RevisitError.tooLarge }
                        continuation.resume(returning: try Data(contentsOf: file))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } catch RevisitError.tooLarge {
            throw RevisitError.tooLarge
        } catch {
            if let value = try? await load(provider, type: .image) {
                if let data = value as? Data { return data }
                if let image = value as? UIImage, let data = image.jpegData(compressionQuality: 0.95) { return data }
            }
            throw RevisitError.invalidImage
        }
    }

    private static func file(_ provider: NSItemProvider, identifier: String) async throws -> (Data, String) {
        let suggestedName = provider.suggestedName
        if identifier == UTType.fileURL.identifier,
           let value = try? await load(provider, type: .fileURL),
           let url = value as? URL, url.isFileURL {
            return try readFile(url, suggestedName: suggestedName, type: nil)
        }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, failure in
                do {
                    guard let url else { throw failure ?? RevisitError.invalidFile }
                    continuation.resume(returning: try readFile(url, suggestedName: suggestedName, type: UTType(identifier)))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    nonisolated private static func readFile(_ url: URL, suggestedName: String?, type: UTType?) throws -> (Data, String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw RevisitError.invalidFile }
        guard (values.fileSize ?? 0) <= SavedFile.limit else { throw RevisitError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: SavedFile.limit + 1) ?? Data()
        guard !data.isEmpty, data.count <= SavedFile.limit else { throw RevisitError.invalidFile }
        let fallback = url.lastPathComponent
        var name = suggestedName ?? fallback
        if (name as NSString).pathExtension.isEmpty, !(fallback as NSString).pathExtension.isEmpty {
            name += "." + (fallback as NSString).pathExtension
        }
        if (name as NSString).pathExtension.isEmpty, let suffix = type?.preferredFilenameExtension {
            name += "." + suffix
        }
        return (data, name)
    }
}
