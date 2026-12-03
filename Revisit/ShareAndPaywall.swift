import CoreImage.CIFilterBuiltins
import SafariServices
import StoreKit
import SwiftUI
import UIKit

enum ShareText {
    static var caption: String {
        let line = L.t("share.caption")
        return Launch.storeURL.map { line + "\n" + $0.absoluteString } ?? line
    }

    static let tags = "#SavedRevisit #ReadItLater #後で読む"

    static func qr(_ url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        let context = CIContext()
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let image = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct Paywall: View {
    @ObservedObject var model: AppModel
    @ObservedObject var purchases: Purchases
    @State private var busy = false
    @State private var status: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text(L.t("premium.title")).font(.title.bold())
                    Spacer()
                    IconButton(title: L.t("action.close"), icon: "xmark", id: "paywall.close") { self.model.modal = nil }
                }
                Image("BookmarkSun").resizable().scaledToFit().frame(height: 95)
                    .frame(maxWidth: .infinity).accessibilityHidden(true)
                Text(L.t("premium.free")).font(.subheadline).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 12) {
                    Label(L.t("premium.more"), systemImage: "circle.grid.2x2")
                    Label(L.t("premium.widget"), systemImage: "rectangle.on.rectangle")
                    Label(L.t("premium.transfer"), systemImage: "archivebox")
                    Label(L.t("premium.noAds"), systemImage: "heart")
                }.font(.subheadline.weight(.semibold)).padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading).paperCard()
                if let status { Text(status).font(.footnote).foregroundStyle(Theme.muted).accessibilityIdentifier("paywall.status") }
                if !model.state.preferences.pro {
                    ActionButton(title: purchases.product.map { L.f("premium.price", $0.displayPrice) } ?? L.t("premium.title"),
                                 icon: "lock.open", id: "paywall.buy", filled: true) {
                        self.purchase(restore: false)
                    }.disabled(busy)
                } else {
                    Label(L.t("premium.active"), systemImage: "checkmark.seal").font(.headline)
                }
                ActionButton(title: L.t("premium.restore"), icon: "arrow.clockwise", id: "paywall.restore", compact: true) {
                    self.purchase(restore: true)
                }.disabled(busy)
                ActionButton(title: L.t(model.state.preferences.pro ? "action.close" : "premium.continue"),
                             icon: "arrow.right", id: "paywall.continue", tone: Theme.sage, compact: true) {
                    self.model.modal = nil
                }
            }
            .padding(20).frame(maxWidth: 520).frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain).accessibilityIdentifier("paywall.panel")
        }.background(Theme.paper).foregroundStyle(Theme.ink)
            .task {
                guard !Launch.testing, !self.model.state.preferences.pro else { return }
                do { try await self.purchases.loadProduct() }
                catch { if !Task.isCancelled { self.status = L.t("premium.unavailable") } }
            }
    }

    private func purchase(restore: Bool) {
        guard !busy else { return }
        busy = true
        status = nil
        Task {
            defer { self.busy = false }
            do {
                let pro = restore ? try await self.purchases.restore() : try await self.purchases.buy()
                if pro {
                    self.model.setPro(true)
                    self.model.modal = nil
                } else if restore {
                    self.status = L.t("premium.none")
                    self.model.setPro(false)
                }
            } catch { self.status = L.t("premium.unavailable") }
        }
    }
}

struct SharePreview: View {
    @ObservedObject var model: AppModel
    let milestone: Milestone?
    @State private var file: URL?
    @State private var status: String?

    private var title: String {
        milestone.map { L.t("milestone." + $0.rawValue) } ??
            L.f("share.week", model.state.weekTotal(at: .now))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L.t(milestone == nil ? "share.title" : "milestone.title")).font(.title2.bold())
                        .accessibilityIdentifier(milestone == nil ? "share.title" : "milestone.title")
                    Spacer()
                    IconButton(title: L.t("action.close"), icon: "xmark", id: "share.close") { self.model.modal = nil }
                }
                ViewThatFits(in: .horizontal) {
                    card.scaleEffect(5.0 / 6.0).frame(width: 300, height: 400)
                    card.scaleEffect(7.0 / 12.0).frame(width: 210, height: 280)
                }.frame(maxWidth: .infinity)
                Text(L.t("share.privacy")).font(.caption).foregroundStyle(Theme.muted)
                if let status { Text(status).font(.footnote).foregroundStyle(Theme.muted) }
                if let file {
                    ShareLink(item: file, subject: Text(Launch.appName), message: Text(ShareText.caption + "\n" + ShareText.tags),
                              preview: SharePreviewLabel(title: title).preview) {
                        Label(L.t("share.card"), systemImage: "square.and.arrow.up")
                            .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 52)
                            .background(Theme.apricot, in: RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
                    }.accessibilityIdentifier("share.send")
                }
            }
            .padding(18).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }
        .background(Theme.paper).foregroundStyle(Theme.ink)
        .task { self.render() }
    }

    private var qr: UIImage? {
        if let url = Launch.storeURL { return ShareText.qr(url) }
        if Launch.demo, let url = URL(string: "https://apps.apple.com/app/id0000000000") { return ShareText.qr(url) }
        return nil
    }

    private var card: ShareCard { ShareCard(title: title, qr: qr) }

    private func render() {
        let renderer = ImageRenderer(content: card.environment(\.dynamicTypeSize, .medium))
        renderer.scale = 3
        guard let uiImage = renderer.uiImage, let png = uiImage.pngData() else {
            status = RevisitError.storage.message
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RevisitShare", isDirectory: true)
        let destination = folder.appendingPathComponent(milestone.map { "revisit-" + $0.rawValue + ".png" } ?? "revisit-week.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: destination, options: .atomic)
            file = destination
        } catch { status = RevisitError.storage.message }
    }
}

private struct SharePreviewLabel {
    let title: String
    var preview: SwiftUI.SharePreview<Never, Never> { SwiftUI.SharePreview(Text(title)) }
}

private struct ShareCard: View {
    let title: String
    let qr: UIImage?

    var body: some View {
        VStack(spacing: 13) {
            Text(Launch.appName).font(.system(size: 15, weight: .semibold)).tracking(1)
                .padding(.top, 24)
            Image("BookmarkSun").resizable().scaledToFit().frame(height: 127).accessibilityHidden(true)
            Text(title).font(.system(size: 31, weight: .bold, design: .rounded)).multilineTextAlignment(.center)
                .lineLimit(3).minimumScaleFactor(0.62).frame(maxWidth: 305)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                if let qr {
                    Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().frame(width: 62, height: 62)
                        .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(L.t("share.qr"))
                }
                Text(ShareText.tags).font(.system(size: 12, weight: .semibold)).multilineTextAlignment(.leading)
            }.padding(.bottom, 22)
        }
        .frame(width: 360, height: 480)
        .foregroundStyle(Theme.ink)
        .background(LinearGradient(colors: [Theme.apricot.opacity(0.31), Theme.paper, Theme.sage.opacity(0.24)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay(alignment: .center) {
            RoundedRectangle(cornerRadius: 21)
                .strokeBorder(LinearGradient(colors: [Theme.apricot, Theme.coral.opacity(0.65), Theme.sage],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
                .padding(8).allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier("share.card")
    }
}

struct MilestonesView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        PageScroll(title: L.t("milestone.title"), id: "milestones.title", model: model) {
            EmptyPanel(title: L.t("milestone.title"), detail: L.t("milestone.hint"))
            ForEach(Milestone.allCases, id: \.self) { milestone in
                let earned = self.model.state.milestones.contains(milestone) || Launch.demo
                MenuRow(title: L.t("milestone." + milestone.rawValue),
                        subtitle: L.t(earned ? "milestone.unlocked" : "milestone.locked"),
                        icon: earned ? "seal.fill" : "lock", id: "milestone." + milestone.rawValue, tone: Theme.sage) {
                    self.model.acknowledge(milestone)
                    self.model.modal = .share(milestone)
                }.disabled(!earned)
            }
        }
    }
}

struct WebSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let browser = SFSafariViewController(url: url)
        browser.dismissButtonStyle = .close
        return browser
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct PhotoSheet: View {
    let url: URL
    let close: () -> Void
    @State private var zoom = 1.0

    var body: some View {
        VStack(alignment: .trailing) {
            IconButton(title: L.t("action.close"), icon: "xmark", id: "photo.close", action: close).padding(14)
            if let image = UIImage(contentsOfFile: url.path) {
                GeometryReader { bounds in
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: bounds.size.width * self.zoom, height: bounds.size.height * self.zoom)
                            .accessibilityLabel(L.t("focus.zoom"))
                    }.gesture(MagnifyGesture().onEnded { gesture in
                        self.zoom = min(4, max(1, self.zoom * gesture.magnification))
                    })
                }
            }
        }.background(Theme.paper)
    }
}
