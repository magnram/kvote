import Foundation
import UserNotifications

struct Notice {
    var key: String     // shown once per key
    var title: String
    var body: String
}

@MainActor
final class Notifier {
    static let shared = Notifier()
    private var waiting: [Notice] = []
    private var busy = false

    /// The keys shown before, the newest last.
    private var shown: [String] {
        get { UserDefaults.standard.stringArray(forKey: "notified") ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(300)), forKey: "notified") }
    }

    /// Asks for permission the first time there is something to show. A notice that macOS refuses is tried again later.
    func post(_ notices: [Notice]) {
        for n in notices where !shown.contains(n.key) && !waiting.contains(where: { $0.key == n.key }) { waiting.append(n) }
        guard !waiting.isEmpty, !busy else { return }
        busy = true
        Task {
            let center = UNUserNotificationCenter.current()
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
            // More can be added while one is being shown.
            while !self.waiting.isEmpty {
                let n = self.waiting.removeFirst()
                guard allowed, !self.shown.contains(n.key) else { continue }
                let c = UNMutableNotificationContent()
                c.title = n.title
                c.body = n.body
                do {
                    try await center.add(UNNotificationRequest(identifier: n.key, content: c, trigger: nil))
                    self.shown.append(n.key)
                } catch { NSLog("Kvote: notification failed: \(error)") }
            }
            self.busy = false
        }
    }
}
