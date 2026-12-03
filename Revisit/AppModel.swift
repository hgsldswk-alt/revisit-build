import Foundation
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

enum MainTab: String, CaseIterable { case today, inbox, settings }

enum Page: Hashable {
    case group(String), detail(UUID), history, help, search, rules, widget, milestones
    case add, trash, tags, tag(String), manage(String?), recipe(UUID), map(UUID), ask
}

enum Modal: Identifiable {
    case paywall, web(URL), photo(URL), share(Milestone?), scan, linkCode(URL), itemReminder(Set<UUID>), tagEditor(UUID)
    case activity(ActivityPayload)
    var id: String {
        switch self {
        case .paywall: "paywall"
        case .web(let url): "web:" + url.absoluteString
        case .photo(let url): "photo:" + url.absoluteString
        case .share(let milestone): "share:" + (milestone?.rawValue ?? "week")
        case .scan: "scan"
        case .linkCode(let url): "code:" + url.absoluteString
        case .itemReminder: "itemReminder"
        case .tagEditor(let id): "tagEditor:" + id.uuidString
        case .activity(let content): "activity:" + content.id.uuidString
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var state = Library()
    @Published var tab = MainTab.today
    @Published var pages: [Page] = []
    @Published var focus: UUID?
    @Published var modal: Modal?
    @Published var notice: String?
    @Published private(set) var undoInfo: ReviewUndo?
    @Published private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var ready = false
    @Published private(set) var pendingMilestone: Milestone?
    @Published var working = false

    let repository: Repository?
    let purchases = Purchases()
    private let reminders = LocalReminders()
    private var booted = false
    private var undoTask: Task<Void, Never>?
    private var undoFromFocus = false
    private var lastReminderState: Library?
    private var deferredRoute: URL?

    init(repository: Repository? = Launch.repository) { self.repository = repository }

    var startedToday: [Item] {
        guard let queue = state.queue else { return [] }
        return queue.ids.compactMap { self.state.item($0) }
    }

    var openToday: [UUID] { state.queue?.remaining ?? [] }
    var waiting: [Item] { CollectionActions.ordered(state.items.filter(\.isPending)) }

    var fourthAvailable: Bool {
        guard !state.preferences.pro, let queue = state.queue, queue.decisions.count == 3 else { return false }
        return state.items.contains { !queue.ids.contains($0.id) && $0.eligible(on: .now) }
    }

    func firstOpen() async {
        guard !booted else { return }
        booted = true
        let imageData = Launch.seed ? UIImage(named: "BookmarkSun")?.pngData() : nil
        let demoMedia = imageData.flatMap { try? JPEG.prepare($0) }
        _ = transact { state in
            if Launch.seed && state.items.isEmpty {
                var path: String?
                if let demoMedia, let repository = self.repository {
                    let name = "Attachments/" + Item.digest(demoMedia) + ".jpg"
                    let photo = Item(kind: .image, title: "", attachment: name)
                    try repository.restoreAttachments([name: demoMedia], for: [photo])
                    path = name
                }
                Fixtures.install(in: &state, demoAttachment: path)
            }
            state.prepare(at: .now)
        }
        if !Launch.testing {
            purchases.listen { [weak self] pro in self?.setPro(pro) }
            if let verified = await purchases.verifiedEntitlement() { setPro(verified) }
        }
        if (Launch.firstPaywall || (!Launch.skipPaywall && !state.preferences.seenPaywall)),
           !state.preferences.pro, repository != nil {
            if transact({ $0.preferences.seenPaywall = true }) != nil { modal = .paywall }
        }
        ready = true
        if let route = deferredRoute {
            deferredRoute = nil
            open(route)
        }
        refreshEffects(force: true)
    }

    func refresh() {
        guard booted else { return }
        _ = transact { state in
            if self.focus == nil { state.prepare(at: .now) }
        }
        refreshEffects(force: true)
    }

    func open(_ url: URL) {
        guard url.scheme == "revisit", let host = url.host, ["today", "premium", "item"].contains(host) else { return }
        guard ready, modal?.id != "paywall" else { deferredRoute = url; return }
        modal = nil
        if host == "item", let id = UUID(uuidString: url.lastPathComponent) {
            select(.inbox)
            refresh()
            if state.item(id) != nil { pages = [.detail(id)] }
            return
        }
        select(.today)
        if url.host == "premium" {
            if !state.preferences.pro { modal = .paywall }
            return
        }
        refresh()
        if let id = UUID(uuidString: url.lastPathComponent), openToday.contains(id) {
            focus = id
        } else {
            focus = openToday.first
        }
    }

    func runDeferredRoute() {
        guard let url = deferredRoute, modal == nil else { return }
        deferredRoute = nil
        open(url)
    }

    func select(_ tab: MainTab) {
        if self.tab != tab || !pages.isEmpty { pages = [] }
        self.tab = tab
        focus = nil
    }

    func start() {
        if let first = openToday.first { focus = first }
        else if fourthAvailable { modal = .paywall }
    }

    func closeFocus() { focus = nil; refresh() }

    func process(_ item: Item, action: ReviewAction) {
        let wasFocused = focus != nil
        let now = Date()
        guard let change = transact({ state -> ReviewUndo in
            let undo = try state.process(item.id, action, at: now)
            state.prepare(at: now)
            return undo
        }) else { return }
        undoInfo = change
        undoFromFocus = wasFocused
        undoTask?.cancel()
        undoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.undoInfo = nil
            self.settleMilestones()
        }
        if wasFocused {
            focus = openToday.first
            let announcement = focus.flatMap { self.state.item($0)?.displayTitle } ?? L.t("today.finished")
            UIAccessibility.post(notification: .announcement,
                                 argument: announcement + " " + L.f("today.remaining", openToday.count))
        }
        refreshEffects()
    }

    func undo() {
        guard let undoInfo, transact({ try $0.undo(undoInfo, at: .now) }) != nil else { return }
        self.undoInfo = nil
        undoTask?.cancel()
        if undoFromFocus, tab == .today, pages.isEmpty, openToday.contains(undoInfo.item) { focus = undoInfo.item }
        refreshEffects()
        settleMilestones()
    }

    func restore(_ item: Item) {
        guard transact({ (state: inout Library) -> Void in
            try state.restore(item.id)
            state.prepare(at: .now)
        }) != nil else { return }
        if undoInfo?.item == item.id {
            undoInfo = nil
            undoTask?.cancel()
        }
        notice = L.t("history.restored")
        refreshEffects()
    }

    func move(_ item: Item, to group: String) {
        _ = move([item.id], to: group)
    }

    func note(_ text: String, for id: UUID) {
        _ = transact { state in
            try state.edit([id]) { $0.note = String(text.prefix(16_000)) }
        }
    }

    @discardableResult func capture(_ value: String) -> Bool {
        guard var item = CaptureText.input(value) else { return false }
        LocalContent.apply(to: &item)
        guard item.valid, let outcome = transact({ state -> String in
            if state.items.contains(where: { $0.key == item.key && $0.trashedAt != nil }) { return "core.savedInTrash" }
            state.merge([item], updatingContent: true)
            state.prepare(at: .now)
            return "capture.saved"
        }) else { return false }
        notice = L.t(outcome)
        refreshEffects()
        return true
    }

    @discardableResult func move(_ ids: Set<UUID>, to group: String) -> Bool {
        transact { try $0.move(ids, to: group) } != nil
    }

    func togglePin(_ id: UUID) {
        _ = transact { state in try state.edit([id]) { $0.pinnedAt = $0.pinnedAt == nil ? .now : nil } }
    }

    func storeTags(_ raw: String, id: UUID) -> Bool {
        let separators = CharacterSet(charactersIn: ",，、;；\n")
        let tags = CollectionActions.tags(raw.components(separatedBy: separators))
        return transact { state in try state.edit([id]) { $0.tags = tags.isEmpty ? nil : tags } } != nil
    }

    @discardableResult func trash(_ ids: Set<UUID>) -> Bool {
        guard transact({ try $0.trash(ids, at: .now) }) != nil else { return false }
        if let undoInfo, ids.contains(undoInfo.item) {
            self.undoInfo = nil
            undoTask?.cancel()
        }
        if let focus, ids.contains(focus) { self.focus = openToday.first }
        if case .detail(let id)? = pages.last, ids.contains(id) { pages.removeLast() }
        notice = L.t("core.trashed")
        refreshEffects()
        return true
    }

    func restoreTrash(_ id: UUID) {
        guard transact({ try $0.restoreTrash(id, at: .now) }) != nil else { return }
        notice = L.t("history.restored")
        refreshEffects()
    }

    func deleteTrash(_ id: UUID) {
        _ = transact { try $0.deleteTrash(id) }
    }

    func storeReminder(_ reminder: ItemReminder?, ids: Set<UUID>) async -> Bool {
        if let reminder {
            guard reminder.valid, reminder.date > .now else { notice = L.t("core.reminder.future"); return false }
            if !Launch.testing {
                do {
                    notificationStatus = try await reminders.authorize()
                    guard LocalReminders.allowed(notificationStatus) else { notice = L.t("reminder.denied"); return false }
                } catch {
                    notice = L.t("reminder.failed")
                    return false
                }
            }
        }
        guard let saved = transact({ state -> Bool in
            if reminder != nil {
                let others = state.activeItems.filter { !ids.contains($0.id) && $0.reminder?.next(after: .now) != nil }
                guard others.count + ids.count <= ItemReminder.capacity(dailyEnabled: state.preferences.reminder) else { return false }
            }
            try state.edit(ids) { $0.reminder = reminder }
            return true
        }) else { return false }
        guard saved else { notice = L.t("core.reminder.capacity"); return false }
        refreshEffects()
        return true
    }

    func enrichLocal(_ item: Item, recognized: String) {
        _ = transact { state in
            let rules = state.preferences.pro ? state.rules : state.rules.filter { BuiltIn(rawValue: $0.group) != nil }
            try state.edit([item.id]) {
                if !recognized.isEmpty, !$0.text.contains(recognized) {
                    let components = [$0.text, recognized].filter { !$0.isEmpty }
                    $0.text = CaptureText.clipped(components.joined(separator: "\n"), bytes: 160_000)
                }
                LocalContent.apply(to: &$0)
                $0.group = Grouping.resolve($0, rules: rules)
            }
        }
    }

    func authorizeReminders(_ enabled: Bool) async {
        guard !Launch.testing else { return }
        do {
            if enabled {
                let current = try await reminders.authorize()
                notificationStatus = current
                guard LocalReminders.allowed(current) else {
                    notice = L.t("reminder.denied")
                    return
                }
            }
            guard let saved = transact({ state -> Bool in
                if enabled && state.activeItems.filter({ $0.reminder?.next(after: .now) != nil }).count >
                    ItemReminder.capacity(dailyEnabled: true) { return false }
                state.preferences.reminder = enabled
                return true
            }) else { return }
            guard saved else { notice = L.t("core.reminder.capacity"); return }
            refreshEffects(force: true)
        } catch {
            notice = L.t("reminder.failed")
        }
    }

    func time(_ date: Date) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        _ = transact {
            $0.preferences.hour = parts.hour ?? 8
            $0.preferences.minute = parts.minute ?? 0
        }
        refreshEffects(force: true)
    }

    func setLimit(_ limit: Int) {
        guard state.preferences.pro else { modal = .paywall; return }
        _ = transact { $0.preferences.dailyLimit = min(10, max(1, limit)) }
    }

    func widgetPrivacy(_ setting: WidgetPrivacy) {
        guard state.preferences.pro else { modal = .paywall; return }
        _ = transact { $0.preferences.widgetPrivacy = setting }
    }

    func setPro(_ pro: Bool) {
        _ = transact { state in
            guard state.preferences.pro != pro else { return }
            state.preferences.pro = pro
            if pro {
                for index in state.items.indices where state.items[index].manualGroup != true {
                    let group = Grouping.resolve(state.items[index], rules: state.rules)
                    state.items[index].group = group
                }
            }
        }
    }

    func gate(_ feature: PremiumFeature) -> Bool {
        if feature.allowed(pro: state.preferences.pro, used: state.preferences.used) { return true }
        modal = .paywall
        return false
    }

    @discardableResult func transact<T>(_ update: (inout Library) throws -> T) -> T? {
        do {
            guard let repository else { throw RevisitError.container }
            let (updated, result) = try repository.change(update)
            if updated != state {
                state = updated
                if !Launch.testing { WidgetCenter.shared.reloadTimelines(ofKind: Repository.widgetKind) }
            }
            return result
        } catch {
            notice = (error as? RevisitError ?? .storage).message
            return nil
        }
    }

    func markSuccess(_ feature: PremiumFeature) {
        _ = transact { state in
            let pro = state.preferences.pro
            feature.record(pro: pro, succeeded: true, used: &state.preferences.used)
        }
    }

    func apply(_ preview: ImportPreview, feature: PremiumFeature?) -> Bool {
        guard feature.map({ gate($0) }) ?? true, let repository else { return false }
        var counts = 0
        guard let changed = transact({ state -> Bool in
            guard preview.changesLibrary(state) else { return false }
            let before = state
            counts = try preview.apply(to: &state, repository: repository)
            let changed = state != before
            let pro = state.preferences.pro
            feature?.record(pro: pro, succeeded: changed, used: &state.preferences.used)
            state.prepare(at: .now)
            return changed
        }) else { return false }
        if changed {
            notice = counts == 0 ? L.t("transfer.metadataApplied") : L.f("transfer.finished", counts)
        } else {
            notice = L.t("transfer.noChanges")
        }
        refreshEffects()
        return changed
    }

    func createGroup(_ name: String) -> Bool {
        guard gate(.customGroup), RuleCode.nameValid(name), BuiltIn(rawValue: name) == nil else { return false }
        return transact { state -> Bool in
            guard !state.groups.contains(name) else { throw RevisitError.empty }
            state.groups.append(name)
            let pro = state.preferences.pro
            PremiumFeature.customGroup.record(pro: pro, succeeded: true, used: &state.preferences.used)
            return true
        } ?? false
    }

    func renameGroup(_ original: String, to name: String) -> Bool {
        guard state.preferences.pro else { modal = .paywall; return false }
        guard RuleCode.nameValid(name), BuiltIn(rawValue: name) == nil else {
            notice = RevisitError.invalidCode.message
            return false
        }
        return transact { state -> Bool in
            guard let index = state.groups.firstIndex(of: original), !state.groups.contains(name) else {
                throw RevisitError.empty
            }
            state.groups[index] = name
            for index in state.items.indices where state.items[index].group == original { state.items[index].group = name }
            for index in state.rules.indices where state.rules[index].group == original { state.rules[index].group = name }
            return true
        } ?? false
    }

    func saveRules(_ incoming: [GroupRule], replace: Bool) -> Bool {
        let customCount = incoming.filter { BuiltIn(rawValue: $0.group) == nil }.count
        let paid = customCount > 0
        guard state.preferences.pro || customCount <= 1 else { modal = .paywall; return false }
        guard !paid || gate(.customGroup) else { return false }
        return transact { state -> Bool in
            let before = state
            for rule in incoming {
                if let index = state.rules.firstIndex(where: { $0.domain == rule.domain }) {
                    if !replace { continue }
                    state.rules[index] = rule
                } else { state.rules.append(rule) }
                if BuiltIn(rawValue: rule.group) == nil, !state.groups.contains(rule.group) { state.groups.append(rule.group) }
                let applicable = state.preferences.pro ? state.rules :
                    state.rules.filter { BuiltIn(rawValue: $0.group) != nil || $0 == rule }
                for index in state.items.indices where state.items[index].manualGroup != true {
                    let item = state.items[index]
                    let host = item.sourceURL?.host?.lowercased() ?? ""
                    if host == rule.domain || host.hasSuffix("." + rule.domain) {
                        state.items[index].group = Grouping.resolve(item, rules: applicable)
                    }
                }
            }
            let changed = before != state
            if paid {
                let pro = state.preferences.pro
                PremiumFeature.customGroup.record(pro: pro, succeeded: changed, used: &state.preferences.used)
            }
            return changed
        } ?? false
    }

    func settleMilestones() {
        guard undoInfo == nil, !Launch.demo else { return }
        _ = transact { _ = $0.unlockMilestones(at: .now) }
        pendingMilestone = Milestone.allCases.first { self.state.milestones.contains($0) && !self.state.shownMilestones.contains($0) }
    }

    func acknowledge(_ milestone: Milestone) {
        _ = transact { _ = $0.shownMilestones.insert(milestone) }
        pendingMilestone = Milestone.allCases.first { self.state.milestones.contains($0) && !self.state.shownMilestones.contains($0) }
    }

    func claimReview() -> Bool {
        guard ready, !Launch.testing, tab == .today, pages.isEmpty, focus == nil, notice == nil,
              modal == nil, undoInfo == nil, pendingMilestone == nil, state.mayReview(version: Launch.version) else { return false }
        return transact { $0.preferences.reviewVersions.insert(Launch.version).inserted } ?? false
    }

    func refreshEffects(force: Bool = false) {
        guard !Launch.testing else { return }
        if force || lastReminderState != state {
            lastReminderState = state
            reminders.schedule(state) { [weak self] in self?.notice = L.t("reminder.failed") }
        }
        if force {
            Task { [weak self] in
                guard let self else { return }
                self.notificationStatus = await self.reminders.status()
            }
        }
        settleMilestones()
    }
}
