import Darwin
import Foundation
import Security

public enum GeminiUnavailableReason: Equatable, Sendable {
    case cliMissing, cliUntrusted, cliVersion, cliUnavailable, signInRequired, quotaUnavailable

    var message: String {
        switch self {
        case .cliMissing: "Antigravity CLI not found"
        case .cliUntrusted: "Antigravity signature not trusted"
        case .cliVersion: "Requires Antigravity 1.5.22 or later"
        case .cliUnavailable: "Antigravity usage check failed"
        case .signInRequired: "Sign in to Antigravity"
        case .quotaUnavailable: "No Gemini quota reported"
        }
    }

    var recovery: String {
        switch self {
        case .cliMissing, .cliUntrusted, .cliVersion:
            "Install Google's Antigravity CLI (1.5.22 or later), then choose Refresh Now from the menu bar."
        case .signInRequired:
            "Sign in to Antigravity in your terminal, then choose Refresh Now from the menu bar."
        case .quotaUnavailable:
            "Antigravity must report a Gemini allowance for your signed-in Google account."
        case .cliUnavailable:
            "Check whether Antigravity can show usage in your terminal, then choose Refresh Now from the menu bar."
        }
    }
}

enum GeminiUsageError: Error, Equatable {
    case invalidResponse
    case noReading
}

enum GeminiUsageParser {
    static func parse(_ data: Data) throws -> ProviderUsage {
        let report = try JSONDecoder().decode(Report.self, from: data)
        guard report.status == "SUCCESS", report.command.name == "usage" else {
            throw GeminiUsageError.invalidResponse
        }
        let groups = report.command.data.groups
        guard let gemini = groups.first(where: { $0.name == "Gemini Models" }) else {
            throw GeminiUsageError.noReading
        }
        let fiveHour = gemini.reading(for: "5h")
        let weekly = gemini.reading(for: "weekly")
        guard fiveHour != nil || weekly != nil else {
            throw GeminiUsageError.noReading
        }
        let modelWindows = groups.filter {
            $0.name != gemini.name && $0.name.hasPrefix("Gemini ")
        }.compactMap { $0.reading(for: "weekly") }
        let unavailable = UsageWindow(percentRemaining: nil, resetsAt: nil)
        return ProviderUsage(
            fiveHour: fiveHour ?? unavailable,
            weekly: weekly ?? unavailable,
            geminiModelWeekly: modelWindows.count == 1 ? modelWindows.first : nil
        )
    }

    private struct Report: Decodable {
        let status: String
        let command: Command

        struct Command: Decodable {
            let name: String
            let data: Quotas
        }

        struct Quotas: Decodable {
            let groups: [Group]
        }
    }

    private struct Group: Decodable {
        let name: String
        let buckets: [Bucket]

        enum CodingKeys: String, CodingKey { case name, buckets }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            // Unrelated quota shapes must not break a valid Gemini reading.
            buckets = name.hasPrefix("Gemini ") ? try container.decode([Bucket].self, forKey: .buckets) : []
        }

        func reading(for window: String) -> UsageWindow? {
            let readings = buckets.filter { $0.window == window }.compactMap(\.reading)
            return readings.count == 1 ? readings.first : nil
        }
    }

    private struct Bucket: Decodable {
        let window: String?
        let remainingFraction: Double?
        let resetTime: String?
        let disabled: Bool?

        enum CodingKeys: String, CodingKey {
            case window, disabled
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }

        var reading: UsageWindow? {
            guard disabled != true, let remainingFraction, (0...1).contains(remainingFraction) else {
                return nil
            }
            let reset = resetTime.flatMap {
                (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0))
                    ?? (try? Date.ISO8601FormatStyle().parse($0))
            }
            return UsageWindow(percentRemaining: Int((remainingFraction * 100).rounded()), resetsAt: reset)
        }
    }
}

public struct GeminiUsageProvider: UsageProvider {
    static let backgroundInterval: TimeInterval = 5 * 60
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
        // Manual refresh bypasses the cadence, not the subprocess's no-UI policy.
        let worker = Task.detached { () -> ProviderState in
            do {
                let data = try GeminiCLI.read(home: home)
                let usage = try GeminiUsageParser.parse(data)
                return .fresh(usage, asOf: Date())
            } catch let failure as GeminiCLI.Failure {
                return .stale(last: previous, reason: .gemini(failure.reason))
            } catch GeminiUsageError.noReading {
                return .stale(last: previous, reason: .gemini(.quotaUnavailable))
            } catch is CancellationError {
                return .stale(last: previous, reason: .gemini(.cliUnavailable))
            } catch {
                return .stale(last: previous, reason: .parseFailure)
            }
        }
        let state = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        return ProviderFetchReport(state: state, chain: [.singlePath(.geminiAntigravity, state: state)])
    }
}

enum GeminiCLI {
    struct Failure: Error {
        let reason: GeminiUnavailableReason
    }

    static func read(home: URL, acceptsSignature: (URL) -> Bool = hasGoogleSignature) throws -> Data {
        let fm = FileManager.default
        let tool = home.appendingPathComponent(".local/bin/agy").resolvingSymlinksInPath()
        guard fm.isExecutableFile(atPath: tool.path) else {
            throw Failure(reason: .cliMissing)
        }
        guard acceptsSignature(tool) else {
            throw Failure(reason: .cliUntrusted)
        }
        try Task.checkCancellation()
        let folder = fm.temporaryDirectory.appendingPathComponent("AIUsageBar-agy-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let version = try command(.version, tool: tool, home: home, folder: folder)
        guard version.status == 0, supportsUsage(version.stdout) else {
            throw Failure(reason: .cliVersion)
        }
        guard try fm.contentsOfDirectory(atPath: folder.path).isEmpty else {
            throw Failure(reason: .cliUnavailable)
        }
        let result = try command(.usage, tool: tool, home: home, folder: folder)
        if isSignInError(result.stderr) || (result.status != 0 && isSignInError(result.stdout)) {
            throw Failure(reason: .signInRequired)
        }
        guard result.status == 0 else {
            throw Failure(reason: .cliUnavailable)
        }
        return result.stdout
    }

    private static func hasGoogleSignature(_ tool: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV""#
        return SecRequirementCreateWithString(rule as CFString, SecCSFlags(), &requirement) == errSecSuccess
            && SecStaticCodeCreateWithPath(tool as CFURL, SecCSFlags(), &code) == errSecSuccess
            && code.map { SecStaticCodeCheckValidity($0, SecCSFlags(), requirement) == errSecSuccess } == true
    }

    private static func supportsUsage(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        guard let match = text.firstMatch(of: /\b([0-9]+)\.([0-9]+)\.([0-9]+)\b/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else {
            return false
        }
        return (major, minor, patch) >= (1, 5, 22)
    }

    private static func isSignInError(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self).lowercased()
        return ["you are not logged into antigravity", "authentication required", "invalid_grant",
                "token has been expired or revoked"].contains { text.contains($0) }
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

    private static func command(_ command: Command, tool: URL, home: URL, folder: URL) throws -> (
        status: Int32, stdout: Data, stderr: Data
    ) {
        try Task.checkCancellation()
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        let readers = [stdout.fileHandleForReading, stderr.fileHandleForReading]
        defer { for reader in readers { try? reader.close() } }
        // agy can try Launch Services or /usr/bin/open rather than obey BROWSER.
        // If the sandbox cannot be installed, sandbox-exec fails before agy runs.
        let sandbox = """
            (version 1) (allow default)
            (deny process-fork)
            (deny process-exec (literal "/usr/bin/open"))
            (deny mach-lookup (global-name "com.apple.coreservices.launchservicesd"))
            """
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", sandbox, tool.path] + command.arguments
        process.environment = [
            "HOME": home.path, "PATH": "/usr/bin:/bin", "TERM": "dumb",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true", "BROWSER": "/usr/bin/false",
        ]
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw Failure(reason: .cliUnavailable)
        }
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        var descriptors = readers.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var streams = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 8192)
        let deadline = ContinuousClock.now + .seconds(12)
        while descriptors.contains(where: { $0.fd >= 0 }) || process.isRunning {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {
                throw Failure(reason: .cliUnavailable)
            }
            let events = descriptors.withUnsafeMutableBufferPointer {
                poll($0.baseAddress, nfds_t($0.count), 50)
            }
            if events < 0 {
                if errno == EINTR { continue }
                throw Failure(reason: .cliUnavailable)
            }
            for index in descriptors.indices where descriptors[index].revents != 0 {
                let size = buffer.withUnsafeMutableBytes {
                    Darwin.read(descriptors[index].fd, $0.baseAddress, $0.count)
                }
                if size == 0 {
                    descriptors[index].fd = -1
                } else if size > 0 {
                    guard streams[0].count + streams[1].count + size <= 1_048_576 else {
                        throw Failure(reason: .cliUnavailable)
                    }
                    streams[index].append(contentsOf: buffer.prefix(size))
                } else if errno != EINTR {
                    throw Failure(reason: .cliUnavailable)
                }
            }
        }
        return (process.terminationStatus, streams[0], streams[1])
    }
}
