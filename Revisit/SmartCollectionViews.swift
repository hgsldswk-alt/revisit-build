import AVFoundation
import MapKit
import PhotosUI
import SwiftUI
import UIKit
import VisionKit

struct ScanLinkView: View {
    @ObservedObject var model: AppModel
    @State private var camera = false
    @State private var photo: PhotosPickerItem?
    @State private var status: String?
    @State private var retry: URL?
    @State private var completed = false

    var body: some View {
        CollectionSheet(title: L.t("core.scan"), model: model) {
            if camera {
                LiveCodeCamera { url in save(url) } onFailure: {
                    camera = false
                    status = L.t("core.scan.camera")
                }
                .frame(height: 270).clipShape(RoundedRectangle(cornerRadius: 16))
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label(L.t("core.scan.photo"), systemImage: "photo")
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.apricot.opacity(0.22), in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain).accessibilityIdentifier("core.scan.photo")
            if let status { Text(status).font(.subheadline).foregroundStyle(Theme.muted) }
            if let retry {
                ActionButton(title: L.t("action.retry"), icon: "arrow.clockwise", id: "core.scan.retry") { save(retry) }
            }
        }
        .task {
            guard !Launch.testing, DataScannerViewController.isSupported else {
                status = L.t("core.scan.camera")
                return
            }
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            camera = allowed && DataScannerViewController.isAvailable
            if !camera { status = L.t("core.scan.camera") }
        }
        .task(id: photo) {
            guard let photo else { return }
            do {
                guard let data = try await photo.loadTransferable(type: Data.self) else { throw RevisitError.invalidImage }
                let url = try await Task.detached(priority: .userInitiated) { try LinkCode.read(data) }.value
                guard !Task.isCancelled else { return }
                if let url { save(url) } else { status = L.t("core.scan.invalid") }
            } catch {
                if !Task.isCancelled { status = (error as? RevisitError ?? .invalidImage).message }
            }
        }
    }

    private func save(_ url: URL) {
        guard !completed else { return }
        completed = true
        if model.capture(url.absoluteString) {
            if model.pages.last == .add { _ = model.pages.popLast() }
            model.modal = nil
        } else {
            retry = url
            status = model.notice
            completed = false
        }
    }
}

private struct LiveCodeCamera: UIViewControllerRepresentable {
    let onCode: (URL) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode, onFailure: onFailure) }

    func makeUIViewController(context: Context) -> CameraHost {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: true, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return CameraHost(scanner: scanner, onFailure: onFailure)
    }

    func updateUIViewController(_ controller: CameraHost, context: Context) {}

    final class CameraHost: UIViewController {
        let scanner: DataScannerViewController
        let onFailure: () -> Void

        init(scanner: DataScannerViewController, onFailure: @escaping () -> Void) {
            self.scanner = scanner
            self.onFailure = onFailure
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { return nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            addChild(scanner)
            let preview = scanner.view!
            preview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                preview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                preview.topAnchor.constraint(equalTo: view.topAnchor),
                preview.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            scanner.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            do { try scanner.startScanning() } catch { onFailure() }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            scanner.stopScanning()
        }
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (URL) -> Void
        let onFailure: () -> Void

        init(onCode: @escaping (URL) -> Void, onFailure: @escaping () -> Void) {
            self.onCode = onCode
            self.onFailure = onFailure
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let url = LinkCode.url(code.payloadStringValue) {
                    dataScanner.stopScanning()
                    onCode(url)
                    return
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            onFailure()
        }
    }
}

struct LinkCodeSheet: View {
    @ObservedObject var model: AppModel
    let url: URL
    @State private var shareURL: URL?

    var body: some View {
        CollectionSheet(title: L.t("core.code"), model: model) {
            if let qr = Self.image(url) {
                Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().frame(width: 230, height: 230)
                    .frame(maxWidth: .infinity).accessibilityLabel(L.t("core.code"))
                Text(url.absoluteString).font(.footnote).foregroundStyle(Theme.muted).textSelection(.enabled)
                if let shareURL {
                    ShareLink(item: shareURL) {
                        Label(L.t("core.share"), systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Theme.apricot, in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain).accessibilityIdentifier("core.code.share")
                }
            } else {
                Text(L.t("core.code.unavailable")).foregroundStyle(Theme.muted)
                ShareLink(item: url)
            }
        }.task(id: url) {
            guard let data = Self.image(url)?.pngData() else { return }
            do { shareURL = try CollectionShare.temporary(data, name: "Revisit-QR.png") }
            catch { model.notice = RevisitError.storage.message }
        }
    }

    static func image(_ url: URL) -> UIImage? {
        guard let code = ShareText.qr(url), code.size.width > 0 else { return nil }
        let border: CGFloat = 48
        let size = CGSize(width: code.size.width + 2 * border, height: code.size.height + 2 * border)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            code.draw(at: CGPoint(x: border, y: border))
        }
    }
}

struct RecipeStepsView: View {
    @ObservedObject var model: AppModel
    let item: Item
    let recipe: SavedRecipe
    @State private var checked: Set<Int> = []
    @State private var step: Int?

    var body: some View {
        PageScroll(title: L.t("core.recipe"), id: "core.recipe.title", model: model) {
            if let step, recipe.steps.indices.contains(step) {
                VStack(alignment: .leading, spacing: 11) {
                    Text(L.f("core.recipe.position", step + 1, recipe.steps.count))
                        .font(.system(.title2, design: .rounded).bold()).accessibilityIdentifier("core.recipe.position")
                    ProgressView(value: Double(step + 1), total: Double(recipe.steps.count))
                    Text(recipe.steps[step]).font(.title3)
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading).paperCard()
                ActionButton(title: L.t(step == recipe.steps.count - 1 ? "core.recipe.finish" : "core.recipe.next"),
                             icon: "arrow.right", id: "core.recipe.next", filled: true) {
                    self.step = step + 1 < recipe.steps.count ? step + 1 : nil
                }
                ActionButton(title: L.t("core.recipe.previous"), icon: "arrow.left", id: "core.recipe.previous") {
                    self.step = max(0, step - 1)
                }.disabled(step == 0)
            } else {
                Text(item.displayTitle).font(.headline)
                ActionButton(title: L.t("core.recipe.start"), icon: "play", id: "core.recipe.start", filled: true) { step = 0 }
                SectionHeading(title: L.t("core.recipe.ingredients"))
                ForEach(recipe.ingredients.indices, id: \.self) { index in
                    MenuRow(title: recipe.ingredients[index], icon: checked.contains(index) ? "checkmark.circle.fill" : "circle",
                            id: "core.recipe.ingredient." + String(index), tone: Theme.sage) {
                        if !checked.insert(index).inserted { checked.remove(index) }
                    }.accessibilityAddTraits(checked.contains(index) ? .isSelected : [])
                }
            }
        }
    }
}

struct SavedPlaceView: View {
    @ObservedObject var model: AppModel
    let place: SavedPlace

    var body: some View {
        PageScroll(title: L.t("core.map"), id: "core.map.title", model: model) {
            Text(place.label).font(.title3.bold())
            if let point = place.coordinates {
                let coordinate = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
                Map(initialPosition: .region(MKCoordinateRegion(center: coordinate,
                        span: MKCoordinateSpan(latitudeDelta: 0.035, longitudeDelta: 0.035)))) {
                    Marker(place.label, coordinate: coordinate).tint(Theme.ink)
                }.frame(height: 270).clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("core.map.pin")
            } else {
                Text(L.t("core.map.address")).font(.subheadline).foregroundStyle(Theme.muted)
            }
            ActionButton(title: L.t("core.map.route"), icon: "arrow.triangle.turn.up.right.diamond", id: "core.map.route", filled: true) {
                if let point = place.coordinates {
                    let destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(
                        latitude: point.latitude, longitude: point.longitude)))
                    destination.name = place.label
                    destination.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
                } else {
                    var parts = URLComponents()
                    parts.scheme = "https"
                    parts.host = "maps.apple.com"
                    parts.queryItems = [URLQueryItem(name: "daddr", value: place.label)]
                    if let url = parts.url { UIApplication.shared.open(url) }
                }
            }
        }
    }
}

struct CollectionQuestionView: View {
    @ObservedObject var model: AppModel
    @State private var question = ""
    @State private var pending: String?
    @State private var submitted = false
    @State private var answers: [CollectionAnswer] = []
    @State private var running = false

    var body: some View {
        PageScroll(title: L.t("core.ask"), id: "core.ask.title", model: model) {
            Text(L.t("core.ask.hint")).font(.subheadline).foregroundStyle(Theme.muted)
            TextField(L.t("core.ask.placeholder"), text: $question, axis: .vertical)
                .lineLimit(2...4).padding(12).paperCard().accessibilityIdentifier("core.ask.query")
            ActionButton(title: L.t("core.ask.run"), icon: "text.magnifyingglass", id: "core.ask.run", filled: true) {
                pending = question.trimmingCharacters(in: .whitespacesAndNewlines)
            }.disabled(running || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if running { ProgressView() }
            if submitted && !running && answers.isEmpty {
                EmptyPanel(title: L.t("core.ask.empty"), detail: L.t("core.ask.hint"))
            }
            ForEach(answers) { answer in
                if model.state.item(answer.id) != nil {
                    MenuRow(title: answer.source.displayTitle, subtitle: answer.quote, icon: "quote.bubble",
                            id: "core.ask.source." + answer.id.uuidString) {
                        model.pages.append(.detail(answer.id))
                    }
                }
            }
        }.task(id: pending) {
            guard let pending, !pending.isEmpty else { return }
            running = true
            let items = model.state.activeItems
            let repository = model.repository
            let task = Task.detached(priority: .userInitiated) {
                CollectionQuestions.answer(pending, items: items, repository: repository) { Task.isCancelled }
            }
            let result = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled else { return }
            answers = result
            submitted = true
            running = false
        }
    }
}
