import Foundation

/// One Claude Code account, as `baton list --json` reports it.
struct Account: Decodable, Identifiable, Equatable {
    let name: String
    let label: String?
    var active: Bool
    let email: String?
    let loggedIn: Bool?
    let plan: String?
    let org: String?
    let expiresAt: String?
    let daysLeft: Int?
    var usage: Usage?

    var id: String { name }
    var isMain: Bool { name == "main" }
    /// What people see and type. The folder id (`name`) can't change after sign-in.
    var displayName: String { label ?? name }
}

/// How much of an account's limits is used, as Claude Code last reported it in
/// one of that account's sessions. Present only when usage tracking is on.
struct Usage: Decodable, Equatable {
    struct Window: Decodable, Equatable {
        let pct: Int
        let resetsAt: Double?   // Unix seconds
    }
    let fiveHour: Window?
    let sevenDay: Window?
    let asOf: Double?           // Unix seconds

    /// The limit closest to full: what decides whether the account can keep working.
    var peak: Int { max(fiveHour?.pct ?? 0, sevenDay?.pct ?? 0) }
}

enum BatonError: LocalizedError {
    case cliMissing
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cliMissing: return "The baton command is missing from this app."
        case .failed(let msg): return msg
        }
    }
}

/// Holds one pipe's output. Written once on a reader thread, read after the DispatchGroup wait.
private final class DataBox: @unchecked Sendable {
    var data = Data()
}

/// Runs the `baton` command. All account logic lives there; the app is a front end.
enum BatonCLI {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static var installedURL: URL { home.appendingPathComponent(".baton/bin/baton") }
    static var bundledURL: URL? { Bundle.main.url(forResource: "baton", withExtension: nil, subdirectory: "bin") }

    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: installedURL.path) }

    /// The copy inside the app always matches the app; the one on the user's
    /// PATH can be older, so it is only the fallback.
    static var url: URL? {
        if let b = bundledURL, FileManager.default.isExecutableFile(atPath: b.path) { return b }
        if isInstalled { return installedURL }
        return nil
    }

    /// After an app update, bring the copy on the user's PATH up to the app's
    /// version. Never downgrades, and leaves a same-version copy alone.
    static func updateInstalledCopy() {
        guard isInstalled, let bundled = bundledURL,
              let mine = version(of: bundled), let theirs = version(of: installedURL),
              theirs.compare(mine, options: .numeric) == .orderedAscending else { return }
        for name in ["baton", "claude"] {
            let src = bundled.deletingLastPathComponent().appendingPathComponent(name)
            let dst = installedURL.deletingLastPathComponent().appendingPathComponent(name)
            guard let data = try? Data(contentsOf: src), (try? data.write(to: dst, options: .atomic)) != nil else { continue }
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
        }
    }

    private static func version(of url: URL) -> String? {
        let prefix = "BATON_VERSION=\""
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) else { return nil }
        return String(line.dropFirst(prefix.count).dropLast())
    }

    /// GUI apps start with a bare PATH; add where Claude Code usually lives.
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        env.removeValue(forKey: "BATON_ACCOUNT")
        let extra = ["\(home.path)/.local/bin", "\(home.path)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                     "\(home.path)/.npm-global/bin", "\(home.path)/.volta/bin", "\(home.path)/.bun/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        return env
    }

    @discardableResult
    static func run(_ args: [String]) async throws -> String {
        guard let url else { throw BatonError.cliMissing }
        return try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = url
            p.arguments = args
            p.environment = environment
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            // Drain both pipes while the process runs; a full pipe would block it forever.
            let group = DispatchGroup()
            let outBox = DataBox(), errBox = DataBox()
            for (pipe, box) in [(out, outBox), (err, errBox)] {
                group.enter()
                DispatchQueue.global().async { box.data = pipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            }
            p.terminationHandler = { proc in
                group.wait() // the group orders the writes above before these reads
                let o = String(decoding: outBox.data, as: UTF8.self)
                let e = String(decoding: errBox.data, as: UTF8.self)
                if proc.terminationStatus == 0 {
                    cont.resume(returning: o)
                } else {
                    let msg = e.replacingOccurrences(of: "baton: ", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    cont.resume(throwing: BatonError.failed(msg.isEmpty ? "baton \(args.joined(separator: " ")) failed" : msg))
                }
            }
            do {
                try p.run()
            } catch {
                // Close our write ends so the reader threads see EOF and finish.
                try? out.fileHandleForWriting.close()
                try? err.fileHandleForWriting.close()
                cont.resume(throwing: error)
            }
        }
    }

    /// Starts a long-running baton command (sign-in). Output arrives line by line;
    /// `onExit` gets the exit status. Terminate the returned process to cancel.
    static func start(_ args: [String], onOutput: @escaping @Sendable (String) -> Void,
                      onExit: @escaping @Sendable (Int32) -> Void) throws -> Process {
        guard let url else { throw BatonError.cliMissing }
        let p = Process()
        p.executableURL = url
        p.arguments = args
        p.environment = environment
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            onOutput(String(decoding: d, as: UTF8.self))
        }
        p.terminationHandler = { proc in onExit(proc.terminationStatus) }
        do { try p.run() } catch {
            try? pipe.fileHandleForWriting.close()
            throw error
        }
        return p
    }

    static func list() async throws -> [Account] {
        let out = try await run(["list", "--json"])
        return try JSONDecoder().decode([Account].self, from: Data(out.utf8))
    }
}
