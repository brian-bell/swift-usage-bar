import Foundation
import Testing
@testable import UsageCore

@Suite("Gemini usage")
struct GeminiUsageTests {
    @Test func readsTheWeeklyGeminiAllowanceObservedOnTurtle() throws {
        let usage = try GeminiUsageParser.parse(geminiFixture())
        #expect(usage.fiveHour.percentRemaining == nil)
        #expect(usage.weekly.percentRemaining == 64)
        #expect(usage.weekly.resetsAt == ISO8601DateFormatter().date(from: "2030-01-05T06:07:08Z"))
        #expect(usage.geminiModelWeekly == nil)

        let states: [ProviderID: ProviderState] = [.gemini: .fresh(usage, asOf: .distantPast)]
        #expect(MenuBarTitleFormatter.segments(states).last?.value == "64")
        let row = try #require(DropdownViewModel(states: states).rows.last)
        #expect(row.providerName == "Gemini")
        #expect(row.fiveHour == nil)
        #expect(row.weekly?.percentLabel == "64% remaining")
    }

    @Test(arguments: [nil, 0] as [Double?])
    func distinguishesAnUnavailableFractionFromAnExhaustedAllowance(fraction: Double?) throws {
        let data = try editingGeminiGroups { groups in
            var buckets = try #require(groups[0]["buckets"] as? [[String: Any]])
            buckets[0]["remaining_fraction"] = fraction
            groups[0]["buckets"] = buckets
        }
        if fraction == nil {
            #expect(throws: GeminiUsageError.noReading) { try GeminiUsageParser.parse(data) }
        } else {
            #expect(try GeminiUsageParser.parse(data).weekly.percentRemaining == 0)
        }
    }

    @Test func excludesOtherGroupsAndDisplaysOnlyAnIndependentGeminiModelAsTheThirdWindow() throws {
        let data = try editingGeminiGroups { groups in
            var buckets = try #require(groups[0]["buckets"] as? [[String: Any]])
            buckets.append([
                "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.82,
                "reset_time": "2030-01-02T03:04:05Z",
            ])
            groups[0]["buckets"] = buckets
            groups.append(["name": "Claude and GPT models", "buckets": [[
                "id": "3p-weekly", "window": "weekly", "remaining_fraction": 0.01,
            ]]])
            groups.append(["name": "Gemini 4 Argon", "buckets": [[
                "id": "gemini-argon-wtu-weekly", "window": "weekly", "remaining_fraction": 0.02,
                "reset_time": "2030-01-06T07:08:09Z",
            ]]])
        }
        let usage = try GeminiUsageParser.parse(data)
        let states: [ProviderID: ProviderState] = [.gemini: .fresh(usage, asOf: .distantPast)]
        #expect(MenuBarTitleFormatter.segments(states).last?.value == "82/64/2")
        let row = try #require(DropdownViewModel(states: states).rows.last)
        #expect(row.geminiModelWeekly?.percentLabel == "2% remaining")
        #expect(row.statusTone == .normal)
    }

    @Test func doesNotUseAnotherGroupWhenGeminiIsMissing() throws {
        let data = try editingGeminiGroups { $0[0]["name"] = "Claude and GPT models" }
        #expect(throws: GeminiUsageError.noReading) { try GeminiUsageParser.parse(data) }
    }

    @Test func missingCLIProducesAGreyGeminiRowWithAnInstallHint() async throws {
        let provider = GeminiUsageProvider(home: URL(fileURLWithPath: "/dev/null"))
        let state = await provider.fetch(previous: nil)
        let row = try #require(DropdownViewModel(states: [.gemini: state]).rows.last)
        #expect(row.isStale)
        #expect(row.staleMessage == "Stale: Antigravity CLI not found")
    }

    @Test func signedRunnerReadsTheFixtureWithoutInputOrUpdates() throws {
        try withDisposableAntigravity("""
            if [ "$#" -eq 1 ] && [ "$1" = --version ]; then
                printf '1.6.4\\n'
                exit 0
            fi
            [ "$#" -eq 2 ] && [ "$1" = usage ] && [ "$2" = --json ] || exit 12
            [ ! -t 0 ] && [ ! -t 1 ] && [ ! -t 2 ] || exit 13
            if read -r line; then exit 14; fi
            [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = true ] || exit 15
            [ "$BROWSER" = /usr/bin/false ] || exit 16
            [ "$PWD" != "$HOME" ] || exit 17
            set -- ./*
            [ "$1" = './*' ] || exit 18
            printf '%s' '\(String(decoding: try geminiFixture(), as: UTF8.self))'
            """) { home in
            let report = try GeminiCLI.read(home: home, acceptsSignature: { _ in true })
            let expected = try geminiFixture()
            #expect(report == expected)
        }
    }

    @Test(arguments: ["1.5.21", "1.5.22"])
    func versionGateAndSignedOutDiagnostic(version: String) throws {
        try withDisposableAntigravity("""
            if [ "$#" -eq 1 ] && [ "$1" = --version ]; then
                printf '%s\\n' '\(version)'
                exit 0
            fi
            printf '%s\\n' 'You are not logged into Antigravity' >&2
            exit 1
            """) { home in
            do {
                _ = try GeminiCLI.read(home: home, acceptsSignature: { _ in true })
                Issue.record("Expected usage to be unavailable")
            } catch let error as GeminiCLI.Failure {
                let reason: GeminiUnavailableReason = version == "1.5.21" ? .cliVersion : .signInRequired
                #expect(error.reason == reason)
            }
        }
    }

    @Test func refusesAnUnsignedAntigravityExecutable() throws {
        try withDisposableAntigravity("printf '1.6.4\\n'") { home in
            do {
                _ = try GeminiCLI.read(home: home)
                Issue.record("Ran a CLI without Google's signature")
            } catch let error as GeminiCLI.Failure {
                #expect(error.reason == .cliUntrusted)
            }
        }
    }

    @Test func excessiveHelperOutputFailsWithoutAReading() throws {
        let block = String(repeating: "x", count: 8192)
        try withDisposableAntigravity("""
            if [ "$1" = --version ]; then printf '1.6.4\\n'; exit 0; fi
            i=0
            while [ "$i" -lt 129 ]; do
                printf '%s' '\(block)'
                i=$((i + 1))
            done
            """) { home in
            do {
                _ = try GeminiCLI.read(home: home, acceptsSignature: { _ in true })
                Issue.record("Returned more than 1 MiB of CLI output")
            } catch let error as GeminiCLI.Failure {
                #expect(error.reason == .cliUnavailable)
            }
        }
    }

    @Test func sharedGeminiWindowsWarnButTheDedicatedModelDoesNot() async {
        let sender = GeminiWarnings()
        let notifier = ThresholdNotifier(sender: sender)
        let previous = ProviderUsage(
            fiveHour: UsageWindow(percentRemaining: 70, resetsAt: nil),
            weekly: UsageWindow(percentRemaining: 64, resetsAt: nil),
            geminiModelWeekly: UsageWindow(percentRemaining: 46, resetsAt: nil)
        )
        let usage = ProviderUsage(
            fiveHour: UsageWindow(percentRemaining: 65, resetsAt: nil),
            weekly: UsageWindow(percentRemaining: 12, resetsAt: nil),
            geminiModelWeekly: UsageWindow(percentRemaining: 2, resetsAt: nil)
        )
        await notifier.evaluate(previous: previous, current: usage, provider: .gemini, thresholds: [15])
        #expect(await sender.warnings.map(\.title) == ["Gemini weekly usage below 15%"])
    }

    @Test func automaticChecksRespectFiveMinutesWithoutBlockingRefreshNow() async {
        let appState = await AppState()
        let clock = GeminiTestClock()
        let source = GeminiPollSource()
        let poller = UsagePoller(providers: [.gemini: source], appState: appState, clock: clock)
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

private func editingGeminiGroups(_ change: (inout [[String: Any]]) throws -> Void) throws -> Data {
    let json = try JSONSerialization.jsonObject(with: geminiFixture())
    var root = try #require(json as? [String: Any])
    var command = try #require(root["command"] as? [String: Any])
    var data = try #require(command["data"] as? [String: Any])
    var groups = try #require(data["groups"] as? [[String: Any]])
    try change(&groups)
    data["groups"] = groups
    command["data"] = data
    root["command"] = command
    return try JSONSerialization.data(withJSONObject: root)
}

private func geminiFixture() throws -> Data {
    let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: directory.appendingPathComponent("Fixtures/agy-gemini-usage.json"))
}

private func withDisposableAntigravity(_ program: String, _ body: (URL) throws -> Void) throws {
    let fileManager = FileManager.default
    let home = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let binaryDirectory = home.appendingPathComponent(".local/bin")
    try fileManager.createDirectory(at: binaryDirectory, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: home) }
    let tool = binaryDirectory.appendingPathComponent("agy")
    try ("#!/bin/sh\n" + program + "\n").write(to: tool, atomically: true, encoding: .utf8)
    try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    try body(home)
}

private actor GeminiTestClock: UsageClock {
    private(set) var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    func sleep(for duration: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(3600))
    }
}

private actor GeminiPollSource: UsageProvider {
    private(set) var modes: [CredentialAccessMode] = []

    func fetch(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderState {
        modes.append(mode)
        return .stale(last: previous, reason: .gemini(.signInRequired))
    }
}

private actor GeminiWarnings: NotificationSending {
    private(set) var warnings: [UsageThresholdNotification] = []
    func send(_ notification: UsageThresholdNotification) async throws { warnings.append(notification) }
}
