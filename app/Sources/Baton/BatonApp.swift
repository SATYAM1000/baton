import SwiftUI

@main
struct BatonApp: App {
    @StateObject private var store = AccountStore()

    init() {
        if let path = ProcessInfo.processInfo.environment["BATON_SNAPSHOT"] {
            Snapshot.schedule(to: path)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView()
                .environmentObject(store)
        } label: {
            // The active account sits in the menu bar, so you always know which login new sessions use.
            // With usage tracking on, its fullest limit sits beside the name; the icon
            // turns into a warning from 80% (menu bar text can't carry colour).
            let a = store.active
            let pct = a?.loggedIn == false ? nil : a?.usage?.peak
            HStack(spacing: 4) {
                Image(systemName: (pct ?? 0) >= 80 ? "exclamationmark.triangle.fill" : "arrow.triangle.swap")
                Text((a?.displayName ?? "Baton") + (pct.map { " \($0)%" } ?? ""))
            }
        }
        .menuBarExtraStyle(.window)
    }
}

/// Development aid: BATON_SNAPSHOT=/path.png opens the panel in a window,
/// saves a picture of it once accounts have loaded, and quits.
@MainActor
enum Snapshot {
    static var window: NSWindow?

    static func schedule(to path: String) {
        DispatchQueue.main.async {
            let store = AccountStore()
            if ProcessInfo.processInfo.environment["BATON_SNAPSHOT_SIGNIN"] != nil { store.showSignInForSnapshot() }
            let host = NSHostingController(rootView: PanelView().environmentObject(store)
                .background(Color(nsColor: .windowBackgroundColor)))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.borderless]
            w.backgroundColor = .windowBackgroundColor
            w.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["BATON_SNAPSHOT_LIGHT"] == nil ? .darkAqua : .aqua)
            w.center()
            w.orderFrontRegardless()
            window = w
            Task {
                for _ in 0..<100 where store.accounts.isEmpty || store.isLoading {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
                save(w, to: path)
                NSApp.terminate(nil)
            }
        }
    }

    static func save(_ w: NSWindow, to path: String) {
        guard let view = w.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
