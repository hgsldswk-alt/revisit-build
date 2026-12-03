import QuickLook
import SwiftUI
import UIKit

struct ActivityPayload {
    let id = UUID()
    let values: [Any]
}

struct ActivityPanel: UIViewControllerRepresentable {
    let payload: ActivityPayload
    let onDone: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: payload.values, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in onDone() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension AppModel {
    func shareItem(_ item: Item) {
        if let file = item.file {
            prepareAttachment(file) { self.modal = .activity(ActivityPayload(values: [$0])) }
        } else if let path = repository?.attachmentURL(item.attachment), FileManager.default.fileExists(atPath: path.path) {
            modal = .activity(ActivityPayload(values: [path, CollectionShare.text(item)]))
        } else if let url = item.sourceURL {
            let context = [item.title, item.text, item.note ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
            modal = .activity(ActivityPayload(values: context.isEmpty ? [url] : [url, context]))
        } else {
            modal = .activity(ActivityPayload(values: [CollectionShare.text(item)]))
        }
    }

    func shareFolder(_ key: String) {
        guard let repository, !working else { return }
        working = true
        let snapshot = state
        Task {
            defer { self.working = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    let data = try CollectionShare.folder(key, state: snapshot, repository: repository)
                    return try CollectionShare.temporary(data, name: "Revisit-Folder.json")
                }.value
                self.modal = .activity(ActivityPayload(values: [url]))
            } catch {
                self.notice = (error as? RevisitError ?? .storage).message
            }
        }
    }

    func prepareAttachment(_ file: SavedFile, completion: @escaping (URL) -> Void) {
        guard let repository, !working else { return }
        working = true
        Task {
            defer { self.working = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    let data = try repository.attachmentData(file.path)
                    return try CollectionShare.temporary(data, name: file.name)
                }.value
                completion(url)
            } catch {
                self.notice = (error as? RevisitError ?? .invalidFile).message
            }
        }
    }
}

struct AddCollectionView: View {
    @ObservedObject var model: AppModel
    @State private var text = ""

    var body: some View {
        PageScroll(title: L.t("core.add"), id: "core.add.title", model: model) {
            TextField(L.t("core.add.placeholder"), text: $text, axis: .vertical)
                .lineLimit(3...8).padding(13).paperCard().accessibilityIdentifier("core.add.text")
            ActionButton(title: L.t("action.save"), icon: "checkmark", id: "core.add.save", filled: true) {
                save(text)
            }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            PasteButton(payloadType: String.self) { values in
                if let value = values.first { save(value) }
            }.tint(Theme.ink).labelStyle(.titleAndIcon).frame(minHeight: 44)
                .accessibilityIdentifier("core.add.paste")
            MenuRow(title: L.t("core.scan"), icon: "qrcode.viewfinder", id: "core.add.scan") { model.modal = .scan }
        }
    }

    private func save(_ value: String) {
        if model.capture(value) { _ = model.pages.popLast() }
    }
}

struct CollectionItemActions: View {
    @ObservedObject var model: AppModel
    let item: Item
    @State private var preview: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconButton(title: L.t("core.share"), icon: "square.and.arrow.up", id: "core.item.share") {
                    model.shareItem(item)
                }
                IconButton(title: L.t(item.pinnedAt == nil ? "core.pin" : "core.unpin"),
                           icon: item.pinnedAt == nil ? "pin" : "pin.fill", id: "core.item.pin") { model.togglePin(item.id) }
                IconButton(title: L.t("core.tags"), icon: "tag", id: "core.item.tags") { model.modal = .tagEditor(item.id) }
                if let url = item.sourceURL {
                    IconButton(title: L.t("core.code"), icon: "qrcode", id: "core.item.code") { model.modal = .linkCode(url) }
                }
                IconButton(title: L.t("core.trash.move"), icon: "trash", id: "core.item.trash") { model.trash([item.id]) }
            }
            if let tags = item.tags, !tags.isEmpty {
                Text(tags.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("core.item.tagList")
            }
            MenuRow(title: L.t("core.reminder"), subtitle: reminderSubtitle, icon: "bell", id: "core.item.reminder") {
                model.modal = .itemReminder([item.id])
            }
            smartTools
        }
        .quickLookPreview($preview)
        .task(id: item.id) {
            let repository = model.repository
            let extracted = await Task.detached(priority: .utility) {
                var updated = item
                let recognized = item.attachment != nil && item.recipe == nil && item.place == nil
                    ? repository.map { TextSearch.recognized(item, repository: $0) } ?? "" : ""
                if !recognized.isEmpty, !item.text.contains(recognized) {
                    updated.text = CaptureText.clipped([item.text, recognized].filter { !$0.isEmpty }.joined(separator: "\n"), bytes: 160_000)
                }
                LocalContent.apply(to: &updated)
                return (updated, recognized)
            }.value
            guard !Task.isCancelled, extracted.0 != item else { return }
            model.enrichLocal(item, recognized: extracted.1)
        }
    }

    private var reminderSubtitle: String? {
        if let reminder = item.reminder?.next(after: .now) { return reminder.formatted(date: .abbreviated, time: .shortened) }
        guard item.sourceURL != nil, let detected = CaptureText.reminder(in: item.text) else { return nil }
        return L.f("core.reminder.detected", detected.formatted(date: .abbreviated, time: .shortened))
    }

    @ViewBuilder private var smartTools: some View {
        if item.recipe != nil {
            MenuRow(title: L.t("core.recipe"), icon: "fork.knife", id: "core.item.recipe", tone: Theme.sage) {
                model.pages.append(.recipe(item.id))
            }
        }
        if let location = item.place {
            MenuRow(title: L.t("core.map"), subtitle: location.label, icon: "map", id: "core.item.map", tone: Theme.sage) {
                model.pages.append(.map(item.id))
            }
        }
        if let file = item.file {
            MenuRow(title: L.t("core.file.open"), subtitle: file.name, icon: "doc", id: "core.file.open") {
                model.prepareAttachment(file) { preview = $0 }
            }
        }
    }
}

struct LabelFilterView: View {
    @ObservedObject var model: AppModel
    let tag: String?

    var body: some View {
        let available = model.state.activeItems
        PageScroll(title: tag ?? L.t("core.tags"), id: "core.tags.title", model: model) {
            if let tag {
                let key = CollectionActions.tagKey(tag)
                let matching = available.filter { $0.tags?.contains { CollectionActions.tagKey($0) == key } == true }
                if matching.isEmpty { EmptyPanel(title: L.t("core.empty"), detail: L.t("core.tags.input")) }
                ForEach(CollectionActions.ordered(matching)) { item in
                    ItemRow(model: model, item: item, prefix: "core.tag.result")
                }
            } else {
                let groups = Dictionary(grouping: available.flatMap { $0.tags ?? [] }, by: CollectionActions.tagKey)
                let tags = groups.values.compactMap(\.first).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                if tags.isEmpty { EmptyPanel(title: L.t("core.empty"), detail: L.t("core.tags.empty")) }
                ForEach(tags, id: \.self) { key in
                    MenuRow(title: key, icon: "tag", id: "core.tag." + key) { model.pages.append(.tag(key)) }
                }
            }
        }
    }
}

struct BatchCollectionView: View {
    @ObservedObject var model: AppModel
    let group: String?
    @State private var selected: Set<UUID> = []

    private var items: [Item] {
        CollectionActions.ordered(model.state.activeItems.filter { group == nil || group == model.state.group($0) })
    }

    var body: some View {
        PageScroll(title: L.t("core.manage"), id: "core.manage.title", model: model) {
            controls
            if items.isEmpty { EmptyPanel(title: L.t("core.empty"), detail: L.t("core.manage.empty")) }
            ForEach(items) { item in
                MenuRow(title: item.displayTitle, subtitle: Theme.title(model.state.group(item)),
                        icon: selected.contains(item.id) ? "checkmark.circle.fill" : "circle",
                        id: "core.manage.item." + item.id.uuidString) {
                    if !selected.insert(item.id).inserted { selected.remove(item.id) }
                }.accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            ActionButton(title: L.t(selected.count == items.count ? "core.manage.none" : "core.manage.all"),
                         icon: "checklist", id: "core.manage.all", compact: true) {
                selected = selected.count == items.count ? [] : Set(items.map(\.id))
            }.disabled(items.isEmpty)
            let valid = selected.intersection(Set(items.map(\.id)))
            Text(L.f("core.manage.count", valid.count)).font(.subheadline).foregroundStyle(Theme.muted)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { operations(valid) }
                VStack(spacing: 8) { operations(valid) }
            }.disabled(valid.isEmpty)
        }
    }

    @ViewBuilder private func operations(_ ids: Set<UUID>) -> some View {
        Menu {
            ForEach(BuiltIn.allCases.map(\.rawValue) + model.state.groups, id: \.self) { key in
                Button(Theme.title(key), systemImage: Theme.symbol(key)) {
                    if model.move(ids, to: key) { selected = [] }
                }.accessibilityIdentifier("core.manage.group." + key)
            }
        } label: {
            Label(L.t("detail.changeGroup"), systemImage: "folder")
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 10).frame(minHeight: 44)
                .background(Theme.sage.opacity(0.16), in: Capsule())
        }.accessibilityIdentifier("core.manage.move")
        ActionButton(title: L.t("core.reminder"), icon: "bell", id: "core.manage.remind", compact: true) {
            model.modal = .itemReminder(ids)
        }
        ActionButton(title: L.t("core.trash.move"), icon: "trash", id: "core.manage.trash", tone: Theme.coral, compact: true) {
            if model.trash(ids) { selected = [] }
        }
    }
}

struct TrashView: View {
    @ObservedObject var model: AppModel
    @State private var pending: UUID?

    var body: some View {
        let items = model.state.items.filter { $0.trashedAt != nil }
            .sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
        PageScroll(title: L.t("core.trash"), id: "core.trash.title", model: model) {
            if items.isEmpty { EmptyPanel(title: L.t("core.empty"), detail: L.t("core.trash.empty")) }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 10) {
                    Label(item.displayTitle, systemImage: "trash").font(.headline)
                    if let date = item.trashedAt { Text(date, style: .date).font(.caption).foregroundStyle(Theme.muted) }
                    ActionButton(title: L.t("action.restore"), icon: "arrow.uturn.backward",
                                 id: "core.trash.restore." + item.id.uuidString, tone: Theme.sage, compact: true) {
                        model.restoreTrash(item.id)
                    }
                    Button(L.t("core.trash.delete"), role: .destructive) { pending = item.id }
                        .frame(minHeight: 44).accessibilityIdentifier("core.trash.delete." + item.id.uuidString)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).paperCard()
            }
        }
        .confirmationDialog(L.t("core.trash.delete"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { id in
            Button(L.t("core.trash.delete"), role: .destructive) { model.deleteTrash(id) }
        } message: { _ in Text(L.t("core.trash.confirm")) }
    }
}

struct TagEditor: View {
    @ObservedObject var model: AppModel
    let id: UUID
    @State private var text = ""

    var body: some View {
        CollectionSheet(title: L.t("core.tags"), model: model) {
            TextField(L.t("core.tags.input"), text: $text, axis: .vertical)
                .lineLimit(2...5).padding(12).paperCard().accessibilityIdentifier("core.tags.input")
            ActionButton(title: L.t("action.save"), icon: "checkmark", id: "core.tags.save", filled: true) {
                if model.storeTags(text, id: id) { model.modal = nil }
            }
        }.onAppear { text = model.state.item(id)?.tags?.joined(separator: ", ") ?? "" }
    }
}

struct ItemReminderEditor: View {
    @ObservedObject var model: AppModel
    let ids: Set<UUID>
    @State private var date = Date.now.addingTimeInterval(3_600)
    @State private var frequency = ReminderRepeat.once
    @State private var busy = false
    @State private var failure: String?

    private var containsReminder: Bool {
        ids.contains { model.state.item($0)?.reminder != nil }
    }

    var body: some View {
        CollectionSheet(title: L.t("core.reminder"), model: model) {
            if ids.count == 1, let id = ids.first, let item = model.state.item(id),
               item.sourceURL != nil, let detected = CaptureText.reminder(in: item.text) {
                Text(L.f("core.reminder.detected", detected.formatted(date: .abbreviated, time: .shortened)))
                    .font(.subheadline).foregroundStyle(Theme.muted)
            }
            DatePicker(L.t("reminder.time"), selection: $date, displayedComponents: [.date, .hourAndMinute])
                .padding(12).paperCard().accessibilityIdentifier("core.reminder.date")
            Picker(L.t("core.reminder.repeat"), selection: $frequency) {
                ForEach(ReminderRepeat.allCases, id: \.self) {
                    Text(L.t("core.repeat." + $0.rawValue)).tag($0)
                }
            }.pickerStyle(.menu).padding(10).paperCard()
            if let failure { Text(failure).foregroundStyle(Theme.ink).accessibilityIdentifier("core.reminder.error") }
            ActionButton(title: L.t("action.save"), icon: "bell", id: "core.reminder.save", filled: true) {
                save(ItemReminder(date: date, frequency: frequency))
            }.disabled(busy)
            if containsReminder {
                ActionButton(title: L.t("core.reminder.remove"), icon: "bell.slash", id: "core.reminder.remove") {
                    save(nil)
                }.disabled(busy)
            }
        }.onAppear {
            guard ids.count == 1, let id = ids.first, let item = model.state.item(id) else { return }
            if let existing = item.reminder {
                date = existing.next(after: .now) ?? date
                frequency = existing.frequency
            } else if item.sourceURL != nil, let detected = CaptureText.reminder(in: item.text) {
                date = detected
            }
        }
    }

    private func save(_ reminder: ItemReminder?) {
        busy = true
        Task {
            defer { busy = false }
            if await model.storeReminder(reminder, ids: ids) { model.modal = nil }
            else { failure = model.notice }
        }
    }
}

struct CollectionSheet<Content: View>: View {
    let title: String
    @ObservedObject var model: AppModel
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    IconButton(title: L.t("action.close"), icon: "xmark", id: "core.sheet.close") { model.modal = nil }
                }
                content
            }.padding(18).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }.background(Theme.paper).foregroundStyle(Theme.ink).tint(Theme.ink)
    }
}
