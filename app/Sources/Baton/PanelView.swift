import SwiftUI

// Layout follows macOS's own menu bar panels (Wi-Fi, Control Center):
// neutral surfaces, one accent, compact rows, colour only when it means something.

private enum Metrics {
    static let width: CGFloat = 320
    static let inset: CGFloat = 12
    static let rowRadius: CGFloat = 7
}

struct PanelView: View {
    @EnvironmentObject var store: AccountStore
    @State private var showSettings = false

    private var others: [Account] { store.visibleAccounts.filter { !$0.active && $0.loggedIn != false } }
    private var signedOut: [Account] { store.visibleAccounts.filter { !$0.active && $0.loggedIn == false } }

    var body: some View {
        VStack(spacing: 0) {
            if showSettings {
                SettingsView(close: { showSettings = false })
            } else if let s = store.signIn {
                SignInView(signIn: s)
            } else {
                ActiveCard()
                Separator()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !others.isEmpty {
                            SectionLabel("Switch to")
                            ForEach(others) { AccountRow(account: $0) }
                        }
                        if !signedOut.isEmpty {
                            SectionLabel("Signed out")
                            ForEach(signedOut) { AccountRow(account: $0) }
                        }
                        if store.accounts.isEmpty && store.isLoading {
                            HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }.padding(20)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
                if let notice = notice { notice }
                Separator()
                footer
            }
        }
        .frame(width: Metrics.width)
        .task { await store.refresh() }
        .animation(.easeOut(duration: 0.15), value: store.signIn)
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 2) {
            Button { Task { await store.addAccount() } } label: {
                Label("Add Account", systemImage: "plus")
            }
            .buttonStyle(QuietButtonStyle())
            Spacer()
            ToolbarIcon("arrow.clockwise", help: "Check logins again", busy: store.isLoading) { Task { await store.refresh() } }
            ToolbarIcon("arrow.triangle.2.circlepath", help: "Sync shared folders and MCP servers") { Task { await store.sync() } }
            ToolbarIcon("gearshape", help: "Settings") { showSettings = true }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var notice: Notice? {
        if let e = store.error { return Notice(text: e, isError: true) { store.error = nil } }
        if let m = store.message { return Notice(text: m, isError: false) { store.message = nil } }
        return nil
    }
}

// MARK: - Active account

struct ActiveCard: View {
    @EnvironmentObject var store: AccountStore

    var body: some View {
        let a = store.active
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Avatar(account: a, size: 34, highlighted: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a?.displayName ?? "No account").font(.system(size: 13, weight: .semibold))
                    Text(a?.email ?? "—").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if let a { StatusText(account: a) }
            }
            if let u = a?.usage, a?.loggedIn != false { UsageBars(usage: u) }
            if let a, a.loggedIn == false {
                // Signed out: the one useful thing here is signing back in.
                Button { store.signIn(a) } label: {
                    Label("Sign In", systemImage: "person.crop.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
        }
        .padding(Metrics.inset)
        .contentShape(Rectangle())
        // Sessions start from the terminal; these stay one right-click away.
        .contextMenu {
            if let a {
                if a.loggedIn != false {
                    Button("New Session") { store.openSession(a) }
                    Button("Resume a Session…") { store.openSession(a, resume: true) }
                    Button("New Session in Folder…") { store.chooseFolderAndOpen(a) }
                    Divider()
                }
                Button(a.loggedIn == false ? "Sign In…" : "Sign In Again") { store.signIn(a) }
            }
        }
    }
}

// MARK: - Rows

struct AccountRow: View {
    @EnvironmentObject var store: AccountStore
    let account: Account
    @State private var hover = false
    @State private var mode: Mode = .normal
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    enum Mode { case normal, confirmRemove, rename }

    private var signedOut: Bool { account.loggedIn == false }

    var body: some View {
        Group {
            switch mode {
            case .normal: normalRow
            case .confirmRemove: confirmRow
            case .rename: renameRow
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: Metrics.rowRadius).fill(background))
        .animation(.easeOut(duration: 0.12), value: mode)
    }

    private var background: Color {
        switch mode {
        case .confirmRemove: return Color.red.opacity(0.10)
        case .rename: return Color.primary.opacity(0.05)
        case .normal: return Color.primary.opacity(hover ? 0.07 : 0)
        }
    }

    private var normalRow: some View {
        HStack(spacing: 9) {
            Avatar(account: account, size: 26, highlighted: false)
                .opacity(signedOut ? 0.55 : 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(account.displayName).font(.system(size: 13))
                    .foregroundStyle(signedOut ? .secondary : .primary)
                    .lineLimit(1)
                if let email = account.email, email != account.displayName {
                    Text(email).font(.system(size: 11)).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 6)
            trailing
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            if signedOut { store.signIn(account) } else { Task { await store.use(account) } }
        }
        .contextMenu { menu }
        .help(signedOut ? "Sign in to \(account.displayName)" : "Switch to \(account.displayName)")
    }

    private var confirmRow: some View {
        HStack(spacing: 6) {
            Text("Remove \(account.displayName)?").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            Spacer(minLength: 4)
            Button("Cancel") { mode = .normal }.buttonStyle(QuietButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Remove") { mode = .normal; Task { await store.remove(account) } }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.small)
        }
        .help("Signs it out and moves its folder to the Trash. Your sessions are kept.")
    }

    private var renameRow: some View {
        HStack(spacing: 6) {
            TextField("Name", text: $draft)
                .textFieldStyle(.plain).font(.system(size: 13))
                .focused($fieldFocused)
                .onSubmit(commitRename)
                .onExitCommand { mode = .normal }
            Button("Cancel") { mode = .normal }.buttonStyle(QuietButtonStyle())
            Button("Save", action: commitRename).buttonStyle(.borderedProminent).controlSize(.small)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { draft = account.displayName; fieldFocused = true }
    }

    private func commitRename() {
        let d = draft
        mode = .normal
        Task { await store.rename(account, to: d) }
    }

    @ViewBuilder private var trailing: some View {
        if hover {
            HStack(spacing: 0) {
                if !signedOut {
                    ToolbarIcon("terminal", help: "New session on \(account.displayName)") { store.openSession(account) }
                }
                Menu { menu } label: { Image(systemName: "ellipsis").font(.system(size: 12)).foregroundStyle(.secondary) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .frame(width: 24)
            }
        } else if signedOut {
            Text("Sign In").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.accentColor)
        } else {
            HStack(spacing: 8) {
                if let u = account.usage, let w = u.fiveHour ?? u.sevenDay {
                    Text("\(u.fiveHour != nil ? "5h" : "7d") \(w.pct)%")
                        .font(.system(size: 11, weight: w.pct >= 80 ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(w.pct >= 80 ? AnyShapeStyle(usageColor(w.pct)) : AnyShapeStyle(.tertiary))
                        .help(u.summary)
                }
                StatusText(account: account)
            }
        }
    }

    @ViewBuilder private var menu: some View {
        if signedOut {
            Button("Sign In…") { store.signIn(account) }
        } else {
            Button("Switch to \(account.displayName)") { Task { await store.use(account) } }
            Button("New Session") { store.openSession(account) }
            Button("Resume a Session…") { store.openSession(account, resume: true) }
            Button("New Session in Folder…") { store.chooseFolderAndOpen(account) }
            Divider()
            Button("Sign In Again") { store.signIn(account) }
        }
        Button("Rename…") { mode = .rename }
        Divider()
        if account.isMain {
            Button("Hide") { store.hide(account) }
            Text("Can’t be removed: it holds every account’s shared history")
        } else {
            Button("Hide") { store.hide(account) }
            Button("Remove…", role: .destructive) { mode = .confirmRemove }
        }
    }
}

// MARK: - Sign-in

struct SignInView: View {
    @EnvironmentObject var store: AccountStore
    let signIn: SignIn

    var body: some View {
        VStack(spacing: 14) {
            if let failed = signIn.failed {
                Image(systemName: "exclamationmark.circle").font(.system(size: 28, weight: .light)).foregroundStyle(.orange)
                VStack(spacing: 4) {
                    Text("Couldn’t sign in").font(.system(size: 14, weight: .semibold))
                    Text(failed).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HStack {
                    Button("Close") { store.dismissSignIn() }.buttonStyle(QuietButtonStyle())
                    if signIn.isNew {
                        Button("Try Again") { store.dismissSignIn(); Task { await store.addAccount() } }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
            } else {
                ProgressView().controlSize(.regular)
                VStack(spacing: 4) {
                    Text("Continue in your browser").font(.system(size: 14, weight: .semibold))
                    Text("Sign in to Claude in the browser window that just opened. Baton picks it up automatically.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                Button("Cancel") { store.cancelSignIn() }.buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 28)
        .frame(maxWidth: .infinity)
    }
}

/// Quiet by default; only a login about to expire earns colour.
struct StatusText: View {
    @EnvironmentObject var store: AccountStore
    let account: Account
    var body: some View {
        if account.loggedIn == nil {
            // Unknown: still checking, or the check failed (no claude, or it timed out).
            if store.isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "questionmark.circle").font(.system(size: 12)).foregroundStyle(.tertiary)
                    .help("Couldn’t check this login")
            }
        } else if account.loggedIn == false {
            Text("Signed out").font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
        } else if let d = account.daysLeft {
            Text(d < 0 ? "Expired" : d == 0 ? "Expires today" : "\(d)d")
                .font(.system(size: 11, weight: d <= 3 ? .medium : .regular).monospacedDigit())
                .foregroundStyle(d <= 3 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary))
                .help(d < 0 ? "Login expired" : "Login expires in \(d) day\(d == 1 ? "" : "s")")
        }
    }
}

// MARK: - Usage

/// Neutral until it matters: orange when a limit is close, red when it is hit.
func usageColor(_ pct: Int) -> Color { pct >= 100 ? .red : pct >= 80 ? .orange : .accentColor }

extension Usage {
    static func resetText(_ w: Window, weekly: Bool) -> String? {
        guard let r = w.resetsAt else { return nil }
        let d = Date(timeIntervalSince1970: r)
        return weekly ? d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) : d.formatted(date: .omitted, time: .shortened)
    }

    var asOfText: String? {
        guard let asOf else { return nil }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return "Last seen \(f.localizedString(for: Date(timeIntervalSince1970: asOf), relativeTo: Date()))"
    }

    /// One line per window, for tooltips.
    var summary: String {
        var lines: [String] = []
        if let w = fiveHour { lines.append("5-hour limit: \(w.pct)% used" + (Usage.resetText(w, weekly: false).map { ", resets \($0)" } ?? "")) }
        if let w = sevenDay { lines.append("Weekly limit: \(w.pct)% used" + (Usage.resetText(w, weekly: true).map { ", resets \($0)" } ?? "")) }
        if let t = asOfText { lines.append(t) }
        return lines.joined(separator: "\n")
    }
}

/// Two small tiles side by side, like Control Center: the number first, the bar
/// as a quiet echo of it, and when the limit comes back.
struct UsageBars: View {
    let usage: Usage

    var body: some View {
        HStack(spacing: 6) {
            if let w = usage.fiveHour { tile("5-hour limit", w, weekly: false) }
            if let w = usage.sevenDay { tile("Weekly limit", w, weekly: true) }
        }
        .help(usage.summary)
    }

    private func tile(_ title: String, _ w: Usage.Window, weekly: Bool) -> some View {
        let hot = w.pct >= 80
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10.5)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(w.pct)%").font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(hot ? AnyShapeStyle(usageColor(w.pct)) : AnyShapeStyle(.primary))
                Spacer(minLength: 0)
                Text(resets(w, weekly: weekly)).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule().fill(hot ? usageColor(w.pct) : Color.primary.opacity(0.45))
                        .frame(width: max(w.pct > 0 ? 3 : 0, geo.size.width * CGFloat(min(w.pct, 100)) / 100))
                }
            }
            .frame(height: 3)
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metrics.rowRadius).fill(Color.primary.opacity(0.06)))
    }

    /// Short enough for half the panel; the tooltip has the full time.
    private func resets(_ w: Usage.Window, weekly: Bool) -> String {
        guard let r = w.resetsAt else { return "" }
        let d = Date(timeIntervalSince1970: r)
        return "resets " + (weekly ? d.formatted(.dateTime.weekday(.abbreviated)) : d.formatted(date: .omitted, time: .shortened))
    }
}

// MARK: - Pieces

struct Avatar: View {
    let account: Account?
    let size: CGFloat
    let highlighted: Bool

    var body: some View {
        let source = (account?.isMain == true && account?.label == nil ? account?.email : account?.displayName) ?? "?"
        Text(String(source.prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .medium, design: .rounded))
            .foregroundStyle(highlighted ? Color.white : Color.secondary)
            .frame(width: size, height: size)
            .background(Circle().fill(highlighted ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.primary.opacity(0.09))))
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 3)
    }
}

struct Separator: View {
    var body: some View { Divider().padding(.horizontal, Metrics.inset) }
}

struct ToolbarIcon: View {
    let symbol: String
    let help: String
    var busy = false
    let action: () -> Void
    @State private var hover = false

    init(_ symbol: String, help: String, busy: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol; self.help = help; self.busy = busy; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if busy { ProgressView().controlSize(.mini) } else { Image(systemName: symbol) }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 24)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(hover ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .disabled(busy)
    }
}

struct QuietButtonStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(configuration.isPressed ? 0.12 : (hover ? 0.07 : 0))))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
    }
}

struct Notice: View {
    let text: String
    let isError: Bool
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.green)
            Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, Metrics.inset).padding(.vertical, 8)
        .task { if !isError { try? await Task.sleep(nanoseconds: 6_000_000_000); dismiss() } }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var store: AccountStore
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: close) { Label("Back", systemImage: "chevron.left") }
                    .buttonStyle(QuietButtonStyle())
                Spacer()
                Text("Settings").font(.system(size: 13, weight: .semibold))
                Spacer()
                Color.clear.frame(width: 60, height: 1)
            }
            .padding(.horizontal, 6).padding(.vertical, 8)
            Separator()
            VStack(spacing: 0) {
                SettingRow("Open sessions in") {
                    Picker("", selection: $store.terminalID) {
                        ForEach(TerminalApp.installed.isEmpty ? [TerminalApp.terminal] : TerminalApp.installed) {
                            Text($0.name).tag($0.rawValue)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingRow("Launch at login") {
                    Toggle("", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                SettingRow("Show usage", detail: "Shows how much of each account’s limits is used, as of its last session. Adds Baton to Claude Code’s status line; yours keeps working.") {
                    Toggle("", isOn: Binding(get: { store.usageTracking }, set: { on in Task { await store.setUsageTracking(on) } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                if !store.hiddenAccounts.isEmpty {
                    SettingRow("Hidden accounts", detail: store.hiddenAccounts.map(\.displayName).joined(separator: ", ")) {
                        Button("Show All") { store.hiddenAccounts.forEach(store.unhide) }.controlSize(.small)
                    }
                }
                SettingRow("Command line tool", detail: "Adds baton, and a claude that uses the active account, to your PATH.") {
                    if BatonCLI.isInstalled {
                        Text("Installed").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        Button("Install") { Task { await store.installCLI() } }.controlSize(.small)
                    }
                }
            }
            .padding(.vertical, 4)
            Separator()
            Text("Sessions, settings, skills and plugins are shared by every account. Only sign-ins are separate, kept in your Mac’s keychain. Nothing leaves this Mac.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Metrics.inset)
            Separator()
            HStack {
                Text("Baton \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Button("Quit Baton") { NSApp.terminate(nil) }.buttonStyle(QuietButtonStyle())
                    .keyboardShortcut("q")
            }
            .padding(.horizontal, Metrics.inset).padding(.vertical, 6)
        }
    }
}

struct SettingRow<Content: View>: View {
    let title: String
    let detail: String?
    let content: Content

    init(_ title: String, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.detail = detail; self.content = content()
    }

    var body: some View {
        HStack(alignment: detail == nil ? .center : .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            content
        }
        .padding(.horizontal, Metrics.inset).padding(.vertical, 7)
    }
}
