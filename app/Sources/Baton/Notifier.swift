import Foundation
import UserNotifications

/// Tells the user when an account nears a limit or its sign-in is about to expire.
/// Each warning is sent once per limit window (or per sign-in); what was sent is
/// remembered in UserDefaults, so reopening the app does not repeat it.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Off in snapshot mode, and when run outside an app bundle (no notification centre).
    private let enabled = Bundle.main.bundleIdentifier != nil
        && ProcessInfo.processInfo.environment["BATON_SNAPSHOT"] == nil
    private let defaults = UserDefaults.standard
    private var asked = false

    /// Usage older than this says nothing about now, so it never triggers a warning.
    private let freshness: TimeInterval = 15 * 60

    func check(_ accounts: [Account]) {
        guard enabled else { return }
        let now = Date().timeIntervalSince1970
        for a in accounts where a.loggedIn != false {
            if let u = a.usage, let asOf = u.asOf, now - asOf < freshness {
                for (key, title, window) in [("5h", "5-hour", u.fiveHour), ("7d", "weekly", u.sevenDay)] {
                    guard let w = window, let reset = w.resetsAt else { continue }
                    let level = w.pct >= 100 ? 100 : w.pct >= 80 ? 80 : 0
                    guard level > 0 else { continue }
                    // One warning per level per window. The reset time names the window.
                    let k = "warned.\(a.name).\(key)", mark = String(Int(reset / 3600))
                    let old = (defaults.string(forKey: k) ?? "").split(separator: "@").map(String.init)
                    let oldLevel = old.count == 2 && old[1] == mark ? Int(old[0]) ?? 0 : 0
                    guard level > oldLevel else { continue }
                    defaults.set("\(level)@\(mark)", forKey: k)
                    let room = Self.mostRoom(accounts, besides: a)
                    if level == 100 {
                        send("\(a.displayName) reached its \(title) limit",
                             room.map { "Run “baton pass” to continue on \($0.displayName)." }
                                ?? "It resets \(Usage.resetText(w, weekly: key == "7d") ?? "soon").")
                    } else {
                        send("\(a.displayName) has used \(w.pct)% of its \(title) limit",
                             room.map { "\($0.displayName) has the most room (\($0.usage?.peak ?? 0)% used)." }
                                ?? "It resets \(Usage.resetText(w, weekly: key == "7d") ?? "soon").")
                    }
                }
            }
            if a.loggedIn == true, let d = a.daysLeft, (0...3).contains(d), let exp = a.expiresAt {
                let k = "warned.\(a.name).expiry"
                guard defaults.string(forKey: k) != exp else { continue }
                defaults.set(exp, forKey: k)
                send("Sign-in for \(a.displayName) expires \(d == 0 ? "today" : "in \(d) day\(d == 1 ? "" : "s")")",
                     "Open Baton and choose Sign In Again to renew it.")
            }
        }
    }

    /// The other signed-in account with the lowest known usage, if any is under 80%.
    private static func mostRoom(_ accounts: [Account], besides a: Account) -> Account? {
        accounts.filter { $0.name != a.name && $0.loggedIn == true && ($0.usage?.peak ?? 100) < 80 }
            .min { ($0.usage?.peak ?? 100) < ($1.usage?.peak ?? 100) }
    }

    private func send(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        let post = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        guard !asked else { post(); return }
        asked = true
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { _, _ in post() }
    }

    /// A menu bar app is rarely "in the background" as macOS sees it; show the banner anyway.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
