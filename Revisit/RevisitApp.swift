import StoreKit
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class RouteDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    @Published var route: URL?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let value = response.notification.request.content.userInfo["route"] as? String
        Task { @MainActor in
            self.route = value.flatMap { URL(string: $0) }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

@main
struct RevisitApp: App {
    @StateObject private var model = AppModel()
    @UIApplicationDelegateAdaptor(RouteDelegate.self) private var routes

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .preferredColorScheme(.light)
                .onOpenURL { self.model.open($0) }
                .onReceive(routes.$route) { route in
                    guard let route else { return }
                    self.model.open(route)
                }
        }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        ZStack {
            Theme.paper.ignoresSafeArea()
            if model.ready {
                screen
            } else {
                ProgressView().tint(Theme.ink)
            }
        }
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let notice = self.model.notice { self.message(notice) }
                if self.model.undoInfo != nil { self.undoBar }
                if self.model.ready && self.model.focus == nil && self.model.pages.isEmpty { self.tabBar }
            }
        }
        .sheet(item: $model.modal, onDismiss: { self.model.runDeferredRoute() }) { modal in
            switch modal {
            case .paywall: Paywall(model: self.model, purchases: self.model.purchases)
            case .web(let url): WebSheet(url: url).ignoresSafeArea()
            case .photo(let url): PhotoSheet(url: url) { self.model.modal = nil }
            case .share(let milestone): SharePreview(model: self.model, milestone: milestone)
            case .activity(let payload): ActivityPanel(payload: payload) { self.model.modal = nil }
            case .scan: ScanLinkView(model: self.model)
            case .linkCode(let url): LinkCodeSheet(model: self.model, url: url)
            case .itemReminder(let ids): ItemReminderEditor(model: self.model, ids: ids)
            case .tagEditor(let id): TagEditor(model: self.model, id: id)
            }
        }
        .task { await self.model.firstOpen() }
        .onChange(of: phase) { _, phase in if phase == .active { self.model.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in self.model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in self.model.refresh() }
        .task(id: reviewReady) {
            guard self.reviewReady else { return }
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            if self.reviewReady && self.model.claimReview() { self.requestReview() }
        }
    }

    private var reviewReady: Bool {
        phase == .active && model.ready && model.tab == .today && model.pages.isEmpty && model.focus == nil &&
            model.modal == nil && model.undoInfo == nil && model.notice == nil && model.pendingMilestone == nil &&
            model.state.mayReview(version: Launch.version)
    }

    @ViewBuilder private var screen: some View {
        if let focus = model.focus, let item = model.state.item(focus) {
            FocusView(model: model, item: item).id(focus)
        } else if let page = model.pages.last {
            detail(page).id(page)
        } else {
            switch model.tab {
            case .today: TodayView(model: model)
            case .inbox: InboxView(model: model)
            case .settings: SettingsView(model: model)
            }
        }
    }

    @ViewBuilder private func detail(_ page: Page) -> some View {
        switch page {
        case .group(let group): GroupView(model: model, group: group)
        case .detail(let id):
            if let item = model.state.item(id) { DetailView(model: model, item: item) }
            else {
                PageScroll(title: L.t("detail.title"), id: "detail.title", model: self.model) {
                    Text(RevisitError.stale.message)
                }
            }
        case .history: HistoryView(model: model)
        case .help: HelpView(model: model)
        case .search: SearchView(model: model)
        case .rules: RuleView(model: model)
        case .widget: WidgetPreview(model: model)
        case .milestones: MilestonesView(model: model)
        case .add: AddCollectionView(model: model)
        case .trash: TrashView(model: model)
        case .tags: LabelFilterView(model: model, tag: nil)
        case .tag(let tag): LabelFilterView(model: model, tag: tag)
        case .manage(let group): BatchCollectionView(model: model, group: group)
        case .recipe(let id):
            if let item = model.state.item(id), let recipe = item.recipe {
                RecipeStepsView(model: model, item: item, recipe: recipe)
            }
        case .map(let id):
            if let item = model.state.item(id), let place = item.place { SavedPlaceView(model: model, place: place) }
        case .ask: CollectionQuestionView(model: model)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            tab(.today, icon: "calendar")
            tab(.inbox, icon: "tray")
            tab(.settings, icon: "gearshape")
        }
        .padding(.horizontal, 14).padding(.top, 7).padding(.bottom, 2)
        .background(.white)
        .overlay(alignment: .top) { Divider().allowsHitTesting(false) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("main.tabs")
    }

    private func tab(_ tab: MainTab, icon: String) -> some View {
        Button {
            self.model.select(tab)
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                        .frame(width: 46, height: 25)
                    if tab == .inbox && self.model.waiting.count > 0 {
                        Text(self.model.waiting.count > 99 ? "99+" : String(self.model.waiting.count))
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .padding(.horizontal, 4).padding(.vertical, 2)
                            .background(Theme.apricot, in: Capsule()).offset(x: 6, y: -4)
                    }
                }
                Text(L.t(tab == .today ? "nav.today" : "tab." + tab.rawValue)).font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 49)
            .background(self.model.tab == tab ? Theme.apricot.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(model.tab == tab ? Theme.ink : Theme.muted)
        .accessibilityAddTraits(model.tab == tab ? .isSelected : [])
        .accessibilityIdentifier("tab." + tab.rawValue)
    }

    private var undoBar: some View {
        HStack(spacing: 8) {
            Text(L.t("action.processed")).font(.subheadline.weight(.semibold))
            Spacer()
            Button {
                self.model.undo()
            } label: {
                Text(L.t("action.undo")).font(.subheadline.bold())
                    .frame(minWidth: 58, minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("review.undo")
        }.padding(.horizontal, 14).background(Theme.sage.opacity(0.25))
    }

    private func message(_ notice: String) -> some View {
        HStack(spacing: 8) {
            Text(notice).font(.footnote.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
            IconButton(title: L.t("action.close"), icon: "xmark", id: "notice.close") { self.model.notice = nil }
        }.padding(.horizontal, 13).padding(.vertical, 4).background(Theme.apricot.opacity(0.22))
    }
}
