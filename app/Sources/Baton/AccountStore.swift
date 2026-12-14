import AppKit
import ServiceManagement
import SwiftUI

/// A sign-in running in the browser.
struct SignIn: Equatable {
    let account: String      // folder id
    let isNew: Bool          // created for this sign-in; removed again if it fails
    var failed: String?
}

@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var signIn: SignIn?
    private var signInProcess: Process?
    private var signInOutput = ""
    private var cancelled = false

    @Published private(set) var accounts: [Account] = [] {
        didSet { Notifier.shared.check(accounts) }
    }
    @Published private(set) var isLoading = false
    @Published var message: String?
    @Published var error: String?

    @Published var terminalID: String =
        UserDefaults.standard.string(forKey: "terminalApp") ?? TerminalApp.installed.first?.rawValue ?? TerminalApp.terminal.rawValue {
        didSet { UserDefaults.standard.set(terminalID, forKey: "terminalApp") }
    }
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    /// Whether Claude Code reports each account's usage to Baton (`baton usage`).
    @Published private(set) var usageTracking = false

    private var timer: Timer?
    private var activeTimer: Timer?
    private var activeOnDisk: String?
    private var usageStamp: TimeInterval = 0
    private var usageChecked = Date.distantPast
    /// True while `error` came from refresh(). A later good refresh clears only
    /// that one, never an error from something the user just did.
    private var refreshFailed = false

    /// Accounts hidden from the panel. Display only: nothing on disk changes.
    @Published private(set) var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hiddenAccounts") ?? []) {
        didSet { UserDefaults.standard.set(Array(hidden).sorted(), forKey: "hiddenAccounts") }
    }
    var visibleAccounts: [Account] { accounts.filter { $0.active || !hidden.contains($0.name) } }
    var hiddenAccounts: [Account] { accounts.filter { !$0.active && hidden.contains($0.name) } }

    func hide(_ account: Account) {
        hidden.insert(account.name)
        message = "Hid \(account.displayName). Show it again in Settings."
    }
    func unhide(_ account: Account) { hidden.remove(account.name) }

    var active: Account? { accounts.first(where: \.active) }
    var terminal: TerminalApp { TerminalApp(rawValue: terminalID) ?? .terminal }

    init() {
        // Quitting cancels a sign-in in progress (the CLI also stops if we are killed).
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.signInProcess?.terminate() }
        }
        BatonCLI.updateInstalledCopy()
        Task { await refresh() }
        // Login expiry changes slowly; a background check every 10 minutes is enough.
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
        // `baton use` or `baton pass` in a terminal changes the active account;
        // the menu bar should say so at once. Reading one tiny file is cheap.
        activeOnDisk = Self.readActive()
        activeTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkActive(); self?.checkUsage() }
        }
        Task { await loadUsageTracking() }
    }

    // MARK: active account changed outside the app

    private static func readActive() -> String {
        let raw = (try? String(contentsOf: BatonCLI.home.appendingPathComponent(".claude-active"), encoding: .utf8)) ?? ""
        let name = raw.split(separator: "\n").first.map(String.init) ?? ""
        return name.isEmpty || name == "1" ? "main" : name
    }

    private func checkActive() {
        let now = Self.readActive()
        guard now != activeOnDisk else { return }
        activeOnDisk = now
        if accounts.contains(where: { $0.name == now }) {
            for i in accounts.indices { accounts[i].active = accounts[i].name == now }
        }
        // The other account may also be new, or have fresh usage: check properly too.
        Task { await refresh() }
    }

    // MARK: usage tracking

    /// When any account's usage file was last written (0 if none).
    private func newestUsage() -> TimeInterval {
        accounts.map { a -> TimeInterval in
            let dir = BatonCLI.home.appendingPathComponent(a.isMain ? ".claude" : ".claude-acc\(a.name)")
            let attrs = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(".baton-usage.json").path)
            return (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }.max() ?? 0
    }

    /// A running session reports usage after every reply. Pick that up for the
    /// menu bar without re-checking every login: at most every 10 seconds.
    private func checkUsage() {
        guard usageTracking, !isLoading, Date().timeIntervalSince(usageChecked) >= 10 else { return }
        let stamp = newestUsage()
        guard stamp != usageStamp else { return }
        usageStamp = stamp
        usageChecked = Date()
        Task {
            guard let out = try? await BatonCLI.run(["list", "--json", "--fast"]),
                  let fresh = try? JSONDecoder().decode([Account].self, from: Data(out.utf8)) else { return }
            for f in fresh {
                if let i = accounts.firstIndex(where: { $0.name == f.name }), accounts[i].usage != f.usage {
                    accounts[i].usage = f.usage
                }
            }
        }
    }

    private func loadUsageTracking() async {
        usageTracking = (try? await BatonCLI.run(["usage", "--status"]))?.trimmingCharacters(in: .whitespacesAndNewlines) == "on"
    }

    func setUsageTracking(_ on: Bool) async {
        do {
            try await BatonCLI.run(["usage", on ? "--enable" : "--disable"])
            message = on ? "Usage tracking is on. Each account’s usage shows up after its next session."
                         : "Usage tracking is off. Your status line is back as it was."
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        refreshFailed = false
        await loadUsageTracking()
        await refresh()
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            accounts = try await BatonCLI.list()
            // No account could be checked: most likely claude itself is missing.
            if !accounts.isEmpty, accounts.allSatisfy({ $0.loggedIn == nil }),
               (try? await BatonCLI.run(["__claude"])) == nil {
                error = "Claude Code wasn’t found, so logins can’t be checked. Install it, then check again."
                refreshFailed = true
            } else if refreshFailed {
                error = nil
                refreshFailed = false
            }
        } catch {
            self.error = error.localizedDescription
            refreshFailed = true
        }
    }

    func use(_ account: Account) async {
        await perform(["use", account.name], done: "New sessions use \(account.displayName).")
    }

    func rename(_ account: Account, to newName: String) async {
        let n = newName.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != account.displayName else { return }
        await perform(["rename", account.name, n], done: "Renamed to \(n).")
    }

    // MARK: sign-in (no terminal: claude opens the browser and finishes on its own)

    func addAccount() async {
        do {
            let name = try await BatonCLI.run(["add", "--porcelain"]).trimmingCharacters(in: .whitespacesAndNewlines)
            startSignIn(name, isNew: true)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func signIn(_ account: Account) { startSignIn(account.name, isNew: false) }

    private func startSignIn(_ name: String, isNew: Bool) {
        guard signInProcess == nil else { return }
        signIn = SignIn(account: name, isNew: isNew)
        signInOutput = ""
        cancelled = false
        error = nil
        do {
            signInProcess = try BatonCLI.start(["login", name], onOutput: { [weak self] text in
                Task { @MainActor in self?.signInReceived(text) }
            }, onExit: { [weak self] status in
                Task { @MainActor in await self?.signInEnded(status) }
            })
        } catch {
            signIn = nil
            self.error = error.localizedDescription
        }
    }

    private func signInReceived(_ text: String) {
        signInOutput += text
    }

    private func signInEnded(_ status: Int32) async {
        signInProcess = nil
        guard let s = signIn else { return }
        if status == 0 {
            signIn = nil
            let line = signInOutput.split(separator: "\n").last(where: { $0.hasPrefix("Signed in") })
            message = line.map { String($0).replacingOccurrences(of: #"\x{1b}\[[0-9;]*m"#, with: "", options: .regularExpression) }
                ?? "Signed in."
        } else {
            if s.isNew { _ = try? await BatonCLI.run(["remove", s.account, "--yes"]) }
            if cancelled { signIn = nil } else { signIn?.failed = "Sign-in didn’t finish. Try again." }
        }
        await refresh()
    }

    func cancelSignIn() {
        cancelled = true
        if let p = signInProcess { p.terminate() } else { signIn = nil }
    }

    func dismissSignIn() { signIn = nil }

    /// Snapshot mode only: show the sign-in screen without starting one.
    func showSignInForSnapshot() { signIn = SignIn(account: "preview", isNew: true) }


    func sync() async {
        await perform(["sync"], done: "Shared folders and MCP servers are in sync.")
    }

    func remove(_ account: Account) async {
        await perform(["remove", account.name, "--yes"], done: "Removed \(account.displayName).")
    }

    func openSession(_ account: Account, resume: Bool = false, folder: URL? = nil) {
        openTerminal(["run", account.name] + (resume ? ["--resume"] : []), folder: folder)
    }

    func chooseFolderAndOpen(_ account: Account) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Session Here"
        panel.message = "Choose the project folder for a Claude session on \(account.displayName)."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            openSession(account, folder: url)
        }
    }

    func installCLI() async {
        guard let bundled = BatonCLI.bundledURL else { error = "This build has no bundled baton command."; return }
        do {
            try await runDirect(bundled, ["install"])
            message = "Installed. Open a new terminal, then run: baton help"
            objectWillChange.send()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = "Launch at login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - helpers

    private func perform(_ args: [String], done: String) async {
        do {
            try await BatonCLI.run(args)
            message = done
            error = nil
            refreshFailed = false
        } catch {
            self.error = error.localizedDescription
            refreshFailed = false
        }
        await refresh()
    }

    private func openTerminal(_ args: [String], folder: URL? = nil) {
        do { try TerminalLauncher.open(args, in: folder, terminal: terminal) } catch { self.error = error.localizedDescription }
    }

    private func runDirect(_ url: URL, _ args: [String]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = url
            p.arguments = args
            p.environment = BatonCLI.environment
            p.terminationHandler = { proc in
                proc.terminationStatus == 0 ? cont.resume() : cont.resume(throwing: BatonError.failed("baton install failed"))
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}
