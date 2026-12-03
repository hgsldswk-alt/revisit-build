import SwiftUI
import UniformTypeIdentifiers
import UIKit

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .html, .commaSeparatedText] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let value = configuration.file.regularFileContents else { throw RevisitError.invalidFile }
        data = value
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var transfer: TransferKind = .bookmarks
    @State private var pickFile = false
    @State private var preview: ImportPreview?
    @State private var document: BackupDocument?
    @State private var export = false
    @State private var exportFormat: BookmarkFormat?
    @State private var feedbackFallback = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L.t("tab.settings")).font(.largeTitle.bold()).accessibilityIdentifier("settings.title")
                    self.dailyControls
                    self.transferControls
                    self.community
                    self.about
                }
                .padding(18).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .onChange(of: preview != nil) { _, shown in
                if shown { proxy.scrollTo("transfer.preview", anchor: .top) }
            }
        }
        .accessibilityIdentifier("settings.scroll")
        .fileImporter(isPresented: $pickFile, allowedContentTypes: types) { result in self.load(result) }
        .fileExporter(isPresented: $export, document: document, contentType: exportType,
                      defaultFilename: exportFormat.map { "Revisit-Bookmarks." + $0.suffix } ?? "Revisit-Backup") { result in
            self.document = nil
            switch result {
            case .success:
                if self.exportFormat == nil { self.model.markSuccess(.backupExport) }
                self.model.notice = L.t("transfer.saved")
            case .failure(let failure):
                if (failure as NSError).code != NSUserCancelledError { self.model.notice = RevisitError.storage.message }
            }
            self.exportFormat = nil
        }
    }

    @ViewBuilder private var dailyLimitControl: some View {
        if model.state.preferences.pro {
            Menu {
                ForEach(1...10, id: \.self) { value in
                    Button(L.f("inbox.number", value)) { self.model.setLimit(value) }
                        .accessibilityIdentifier("settings.limit." + String(value))
                }
            } label: {
                HStack {
                    Glyph(symbol: "circle.grid.2x2", tone: Theme.apricot)
                    VStack(alignment: .leading) {
                        Text(L.f("settings.limit", self.model.state.limit)).font(.subheadline.weight(.semibold))
                        Text(L.t("settings.limitHint")).font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                }.padding(12).frame(minHeight: 56).contentShape(Rectangle()).paperCard(radius: 15)
            }.accessibilityIdentifier("settings.limit")
        } else {
            MenuRow(title: L.f("settings.limit", 3), subtitle: L.t("settings.limitHint"), icon: "lock",
                    id: "settings.limit", tone: Theme.apricot) { self.model.modal = .paywall }
        }
    }

    private var dailyControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: L.t("settings.daily"))
            VStack(alignment: .leading, spacing: 7) {
                Toggle(isOn: Binding(get: { self.model.state.preferences.reminder }, set: { value in
                    Task { await self.model.authorizeReminders(value) }
                })) {
                    Label(L.t("reminder.toggle"), systemImage: "bell")
                }.tint(Theme.ink).frame(minHeight: 44).accessibilityIdentifier("settings.reminder")
                DatePicker(L.t("reminder.time"), selection: Binding(get: { self.reminderTime }, set: { self.model.time($0) }),
                           displayedComponents: .hourAndMinute)
                    .frame(minHeight: 44).accessibilityIdentifier("settings.reminderTime")
                if model.notificationStatus == .denied {
                    Text(L.t("reminder.denied")).font(.footnote).foregroundStyle(Theme.muted)
                }
            }.padding(12).paperCard(radius: 15)
            dailyLimitControl
            MenuRow(title: L.t("widget.title"), icon: "rectangle.on.rectangle", id: "settings.widget") {
                self.model.pages.append(.widget)
            }
        }
    }

    private var transferControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: L.t("settings.library"))
            MenuRow(title: L.t("rules.title"), icon: "folder", id: "settings.rules") { self.model.pages.append(.rules) }
            MenuRow(title: L.t("search.title"), icon: "magnifyingglass", id: "settings.search") {
                if self.model.gate(.search) { self.model.pages.append(.search) }
            }
            MenuRow(title: L.t("transfer.bookmarks"), icon: "book", id: "settings.bookmarks") { self.choose(.bookmarks) }
            MenuRow(title: L.t("transfer.reddit"), icon: "tablecells", id: "settings.reddit") { self.choose(.reddit) }
            MenuRow(title: L.t("core.instagram"), icon: "photo.on.rectangle", id: "core.settings.instagram") { self.choose(.instagram) }
            MenuRow(title: L.t("core.page.import"), icon: "doc.text", id: "core.settings.page") { self.choose(.savedPage) }
            MenuRow(title: L.t("core.folder.import"), icon: "folder.badge.plus", id: "core.settings.folder") { self.choose(.sharedFolder) }
            bookmarkExport
            MenuRow(title: L.t("transfer.export"), icon: "square.and.arrow.up", id: "settings.export") { self.exportBackup() }
            MenuRow(title: L.t("transfer.restore"), icon: "arrow.down.document", id: "settings.restore") { self.choose(.backup) }
            if model.working { ProgressView().frame(maxWidth: .infinity) }
            if let preview {
                importPanel(preview).id("transfer.preview")
            }
        }
    }

    private var bookmarkExport: some View {
        Menu {
            Button(L.t("core.export.html"), systemImage: "chevron.left.forwardslash.chevron.right") { exportBookmarks(.html) }
                .accessibilityIdentifier("core.export.html")
            Button(L.t("core.export.csv"), systemImage: "tablecells") { exportBookmarks(.csv) }
                .accessibilityIdentifier("core.export.csv")
        } label: {
            HStack(spacing: 12) {
                Glyph(symbol: "square.and.arrow.up", tone: Theme.sage)
                Text(L.t("core.export")).font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
            }.padding(12).frame(minHeight: 56).contentShape(Rectangle()).paperCard(radius: 15)
        }.accessibilityIdentifier("core.settings.exportBookmarks")
    }

    private var exportType: UTType {
        if let exportFormat { return exportFormat == .html ? .html : .commaSeparatedText }
        return .json
    }

    private var community: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: L.t("settings.community"))
            MenuRow(title: L.t("share.title"), icon: "square.and.arrow.up", id: "settings.share", tone: Theme.apricot) {
                self.model.modal = .share(nil)
            }
            MenuRow(title: L.t("milestone.title"), icon: "seal", id: "settings.milestones", tone: Theme.sage) {
                self.model.pages.append(.milestones)
            }
            MenuRow(title: L.t("help.title"), icon: "info.circle", id: "settings.help") { self.model.pages.append(.help) }
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: L.t("settings.about"))
            MenuRow(title: L.t(model.state.preferences.pro ? "premium.active" : "premium.title"),
                    icon: "sparkle", id: "settings.premium", tone: Theme.apricot) {
                self.model.modal = .paywall
            }
            MenuRow(title: L.t("feedback.title"), subtitle: Launch.email, icon: "envelope", id: "settings.feedback") {
                guard let url = Launch.feedbackURL else { self.feedbackFallback = true; return }
                self.openURL(url) { accepted in
                    if !accepted { self.feedbackFallback = true }
                }
            }
            if feedbackFallback {
                Text(L.t("feedback.fallback")).font(.footnote).foregroundStyle(Theme.muted)
                HStack {
                    ActionButton(title: L.t("feedback.copyAddress"), icon: "doc.on.doc", id: "feedback.copyAddress", compact: true) {
                        UIPasteboard.general.string = Launch.email
                        self.model.notice = L.t("action.copied")
                    }
                    ActionButton(title: L.t("feedback.copySubject"), icon: "doc.on.doc", id: "feedback.copySubject", compact: true) {
                        UIPasteboard.general.string = Launch.feedbackSubject
                        self.model.notice = L.t("action.copied")
                    }
                }
            }
            Text(L.f("settings.version", Launch.version)).font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private var reminderTime: Date {
        let settings = model.state.preferences
        return Calendar.current.date(bySettingHour: settings.hour, minute: settings.minute, second: 0, of: .now) ?? .now
    }

    private var types: [UTType] {
        switch transfer {
        case .bookmarks: [.html]
        case .reddit: [.commaSeparatedText, .plainText]
        case .instagram: [.zip, .json, .html]
        case .savedPage: [.html]
        case .backup, .sharedFolder: [.json]
        }
    }

    private func feature(for kind: TransferKind) -> PremiumFeature? {
        switch kind {
        case .bookmarks: .bookmarks
        case .reddit: .reddit
        case .backup: .backupRestore
        case .instagram, .savedPage, .sharedFolder: nil
        }
    }

    private func choose(_ kind: TransferKind) {
        guard !model.working, feature(for: kind).map({ model.gate($0) }) ?? true else { return }
        transfer = kind
        preview = nil
        pickFile = true
    }

    private func load(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let failure):
            if (failure as NSError).code != NSUserCancelledError { model.notice = RevisitError.invalidFile.message }
        case .success(let url):
            model.working = true
            let kind = transfer
            Task {
                defer { self.model.working = false }
                do {
                    self.preview = try await Task.detached(priority: .userInitiated) {
                        try Transfer.load(url, as: kind)
                    }.value
                } catch {
                    self.model.notice = (error as? RevisitError ?? .invalidFile).message
                }
            }
        }
    }

    private func exportBackup() {
        guard !model.working, model.gate(.backupExport), let repository = model.repository else { return }
        exportFormat = nil
        model.working = true
        let state = model.state
        Task {
            defer { self.model.working = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try Transfer.backup(from: state, repository: repository)
                }.value
                self.document = BackupDocument(data: data)
                self.export = true
            } catch {
                self.model.notice = (error as? RevisitError ?? .storage).message
            }
        }
    }

    private func exportBookmarks(_ format: BookmarkFormat) {
        guard !model.working else { return }
        let items = model.state.activeItems
        guard !items.isEmpty, format != .html || items.contains(where: { $0.sourceURL != nil }) else {
            model.notice = L.t("core.export.empty")
            return
        }
        model.working = true
        Task {
            defer { self.model.working = false }
            let data = await Task.detached(priority: .userInitiated) { format.data(items) }.value
            self.exportFormat = format
            self.document = BackupDocument(data: data)
            self.export = true
        }
    }

    private func importPanel(_ preview: ImportPreview) -> some View {
        let values = preview.counts(in: model.state)
        return VStack(alignment: .leading, spacing: 11) {
            SectionHeading(title: L.t("transfer.preview"))
            Text(L.f("transfer.counts", values.added, values.duplicate, values.invalid))
                .font(.subheadline).accessibilityIdentifier("transfer.counts")
            if preview.candidates.contains(where: { $0.importedWithoutDate == true }) {
                Text(L.t("item.importDate")).font(.caption).foregroundStyle(Theme.muted)
            }
            if transfer == .backup || transfer == .sharedFolder || transfer == .savedPage {
                Text(L.t("transfer.merge")).font(.caption).foregroundStyle(Theme.muted)
            }
            HStack {
                ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "transfer.cancel", compact: true) { self.preview = nil }
                ActionButton(title: L.t("transfer.apply"), icon: "arrow.down", id: "transfer.apply", compact: true, filled: true) {
                    if self.model.apply(preview, feature: self.feature(for: self.transfer)) { self.preview = nil }
                }.disabled(!preview.changesLibrary(model.state))
            }
        }.padding(14).paperCard()
    }
}

struct HelpView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        PageScroll(title: L.t("help.title"), id: "help.title", model: model) {
            EmptyPanel(title: L.t("help.heading"), detail: L.t("help.instructions"))
            Text(L.t("help.recover")).font(.subheadline).foregroundStyle(Theme.muted)
        }
    }
}

struct WidgetPreview: View {
    @ObservedObject var model: AppModel
    var body: some View {
        PageScroll(title: L.t("widget.title"), id: "widget.title", model: model) {
            EmptyPanel(title: L.t("widget.title"), detail: L.t("widget.instructions"))
            if self.model.state.preferences.pro {
                ForEach(WidgetPrivacy.allCases, id: \.self) { value in
                    ActionButton(title: L.t(value == .title ? "widget.titles" : "widget." + value.rawValue), icon: "eye",
                                 id: "widget.privacy." + value.rawValue, compact: true,
                                 filled: self.model.state.preferences.widgetPrivacy == value) {
                        self.model.widgetPrivacy(value)
                    }
                }
            } else {
                ActionButton(title: L.t("premium.title"), icon: "lock", id: "widget.unlock", filled: true) {
                    self.model.modal = .paywall
                }
            }
        }
    }
}
