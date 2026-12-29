import Darwin
import Foundation
import Security

public enum CursorUnavailableReason: Error, Equatable, Sendable {
    case cliMissing, cliUntrusted, cliVersion, signInRequired, teamManaged, usageUnavailable, checkFailed

    var message: String {
        switch self {
        case .cliMissing: "Grok Build not installed"
        case .cliUntrusted: "Grok Build signature not trusted"
        case .cliVersion: "Requires Grok Build 2.0.31 or later"
        case .signInRequired: "Sign in to Grok Build"
        case .teamManaged: "Usage is managed by your team"
        case .usageUnavailable: "No Cursor usage reported"
        case .checkFailed: "Cursor usage check failed"
        }
    }

    var recovery: String {
        switch self {
        case .cliMissing, .cliUntrusted, .cliVersion:
            "Install the official Grok Build CLI (2.0.31 or later), then choose Refresh Now."
        case .signInRequired:
            "Sign in to Grok Build in your terminal, then choose Refresh Now."
        case .teamManaged:
            "Check usage with your team or open the usage dashboard."
        case .usageUnavailable:
            "Grok Build must report a plan allowance. Check your usage dashboard."
        case .checkFailed:
            "Check whether Grok Build can show your usage, then choose Refresh Now."
        }
    }
}

enum CursorCLIUsageParser {
    static func parse(_ data: Data) throws -> ProviderUsage {
        let report = try JSONDecoder().decode(Report.self, from: data)
        switch report.status {
        case "managedByTeam", "selfMetered": throw CursorUnavailableReason.teamManaged
        case "apiKey", "modelEndpoint", "noBillingData": throw CursorUnavailableReason.usageUnavailable
        case "ok": break
        default: throw CursorUnavailableReason.checkFailed
        }
        guard let period = report.period, period == "weekly" || period == "monthly",
              let used = report.usedPercent, (0...100).contains(used) else {
            throw CursorUnavailableReason.usageUnavailable
        }
        let reset = report.resetsAt.flatMap {
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0))
                ?? (try? Date.ISO8601FormatStyle().parse($0))
        }
        let quota = UsageWindow(percentRemaining: percentRemaining(fromUsedPercentage: used), resetsAt: reset)
        let unavailable = UsageWindow(percentRemaining: nil, resetsAt: nil)
        return ProviderUsage(fiveHour: unavailable, weekly: period == "weekly" ? quota : unavailable,
                             monthly: period == "monthly" ? quota : nil)
    }

    private struct Report: Decodable {
        let status: String
        let period: String?
        let usedPercent: Double?
        let resetsAt: String?
    }
}

public struct CursorCLIUsageProvider: UsageProvider {
    static let backgroundInterval: TimeInterval = 300
    private let home: URL

    public init() {
        self.init(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    init(home: URL) {
        self.home = home
    }

    public func fetch(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderState {
        await fetchReport(previous: previous, mode: mode).state
    }

    public func fetchReport(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderFetchReport {
        // Manual refresh bypasses only the cadence, never the no-browser policy.
        let worker = Task.detached { () -> ProviderState in
            do {
                let usage = try CursorCLIUsageParser.parse(CursorCLI.read(home: home))
                return .fresh(usage, asOf: Date())
            } catch let reason as CursorUnavailableReason {
                return .stale(last: previous, reason: .cursorCLI(reason))
            } catch {
                return .stale(last: previous, reason: .cursorCLI(.checkFailed))
            }
        }
        let state = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        return ProviderFetchReport(state: state, chain: [.singlePath(.cursorGrokBuild, state: state)])
    }
}

enum CursorCLI {
    static func read(home: URL, timeout: Duration = .seconds(20),
                     acceptsSignature: (URL) -> Bool = hasXAISignature) throws -> Data {
        let fm = FileManager.default
        let tool = home.appendingPathComponent(".local/bin/grok").resolvingSymlinksInPath()
        guard fm.isExecutableFile(atPath: tool.path) else { throw CursorUnavailableReason.cliMissing }
        let deadline = ContinuousClock.now + timeout
        try Task.checkCancellation()
        var budget = 1_048_576
        let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("AIUsageBar-grok-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        func run(_ command: Command) throws -> (status: Int32, stdout: Data, stderr: Data) {
            guard acceptsSignature(tool) else { throw CursorUnavailableReason.cliUntrusted }
            return try execute(command, tool: tool, home: home, folder: folder, deadline: deadline, budget: &budget)
        }

        let version = try run(.version)
        guard version.status == 0 else { throw CursorUnavailableReason.checkFailed }
        guard supportsUsage(version.stdout) else { throw CursorUnavailableReason.cliVersion }
        guard try fm.contentsOfDirectory(atPath: folder.path).isEmpty else { throw CursorUnavailableReason.checkFailed }
        let usage = try run(.usage)
        guard usage.status == 0 else {
            let error = String(decoding: usage.stderr, as: UTF8.self)
            if error.contains("Not signed in") { throw CursorUnavailableReason.signInRequired }
            throw CursorUnavailableReason.checkFailed
        }
        return usage.stdout
    }

    private static func hasXAISignature(_ tool: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "5Y6N3AJ54S""#
        return SecRequirementCreateWithString(rule as CFString, SecCSFlags(), &requirement) == errSecSuccess
            && SecStaticCodeCreateWithPath(tool as CFURL, SecCSFlags(), &code) == errSecSuccess
            && code.map { SecStaticCodeCheckValidity($0, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement)
                == errSecSuccess } == true
    }

    private static func supportsUsage(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = text.firstMatch(of: /^grok ([0-9]+)\.([0-9]+)\.([0-9]+)(?:\s|$)/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else { return false }
        return (major, minor, patch) >= (2, 0, 31)
    }

    private enum Command {
        case version, usage

        var arguments: [String] {
            switch self {
            case .version: ["--version"]
            case .usage: ["usage", "--json"]
            }
        }
    }

    // The signed-in CLI starts its own service and helpers. Restrict browser opening,
    // not forking; a private process group lets us stop helpers that keep a pipe open.
    private static let browserPolicy = """
        (version 1) (allow default)
        (deny process-exec (literal "/usr/bin/open"))
        (deny mach-lookup (global-name "com.apple.coreservices.launchservicesd"))
        (deny appleevent-send)
        """

    private static func execute(_ command: Command, tool: URL, home: URL, folder: URL,
                                deadline: ContinuousClock.Instant, budget: inout Int) throws -> (
        status: Int32, stdout: Data, stderr: Data
    ) {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw CursorUnavailableReason.checkFailed }
        let stdout = Pipe()
        let stderr = Pipe()
        let pipes = [stdout, stderr]
        defer {
            for pipe in pipes {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        if #available(macOS 26, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, folder.path))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, folder.path))
        }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&actions, stdout.fileHandleForWriting.fileDescriptor, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, stderr.fileHandleForWriting.fileDescriptor, STDERR_FILENO))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)))
        let launcher = "/usr/bin/sandbox-exec"
        let argv = [launcher, "-p", browserPolicy, tool.path] + command.arguments
        let env = ["HOME=\(home.path)", "USER=\(NSUserName())", "LOGNAME=\(NSUserName())", "TMPDIR=\(folder.path)",
                   "PATH=/usr/bin:/bin", "TERM=dumb", "GROK_DISABLE_AUTOUPDATER=1", "BROWSER=/usr/bin/false"]
        var pid: pid_t = 0
        try withCStringArray(argv) { argv in
            try withCStringArray(env) { env in
                try check(posix_spawn(&pid, launcher, &actions, &attributes, argv, env))
            }
        }
        defer {
            // Keep the leader unreaped until cleanup so its process-group ID cannot be reused.
            kill(-pid, SIGKILL)
            while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
        }
        for pipe in pipes { try pipe.fileHandleForWriting.close() }
        var descriptors = pipes.map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var streams = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            try Task.checkCancellation()
            let timeLeft = ContinuousClock.now.duration(to: deadline)
            guard timeLeft > .zero else { throw CursorUnavailableReason.checkFailed }
            if descriptors.allSatisfy({ $0.fd < 0 }) {
                var info = siginfo_t()
                if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 {
                    if info.si_pid != 0 {
                        let status = info.si_code == CLD_EXITED ? info.si_status : -1
                        return (status, streams[0], streams[1])
                    }
                } else if errno != EINTR {
                    throw CursorUnavailableReason.checkFailed
                }
            }
            let wait = min(50, timeLeft.components.seconds * 1000 + timeLeft.components.attoseconds / 1_000_000_000_000_000)
            let ready = descriptors.withUnsafeMutableBufferPointer {
                poll($0.baseAddress, nfds_t($0.count), Int32(wait))
            }
            if ready < 0 {
                if errno == EINTR { continue }
                throw CursorUnavailableReason.checkFailed
            }
            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = buffer.withUnsafeMutableBytes {
                    Darwin.read(descriptors[index].fd, $0.baseAddress, $0.count)
                }
                if count == 0 {
                    descriptors[index].fd = -1
                } else if count > 0 {
                    guard count <= budget else { throw CursorUnavailableReason.checkFailed }
                    budget -= count
                    streams[index].append(contentsOf: buffer.prefix(count))
                } else if errno != EINTR {
                    throw CursorUnavailableReason.checkFailed
                }
            }
        }
    }

    private static func check(_ result: Int32) throws {
        if result != 0 { throw CursorUnavailableReason.checkFailed }
    }

    private static func withCStringArray<T>(_ strings: [String],
        _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) throws -> T
    ) throws -> T {
        var pointers = strings.map { strdup($0) }
        defer { for pointer in pointers { free(pointer) } }
        guard pointers.allSatisfy({ $0 != nil }) else { throw CursorUnavailableReason.checkFailed }
        pointers.append(nil)
        return try pointers.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { throw CursorUnavailableReason.checkFailed }
            return try body(base)
        }
    }
}
