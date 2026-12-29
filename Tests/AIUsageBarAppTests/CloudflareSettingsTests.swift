import os
import Testing
import UsageCore

@testable import AIUsageBarApp

@Suite("Cloudflare Settings (SWUB-4)")
struct CloudflareSettingsTests {
    @Test @MainActor func savesAccountAndTokenOnlyWhenSettingsAreApplied() throws {
        let store = SettingsStore(defaults: isolatedDefaults())
        let tokenStore = RecordingCloudflareTokenStore()
        let model = UsageBarShellModel(
            appState: AppState(), settingsStore: store,
            usageController: RecordingUsageController(), launchAtLoginManager: RecordingLaunchAtLoginManager(),
            cloudflareTokenStore: tokenStore
        )
        var draft = AppSettingsDraft.capture(from: model)
        #expect(!draft.visibility(for: .cloudflare))
        draft.providerVisibility[.cloudflare] = true
        draft.cloudflareAccountID = " ABCDEF0123456789ABCDEF0123456789 "
        draft.cloudflareToken = " fixture-cloudflare-token "
        #expect(!store.isProviderVisible(.cloudflare))
        #expect(store.cloudflareAccountID == nil)
        #expect(tokenStore.writes == [])

        try draft.saveCloudflareSettings(to: model)
        draft.apply(to: model)
        #expect(store.isProviderVisible(.cloudflare))
        #expect(store.cloudflareAccountID == "abcdef0123456789abcdef0123456789")
        #expect(tokenStore.writes == ["fixture-cloudflare-token"])
        let reopened = AppSettingsDraft.capture(from: model)
        #expect(reopened.cloudflareToken.isEmpty)
        try reopened.saveCloudflareSettings(to: model)
        #expect(tokenStore.writes.count == 1)
    }

    @Test @MainActor func invalidAccountIDDoesNotReplaceCredentials() throws {
        let store = SettingsStore(defaults: isolatedDefaults())
        store.cloudflareAccountID = "abcdef0123456789abcdef0123456789"
        let tokenStore = RecordingCloudflareTokenStore()
        let model = UsageBarShellModel(
            appState: AppState(), settingsStore: store,
            usageController: RecordingUsageController(), launchAtLoginManager: RecordingLaunchAtLoginManager(),
            cloudflareTokenStore: tokenStore
        )
        var draft = AppSettingsDraft.capture(from: model)
        draft.cloudflareAccountID = "not-an-account-id"
        draft.cloudflareToken = "fixture-cloudflare-token"
        #expect(throws: CloudflareSettingsError.invalidAccountID) {
            try draft.saveCloudflareSettings(to: model)
        }
        #expect(store.cloudflareAccountID == "abcdef0123456789abcdef0123456789")
        #expect(tokenStore.writes.isEmpty)
    }
}

private final class RecordingCloudflareTokenStore: CloudflareTokenStoring {
    private let storage = OSAllocatedUnfairLock(initialState: [String]())
    var writes: [String] { storage.withLock { $0 } }
    func read(mode: CredentialAccessMode) throws -> String? { storage.withLock { $0.last } }
    func write(_ token: String) throws { storage.withLock { $0.append(token) } }
}
