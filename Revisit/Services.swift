import Foundation
import StoreKit
import SwiftUI
import UserNotifications
import Vision

@MainActor
final class Purchases: ObservableObject {
    static let productID = "com.hgsldswk.revisit.pro"
    @Published private(set) var product: Product?
    private var listener: Task<Void, Never>?

    func listen(_ entitlement: @escaping (Bool) -> Void) {
        guard listener == nil else { return }
        listener = Task {
            for await update in StoreKit.Transaction.updates {
                guard !Task.isCancelled, case .verified(let transaction) = update,
                      transaction.productID == Self.productID else { continue }
                entitlement(transaction.revocationDate == nil && !transaction.isUpgraded)
                await transaction.finish()
            }
        }
    }

    deinit { listener?.cancel() }

    func verifiedEntitlement() async -> Bool? {
        for await update in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = update, transaction.productID == Self.productID {
                return transaction.revocationDate == nil && !transaction.isUpgraded
            }
        }
        return nil
    }

    func loadProduct() async throws {
        product = try await Product.products(for: [Self.productID]).first
        guard product != nil else { throw RevisitError.empty }
    }

    func buy() async throws -> Bool {
        if product == nil { try await loadProduct() }
        guard let product else { throw RevisitError.empty }
        switch try await product.purchase() {
        case .success(.verified(let transaction)):
            guard transaction.productID == Self.productID, transaction.revocationDate == nil else { throw RevisitError.stale }
            await transaction.finish()
            return true
        case .success(.unverified): throw RevisitError.storage
        case .pending, .userCancelled: return false
        @unknown default: return false
        }
    }

    func restore() async throws -> Bool {
        try await AppStore.sync()
        return await verifiedEntitlement() == true
    }
}

@MainActor
final class LocalReminders {
    static let id = "revisit.daily"
    private let center = UNUserNotificationCenter.current()
    private var next: Plan?
    private var worker: Task<Void, Never>?

    private struct Plan {
        let enabled: Bool
        let hour: Int
        let minute: Int
        let earliest: Date?
        let items: [Item]
    }

    func status() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func authorize() async throws -> UNAuthorizationStatus {
        _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await status()
    }

    static func allowed(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }

    func schedule(_ state: Library, failure: @escaping () -> Void) {
        let eligible = state.items.filter(\.isPending).map { $0.laterUntil ?? .distantPast }.min()
        next = Plan(enabled: state.preferences.reminder, hour: state.preferences.hour,
                    minute: state.preferences.minute, earliest: eligible,
                    items: state.activeItems.filter { $0.reminder != nil })
        guard worker == nil else { return }
        worker = Task {
            while let plan = self.next {
                self.next = nil
                do { try await self.apply(plan) } catch { failure() }
                do { try await self.applyItems(plan) } catch { failure() }
            }
            self.worker = nil
        }
    }

    private func apply(_ plan: Plan) async throws {
        let previous = await center.pendingNotificationRequests().map(\.identifier)
            .filter { $0 == Self.id || $0.hasPrefix(Self.id + ".") }
        guard plan.enabled, let earliest = plan.earliest, Self.allowed(await status()) else {
            center.removePendingNotificationRequests(withIdentifiers: previous)
            return
        }

        let now = Date()
        let calendar = Calendar.current
        let clock = DateComponents(hour: plan.hour, minute: plan.minute)
        let firstClock = calendar.nextDate(after: now, matching: clock, matchingPolicy: .nextTime) ?? now
        let content = UNMutableNotificationContent()
        content.title = L.t("reminder.title")
        content.body = L.t("reminder.message")
        content.sound = .default
        content.userInfo = ["route": "revisit://today"]
        var kept = Set<String>()

        if earliest <= firstClock {
            let trigger = UNCalendarNotificationTrigger(dateMatching: clock, repeats: true)
            try await center.add(UNNotificationRequest(identifier: Self.id, content: content, trigger: trigger))
            kept.insert(Self.id)
        } else {
            for day in 0..<32 {
                guard self.next == nil,
                      let date = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: earliest)) else { break }
                var matching = calendar.dateComponents([.year, .month, .day], from: date)
                matching.hour = plan.hour
                matching.minute = plan.minute
                let id = Self.id + "." + Library.day(date, calendar: calendar)
                let trigger = UNCalendarNotificationTrigger(dateMatching: matching, repeats: false)
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                kept.insert(id)
            }
        }
        center.removePendingNotificationRequests(withIdentifiers: previous.filter { !kept.contains($0) })
    }

    private func applyItems(_ plan: Plan) async throws {
        let prefix = "revisit.item."
        let previous = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        let now = Date()
        let calendar = Calendar.current
        let slots = ItemReminder.capacity(dailyEnabled: plan.enabled)
        var requests: [(id: UUID, date: Date, matching: DateComponents?)] = []
        var extra: [(id: UUID, date: Date, matching: DateComponents?)] = []
        if Self.allowed(await status()) {
            for item in plan.items {
                guard let reminder = item.reminder, reminder.valid,
                      let first = reminder.next(after: now, calendar: calendar) else { continue }
                let matching = reminder.repeatingComponents(calendar: calendar)
                let trigger = matching.map { UNCalendarNotificationTrigger(dateMatching: $0, repeats: true) }
                if let next = trigger?.nextTriggerDate(), abs(next.timeIntervalSince(first)) < 1 {
                    requests.append((item.id, first, matching))
                } else {
                    requests.append((item.id, first, nil))
                    var cursor = first
                    if matching != nil {
                        for _ in 0..<8 {
                            guard let next = reminder.next(after: cursor, calendar: calendar), next > cursor else { break }
                            extra.append((item.id, next, nil))
                            cursor = next
                        }
                    }
                }
            }
        }
        let chronological: ((id: UUID, date: Date, matching: DateComponents?), (id: UUID, date: Date, matching: DateComponents?)) -> Bool = {
            $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date < $1.date
        }
        let chosen = (requests.sorted(by: chronological) + extra.sorted(by: chronological)).prefix(slots)
        let identified = chosen.map { value in
            (id: prefix + value.id.uuidString + (value.matching == nil ? "." + String(Int(value.date.timeIntervalSince1970)) : ""),
             value: value)
        }
        let keep = Set(identified.map(\.id))
        let obsolete = previous.filter { !keep.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: obsolete)
        let delivered = await center.deliveredNotifications().map { $0.request.identifier }.filter { $0.hasPrefix(prefix) }
        let live = Set(plan.items.map { prefix + $0.id.uuidString })
        center.removeDeliveredNotifications(withIdentifiers: delivered.filter {
            !live.contains(String($0.split(separator: ".").prefix(3).joined(separator: ".")))
        })
        for request in identified {
            let content = UNMutableNotificationContent()
            content.title = L.t("core.reminder")
            content.body = L.t("core.reminder.body")
            content.sound = .default
            content.userInfo = ["route": "revisit://item/" + request.value.id.uuidString]
            let trigger: UNNotificationTrigger
            if let matching = request.value.matching {
                trigger = UNCalendarNotificationTrigger(dateMatching: matching, repeats: true)
            } else {
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, request.value.date.timeIntervalSinceNow), repeats: false)
            }
            try await center.add(UNNotificationRequest(identifier: request.id, content: content, trigger: trigger))
        }
    }
}

enum TextSearch {
    static func results(_ query: String, items: [Item], repository: Repository) -> [Item] {
        let needles = query.split(whereSeparator: \.isWhitespace).map(String.init)
        func matches(_ text: String) -> Bool {
            needles.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
        }
        return items.filter { item in
            let fields = [item.title, item.text, item.note ?? "", item.url ?? "", (item.tags ?? []).joined(separator: " ")].joined(separator: " ")
            if matches(fields) { return true }
            return matches(fields + " " + recognized(item, repository: repository))
        }.sorted { $0.savedAt > $1.savedAt }
    }

    static func recognized(_ item: Item, repository: Repository) -> String {
        guard let url = repository.attachmentURL(item.attachment) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if let supported = try? request.supportedRecognitionLanguages() {
            let chosen = ["en-US", "zh-Hans", "zh-Hant", "ja-JP"].filter { supported.contains($0) }
            if !chosen.isEmpty { request.recognitionLanguages = chosen }
        }
        guard (try? VNImageRequestHandler(url: url).perform([request])) != nil else { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
