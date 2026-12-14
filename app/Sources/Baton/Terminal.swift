import AppKit

/// Terminals Baton can open a Claude session in.
enum TerminalApp: String, CaseIterable, Identifiable {
    case terminal = "com.apple.Terminal"
    case iterm = "com.googlecode.iterm2"
    case ghostty = "com.mitchellh.ghostty"
    case warp = "dev.warp.Warp-Stable"

    var id: String { rawValue }
    var name: String {
        switch self {
        case .terminal: return "Terminal"
        case .iterm: return "iTerm"
        case .ghostty: return "Ghostty"
        case .warp: return "Warp"
        }
    }
    var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue) }
    var isInstalled: Bool { appURL != nil }

    static var installed: [TerminalApp] { allCases.filter(\.isInstalled) }
}

enum TerminalLauncher {
    /// Opens `baton <args>` in the chosen terminal, in `folder` (home if nil).
    /// Uses a .command file, which terminals open without any extra permission.
    static func open(_ args: [String], in folder: URL? = nil, terminal: TerminalApp) throws {
        guard let cli = BatonCLI.url else { throw BatonError.cliMissing }
        let dir = folder ?? BatonCLI.home
        let script = """
        #!/bin/zsh -l
        unset CLAUDE_CONFIG_DIR BATON_ACCOUNT
        cd \(quote(dir.path)) || exit 1
        clear
        exec \(([cli.path] + args).map(quote).joined(separator: " "))

        """
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("baton-\(UUID().uuidString).command")
        try script.write(to: tmp, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmp.path)

        let target = terminal.appURL ?? TerminalApp.terminal.appURL
        guard let target else { throw BatonError.failed("No terminal app found.") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([tmp], withApplicationAt: target, configuration: config) { _, error in
            if let error { NSLog("Baton: could not open terminal: \(error)") }
        }
        // A cold-starting terminal can take a while to read it; then don't leave scripts behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { try? FileManager.default.removeItem(at: tmp) }
    }

    /// Single-quote for zsh.
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
