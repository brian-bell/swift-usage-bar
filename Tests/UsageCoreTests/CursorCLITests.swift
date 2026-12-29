import Foundation
import Testing
@testable import UsageCore

@Suite("Cursor CLI usage")
struct CursorCLITests {
    @Test(arguments: ["weekly", "monthly"])
    func mapsThePlanWindowWithoutSpend(period: String) throws {
        let data = try editedReport { $0["period"] = period }
        let usage = try CursorCLIUsageParser.parse(data)
        let expected = UsageWindow(percentRemaining: 57, resetsAt: Date(timeIntervalSince1970: 1_780_876_800))
        #expect(usage.weekly == (period == "weekly" ? expected : .init(percentRemaining: nil, resetsAt: nil)))
        #expect(usage.monthly == (period == "monthly" ? expected : nil))
        #expect(usage.credits == nil)
    }

    @Test(arguments: ["managedByTeam", "selfMetered", "apiKey", "modelEndpoint", "noBillingData", "unexpected"])
    func namesDocumentedNonReadingStatuses(status: String) throws {
        let data = try JSONEncoder().encode(["status": status])
        let expected: CursorUnavailableReason = switch status {
        case "managedByTeam", "selfMetered": .teamManaged
        case "unexpected": .checkFailed
        default: .usageUnavailable
        }
        #expect(throws: expected) { try CursorCLIUsageParser.parse(data) }
    }

    @Test(arguments: ["usedPercent", "period"])
    func missingQuotaDoesNotInventAReading(key: String) throws {
        let report = try editedReport { $0[key] = NSNull() }
        #expect(throws: CursorUnavailableReason.usageUnavailable) { try CursorCLIUsageParser.parse(report) }
    }

    @Test(arguments: [0, 100, -1, 101])
    func onlyValidPercentagesMayReachTheDisplay(used: Int) throws {
        let report = try editedReport { $0["usedPercent"] = used }
        if (0...100).contains(used) {
            #expect(try CursorCLIUsageParser.parse(report).weekly.percentRemaining == 100 - used)
        } else {
            #expect(throws: CursorUnavailableReason.usageUnavailable) { try CursorCLIUsageParser.parse(report) }
        }
    }

    @Test func missingResetDoesNotInventATime() throws {
        let report = try editedReport { $0["resetsAt"] = NSNull() }
        #expect(try CursorCLIUsageParser.parse(report).weekly.resetsAt == nil)
    }

    @Test func runsOnlyTheVersionAndUsageCommandsInAPrivateNoninteractiveContext() throws {
        let fixture = try cursorFixtureData("cursor-grok-usage.json")
        try withTool("""
            [ "$GROK_DISABLE_AUTOUPDATER" = 1 ] && [ "$BROWSER" = /usr/bin/false ] || exit 10
            [ . -ef "$TMPDIR" ] && [ "$(/usr/bin/stat -f %Lp .)" = 700 ] || exit 11
            [ -z "$(/bin/ls -A)" ] || exit 12
            if read -r value; then exit 13; fi
            /usr/bin/open -a 'No such application' 2>/dev/null
            [ "$?" = 126 ] || exit 14
            case "$#:$*" in
              '1:--version') printf '%s\\n' 'grok 2.0.31 (6601fc1d2a9d, public 1.0.122) [unified]' ;;
              '2:usage --json') /bin/cat <<'QUOTA'
            \(String(decoding: fixture, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            QUOTA
              ;;
              *) exit 15 ;;
            esac
            """) { home in
            let result = try CursorCLI.read(home: home, acceptsSignature: { _ in true })
            #expect(result == fixture)
        }
    }

    @Test func missingAndUntrustedToolsKeepThePreviousReading() async throws {
        let previous = try CursorCLIUsageParser.parse(cursorFixtureData("cursor-grok-usage.json"))
        let directory = try makeScratchHome()
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = CursorCLIUsageProvider(home: directory)
        let missing = await provider.fetch(previous: previous, mode: .background)
        #expect(missing == .stale(last: previous, reason: .cursorCLI(.cliMissing)))
        try installTool("exit 9", home: directory)
        let rejected = await provider.fetch(previous: previous, mode: .interactive)
        #expect(rejected == .stale(last: previous, reason: .cursorCLI(.cliUntrusted)))
    }

    @Test func anOldToolNeverReachesUsage() throws {
        try withTool("""
            if [ "$1" != --version ]; then touch "$HOME/used"; exit 12; fi
            echo 'grok 2.0.30 (older build, public 1.0.122) [unified]'
            """) { home in
            #expect(throws: CursorUnavailableReason.cliVersion) {
                try CursorCLI.read(home: home, acceptsSignature: { _ in true })
            }
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("used").path))
        }
    }

    @Test func recognizesTheObservedSignedOutExitWithoutOpeningSignIn() throws {
        try withTool("""
            if [ "$1" = --version ]; then echo 'grok 2.0.31'; exit 0; fi
            echo 'Error: Not signed in. To authenticate without a browser, run:' >&2
            echo '  grok login --device-code' >&2
            exit 1
            """) { home in
            #expect(throws: CursorUnavailableReason.signInRequired) {
                try CursorCLI.read(home: home, acceptsSignature: { _ in true })
            }
        }
    }

    @Test func boundsCombinedOutput() throws {
        try withTool("""
            if [ "$1" = --version ]; then echo 'grok 2.0.31'; exit 0; fi
            /usr/bin/head -c 600000 /dev/zero
            /usr/bin/head -c 600000 /dev/zero >&2
            """) { home in
            #expect(throws: CursorUnavailableReason.checkFailed) {
                try CursorCLI.read(home: home, acceptsSignature: { _ in true })
            }
        }
    }

    @Test func aHelperHoldingTheOutputPipeCannotDelayTheDeadline() throws {
        try withTool("""
            if [ "$1" = --version ]; then echo 'grok 2.0.31'; exit 0; fi
            /bin/sleep 3 &
            """) { home in
            #expect(throws: CursorUnavailableReason.checkFailed) {
                try CursorCLI.read(home: home, timeout: .seconds(1), acceptsSignature: { _ in true })
            }
        }
    }

    @Test func backgroundIsThrottledButManualRefreshAndTheNextWindowRead() async {
        let appState = await AppState()
        let clock = CursorClock()
        let source = CursorPollSource()
        let poller = UsagePoller(providers: [.cursor: source], appState: appState, clock: clock)
        await poller.start()
        await poller.waitUntilIdle()
        await poller.stop()
        await clock.advance(299)
        await poller.start()
        await poller.waitUntilIdle()
        #expect(await source.modes == [.background])
        await poller.refreshNow()
        await poller.waitUntilIdle()
        await poller.stop()
        #expect(await source.modes == [.background, .interactive])
        await clock.advance(300)
        await poller.start()
        await poller.waitUntilIdle()
        await poller.stop()
        #expect(await source.modes == [.background, .interactive, .background])
    }
}

private func editedReport(_ update: (inout [String: Any]) -> Void) throws -> Data {
    let fixture = try cursorFixtureData("cursor-grok-usage.json")
    var report = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    update(&report)
    return try JSONSerialization.data(withJSONObject: report)
}

private func withTool(_ script: String, run: (URL) throws -> Void) throws {
    let home = try makeScratchHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try installTool(script, home: home)
    try run(home)
}

private func makeScratchHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                             attributes: [.posixPermissions: 0o700])
    return home
}

private func installTool(_ script: String, home: URL) throws {
    let install = home.appendingPathComponent(".local/bin")
    try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
    let tool = install.appendingPathComponent("grok")
    try ("#!/bin/sh\n" + script + "\n").write(to: tool, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
}

private actor CursorClock: UsageClock {
    private(set) var now = Date(timeIntervalSince1970: 1_780_876_800)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    func sleep(for duration: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(3600))
    }
}

private actor CursorPollSource: UsageProvider {
    private(set) var modes: [CredentialAccessMode] = []

    func fetch(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderState {
        modes.append(mode)
        return .stale(last: previous, reason: .cursorCLI(.signInRequired))
    }
}
