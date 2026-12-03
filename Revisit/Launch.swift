import Foundation

enum Launch {
    #if DEBUG
    static let args = ProcessInfo.processInfo.arguments
    #else
    static let args: [String] = []
    #endif
    static let seed = args.contains("-seed")
    static let testing = seed || args.contains("-test-state")
    static let fresh = args.contains("-reset-state")
    static let demo = args.contains("-store-shots")
    static let skipPaywall = args.contains("-skip-first-paywall")
    static let firstPaywall = args.contains("-first-paywall")
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    static let appName = "Saved & Revisit"
    static let email = "2522855586@qq.com"
    static let feedbackSubject = appName + " " + version + " Feedback"

    static var feedbackURL: URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = email
        parts.queryItems = [URLQueryItem(name: "subject", value: feedbackSubject)]
        return parts.url
    }

    static var storeURL: URL? {
        let id = Bundle.main.object(forInfoDictionaryKey: "APP_STORE_ID") as? String ?? ""
        guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return URL(string: "https://apps.apple.com/app/id" + id)
    }

    static var repository: Repository? {
        if testing {
            let raw = ProcessInfo.processInfo.environment["REVISIT_TEST_STATE"] ?? "fixtures"
            let name = raw.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) == nil ? "fixtures" : raw
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("RevisitTests", isDirectory: true)
                .appendingPathComponent(name, isDirectory: true)
            if fresh, FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            return Repository(root: root)
        }
        return try? Repository.shared()
    }
}
