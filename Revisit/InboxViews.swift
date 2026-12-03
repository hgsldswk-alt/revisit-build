import SwiftUI

struct InboxView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L.t("tab.inbox")).font(.largeTitle.bold()).accessibilityIdentifier("inbox.title")
                        Text(L.f("inbox.waiting", model.waiting.count)).font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    IconButton(title: L.t("search.title"), icon: "magnifyingglass", id: "inbox.search") {
                        if self.model.gate(.search) { self.model.pages.append(.search) }
                    }
                    IconButton(title: L.t("core.add"), icon: "plus", id: "inbox.add") { model.pages.append(.add) }
                }
                shortcuts
                streak
                SectionHeading(title: L.t("inbox.groups"), hint: L.t("inbox.auto"))
                let base = BuiltIn.allCases.filter { $0 != .other }
                let keys = base.map(\.rawValue) + model.state.groups
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                    ForEach(keys, id: \.self) { group in
                        self.tile(group)
                    }
                }
                SectionHeading(title: L.t("inbox.recent"), hint: L.f("inbox.recentCount", min(3, model.waiting.count)))
                if model.waiting.isEmpty {
                    EmptyPanel(title: L.t("inbox.empty"), detail: L.t("today.emptyDetail"))
                } else {
                    VStack(spacing: 0) {
                        ForEach(model.waiting.prefix(3)) { item in
                            if item.id != self.model.waiting.first?.id { Divider().padding(.leading, 58) }
                            ItemRow(model: self.model, item: item, prefix: "inbox.recent", raised: false)
                        }
                    }.paperCard(radius: 16)
                }
                let unsorted = model.waiting.filter { self.model.state.group($0) == BuiltIn.other.rawValue }.count
                if unsorted > 0 {
                    MenuRow(title: BuiltIn.other.title, subtitle: L.f("inbox.number", unsorted),
                            icon: BuiltIn.other.icon, id: "inbox.group.other") {
                        self.model.pages.append(.group(BuiltIn.other.rawValue))
                    }
                }
                MenuRow(title: L.t("history.title"), icon: "archivebox", id: "inbox.history") {
                    self.model.pages.append(.history)
                }
            }
            .padding(18).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("inbox.scroll")
    }

    private var shortcuts: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: typeSize.isAccessibilitySize ? 2 : 5)
        return LazyVGrid(columns: columns, spacing: 5) {
            shortcut("core.scan.short", icon: "qrcode.viewfinder", id: "inbox.scan", tone: Theme.sage) { model.modal = .scan }
            shortcut("core.tags", icon: "tag", id: "inbox.tags", tone: Theme.apricot) { model.pages.append(.tags) }
            shortcut("core.ask", icon: "quote.bubble", id: "inbox.ask", tone: Theme.sage) { model.pages.append(.ask) }
            shortcut("core.manage", icon: "checklist", id: "inbox.manage", tone: Theme.ink) { model.pages.append(.manage(nil)) }
            shortcut("core.trash", icon: "trash", id: "inbox.trash", tone: Theme.coral) { model.pages.append(.trash) }
        }.padding(7).paperCard(radius: 16)
    }

    private func shortcut(_ key: String, icon: String, id: String, tone: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Glyph(symbol: icon, tone: tone)
                Text(L.t(key)).font(.caption2.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .top)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }

    private var streak: some View {
        let days = model.state.streak(at: .now)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9)) :
            AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(L.f("inbox.streak", days)).font(.headline)
                Text(L.t(days >= 7 ? "inbox.streakComplete" : (days == 6 ? "inbox.streakOne" : "inbox.streakHint")))
                    .font(.caption).foregroundStyle(Theme.muted)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(0..<7) { index in
                    if index < days {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold))
                            .frame(width: 15, height: 16).background(Theme.sage.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
                    } else {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.muted, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            .frame(width: 15, height: 16)
                    }
                }
            }.accessibilityHidden(true)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.apricot.opacity(0.16), in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.apricot.opacity(0.4)).allowsHitTesting(false) }
    }

    private func tile(_ group: String) -> some View {
        let count = model.waiting.filter { self.model.state.group($0) == group }.count
        return Button {
            self.model.pages.append(.group(group))
        } label: {
            HStack(spacing: 8) {
                Glyph(symbol: Theme.symbol(group), tone: Theme.tone(group))
                VStack(alignment: .leading, spacing: 2) {
                    Text(Theme.title(group)).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(L.f("inbox.number", count)).font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(9).frame(maxWidth: .infinity, minHeight: 54, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).paperCard(radius: 13).accessibilityIdentifier("inbox.group." + group)
    }
}

struct ItemRow: View {
    @ObservedObject var model: AppModel
    let item: Item
    let prefix: String
    var raised = true

    private var meta: String {
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .full
        return [item.pinnedAt == nil ? nil : L.t("core.pinned"),
                Theme.title(model.state.group(item)), L.t(item.kind == .file ? "core.kind.file" : "kind." + item.kind.rawValue),
                relative.localizedString(for: item.savedAt, relativeTo: .now)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let group = model.state.group(item)
        MenuRow(title: item.displayTitle, subtitle: meta, icon: item.kind == .image ? "photo" : (item.kind == .file ? "doc" : Theme.symbol(group)),
                id: prefix + "." + item.id.uuidString, tone: Theme.tone(group), raised: raised) {
            self.model.pages.append(.detail(self.item.id))
        }
    }
}

struct GroupView: View {
    @ObservedObject var model: AppModel
    let group: String
    @State private var editing = false
    @State private var groupName = ""

    var body: some View {
        let items = model.waiting.filter { self.model.state.group($0) == self.group }
        PageScroll(title: Theme.title(group), id: "group.title", model: model) {
            HStack(spacing: 9) {
                ActionButton(title: L.t("core.share"), icon: "square.and.arrow.up", id: "core.group.share", compact: true) {
                    model.shareFolder(group)
                }.disabled(model.working || !model.state.activeItems.contains { model.state.group($0) == group })
                ActionButton(title: L.t("core.manage"), icon: "checklist", id: "core.group.manage", compact: true) {
                    model.pages.append(.manage(group))
                }
            }
            if items.isEmpty {
                EmptyPanel(title: L.t("group.empty"), detail: L.t("today.emptyDetail"))
            }
            ForEach(items) { item in ItemRow(model: self.model, item: item, prefix: "group.item") }
            if BuiltIn(rawValue: self.group) == nil {
                if self.editing {
                    TextField(L.t("rules.groupName"), text: self.$groupName)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("group.name")
                    ActionButton(title: L.t("action.save"), icon: "checkmark", id: "group.save", compact: true) {
                        let name = self.groupName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if self.model.renameGroup(self.group, to: name), !self.model.pages.isEmpty {
                            self.model.pages.removeLast()
                            self.model.pages.append(.group(name))
                        }
                    }
                } else {
                    MenuRow(title: L.t("group.rename"), icon: "pencil", id: "group.rename") {
                        if self.model.state.preferences.pro {
                            self.groupName = self.group
                            self.editing = true
                        } else { self.model.modal = .paywall }
                    }
                }
            }
        }
    }
}

struct HistoryView: View {
    @ObservedObject var model: AppModel
    @State private var selection: ReviewAction = .archive

    var body: some View {
        let items = model.state.activeItems.filter { $0.action == self.selection }.sorted {
            if $0.pinnedAt != $1.pinnedAt { return ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
            return ($0.actionAt ?? $0.savedAt) > ($1.actionAt ?? $1.savedAt)
        }
        PageScroll(title: L.t("history.title"), id: "history.title", model: model) {
            HStack(spacing: 8) {
                ForEach(ReviewAction.allCases, id: \.self) { action in
                    ActionButton(title: L.t("action." + action.rawValue), icon: self.icon(action),
                                 id: "history.filter." + action.rawValue, compact: true, filled: self.selection == action) {
                        self.selection = action
                    }
                }
            }
            if items.isEmpty {
                EmptyPanel(title: L.t("history.empty"), detail: L.t("history.detail"))
            }
            ForEach(items) { item in
                VStack(spacing: 6) {
                    ItemRow(model: self.model, item: item, prefix: "history.item")
                    ActionButton(title: L.t("action.restore"), icon: "arrow.uturn.backward",
                                 id: "history.restore." + item.id.uuidString, tone: Theme.sage, compact: true) {
                        self.model.restore(item)
                    }
                }
            }
        }
    }

    private func icon(_ selection: ReviewAction) -> String {
        switch selection {
        case .archive: "archivebox"
        case .done: "checkmark"
        case .later: "clock"
        }
    }
}

struct DetailView: View {
    @ObservedObject var model: AppModel
    let item: Item
    @State private var writing = false
    @State private var note = ""

    var body: some View {
        PageScroll(title: L.t("detail.title"), id: "detail.title", model: model) {
            CollectionItemActions(model: self.model, item: self.item)
            ItemContent(model: self.model, item: self.item)
            Menu {
                ForEach(BuiltIn.allCases.map(\.rawValue) + self.model.state.groups, id: \.self) { key in
                    Button(Theme.title(key), systemImage: Theme.symbol(key)) {
                        self.model.move(self.item, to: key)
                    }.accessibilityIdentifier("detail.group." + key)
                }
            } label: {
                Label(L.t("detail.changeGroup"), systemImage: "folder")
                    .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.apricot.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
            }.accessibilityIdentifier("detail.group")
            if self.item.action != nil {
                ActionButton(title: L.t("action.restore"), icon: "arrow.uturn.backward", id: "detail.restore", tone: Theme.sage) {
                    self.model.restore(self.item)
                }
            }
            if self.writing {
                TextField(L.t("detail.note"), text: self.$note, axis: .vertical)
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("detail.noteInput")
                ActionButton(title: L.t("action.save"), icon: "checkmark", id: "detail.saveNote") {
                    self.model.note(self.note, for: self.item.id)
                    self.writing = false
                }
            } else {
                MenuRow(title: L.t("detail.note"), subtitle: self.item.note, icon: "pencil", id: "detail.note") {
                    self.note = self.item.note ?? ""
                    self.writing = true
                }
            }
        }
    }
}

struct SearchView: View {
    @ObservedObject var model: AppModel
    @State private var query = ""
    @State private var submitted: String?
    @State private var results: [Item] = []
    @State private var searching = false

    var body: some View {
        PageScroll(title: L.t("search.title"), id: "search.title", model: model) {
            TextField(L.t("search.placeholder"), text: self.$query)
                .textFieldStyle(.roundedBorder).submitLabel(.search)
                .onSubmit { self.run() }.accessibilityIdentifier("search.query")
            ActionButton(title: L.t("search.title"), icon: "magnifyingglass", id: "search.run", filled: true) {
                self.run()
            }.disabled(self.searching || self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if self.searching { ProgressView() }
            if self.submitted != nil && self.results.isEmpty {
                EmptyPanel(title: L.t("search.empty"), detail: L.t("search.hint"))
            }
            ForEach(self.results.compactMap { model.state.item($0.id) }) { item in
                ItemRow(model: self.model, item: item, prefix: "search.result")
            }
        }
    }

    private func run() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != submitted, !searching, model.gate(.search), let repository = model.repository else { return }
        let items = model.state.activeItems
        searching = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                TextSearch.results(text, items: items, repository: repository)
            }.value
            self.results = result
            self.submitted = text
            self.searching = false
            if !result.isEmpty { self.model.markSuccess(.search) }
        }
    }
}

struct PageScroll<Content: View>: View {
    let title: String
    let id: String
    @ObservedObject var model: AppModel
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 12) {
                    IconButton(title: L.t("action.back"), icon: "chevron.left", id: "page.back") {
                        _ = self.model.pages.popLast()
                    }
                    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader).accessibilityIdentifier(id)
                }
                content
            }
            .padding(18).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("page.scroll")
    }
}
