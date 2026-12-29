import Foundation
import Security
import Testing
import UsageCore

@Suite("Cloudflare AI Gateway credits (SWUB-4)")
struct CloudflareCreditTests {
    @Test func documentedResponseRendersOnlyDollars() async throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/cloudflare-ai-gateway-credit-balance.json")
        let sender = BalanceSender(status: 200, body: try Data(contentsOf: fixture))
        let now = Date(timeIntervalSince1970: 1_767_268_800)
        let provider = CloudflareCreditsProvider(
            tokenStore: tokenStore(mode: .background),
            accountID: { "  ABCDEF0123456789ABCDEF0123456789\n" },
            sender: sender,
            now: { now }
        )
        let report = await provider.fetchReport(previous: nil, mode: .background)
        guard case let .fresh(usage, asOf) = report.state else {
            Issue.record("Documented Cloudflare balance was not fresh: \(report.state)")
            return
        }
        #expect(asOf == now)
        #expect(usage.credits == CreditBalance(balanceUSD: 12.505))
        #expect(report.source == .cloudflareAIGatewayBalance)
        let requests = await sender.requests
        let request = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.cloudflare.com/client/v4/accounts/abcdef0123456789abcdef0123456789/ai-gateway/billing/credit-balance")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-cloudflare-token")
        let dropdown = DropdownViewModel(states: [.cloudflare: report.state], now: now,
                                         locale: Locale(identifier: "en_US"))
        let row = try #require(dropdown.rows.first { $0.provider == .cloudflare })
        #expect(row.credits?.title == "AI Gateway credits")
        #expect(row.credits?.amountLabel == "$12.50")
        #expect(row.credits?.barFraction == nil)
        #expect(row.statusTone == nil)
        #expect(row.fiveHour == nil && row.weekly == nil && row.monthly == nil)
        let title = MenuBarTitleFormatter.format([.claude: .hidden, .codex: .hidden, .cloudflare: report.state])
        #expect(String(title.characters) == "Cf $12")
    }

    @Test(arguments: [401, 403, 500])
    func failedRequestRetainsLastReading(status: Int) async {
        let sender = BalanceSender(status: status, body: Data())
        let provider = CloudflareCreditsProvider(tokenStore: tokenStore(mode: .interactive),
                                               accountID: { account }, sender: sender)
        let previous = ProviderUsage(fiveHour: emptyWindow, weekly: emptyWindow,
                                     credits: CreditBalance(balanceUSD: 5.25))
        let expected: StaleReason = status == 500 ? .networkError : .tokenExpired
        #expect(await provider.fetch(previous: previous, mode: .interactive) == .stale(last: previous, reason: expected))
    }

    @Test(arguments: ["", "abcdef0123456789abcxef0123456789", "abcdef0123456789abcdef0123456789/", account])
    func incompleteSetupSkipsNetwork(accountID: String) async {
        let sender = BalanceSender(status: 200, body: Data())
        let provider = CloudflareCreditsProvider(tokenStore: tokenStore(mode: .background, token: nil),
                                               accountID: { accountID }, sender: sender)
        let state = await provider.fetch(previous: nil, mode: .background)
        #expect(state == .stale(last: nil, reason: .credentialUnavailable))
        #expect(await sender.requests.isEmpty)
        let withToken = CloudflareCreditsProvider(tokenStore: tokenStore(mode: .background),
                                                accountID: { accountID }, sender: sender)
        if accountID != account {
            #expect(await withToken.fetch(previous: nil, mode: .background) == state)
            #expect(await sender.requests.isEmpty)
        }
    }

    @Test(arguments: [
        #"{"success":true,"result":{}}"#,
        #"{"success":true,"result":{"balance":"1250.5"}}"#,
        #"{"success":true,"result":{"balance":null}}"#,
        #"{"success":false,"result":{"balance":1250.5}}"#,
        #"{"result":{"balance":1250.5}}"#,
    ])
    func unreadableBalanceNeverBecomesZero(body: String) async {
        let provider = CloudflareCreditsProvider(tokenStore: tokenStore(mode: .background),
                                               accountID: { account },
                                               sender: BalanceSender(status: 200, body: Data(body.utf8)))
        #expect(await provider.fetch(previous: nil, mode: .background) == .stale(last: nil, reason: .parseFailure))
    }

    @Test(arguments: [("-1250.5", -12.505), ("0", 0.0)])
    func readsSignedCentsWithoutClamping(cents: String, dollars: Double) throws {
        let body = Data("""
            {"success":true,"result":{"balance":\(cents)}}
            """.utf8)
        #expect(try CloudflareBalanceParser().parse(body) == CreditBalance(balanceUSD: dollars))
    }

    @Test func tokenReplacementTargetsOnlyTheCloudflareItem() throws {
        let bytes = Data("fixture-replacement-token".utf8)
        let store = KeychainCloudflareTokenStore(
            copyMatching: { _, _ in errSecItemNotFound },
            addItem: { query, _ in
                let attributes = query as NSDictionary
                #expect(attributes[kSecAttrService] as? String == "AIUsageBar Cloudflare API Token")
                #expect(attributes[kSecValueData] as? Data == bytes)
                return errSecDuplicateItem
            },
            updateItem: { query, changes in
                let attributes = query as NSDictionary
                #expect(attributes[kSecClass] as? String == kSecClassGenericPassword as String)
                #expect(attributes[kSecAttrService] as? String == "AIUsageBar Cloudflare API Token")
                #expect(attributes[kSecAttrAccount] as? String == "ai-gateway")
                #expect((changes as NSDictionary)[kSecValueData] as? Data == bytes)
                return errSecSuccess
            }
        )
        try store.write("  fixture-replacement-token\n")
    }
}

private let account = "abcdef0123456789abcdef0123456789"
private let emptyWindow = UsageWindow(percentRemaining: nil, resetsAt: nil)

private func tokenStore(mode: CredentialAccessMode, token: String? = "fixture-cloudflare-token") -> KeychainCloudflareTokenStore {
    KeychainCloudflareTokenStore(
        copyMatching: { query, result in
            let attributes = query as NSDictionary
            #expect(attributes[kSecUseAuthenticationUI] as? String == (mode == .background ? "fail" : nil))
            #expect(attributes[kSecAttrService] as? String == "AIUsageBar Cloudflare API Token")
            guard let token else { return errSecItemNotFound }
            result?.pointee = Data(token.utf8) as CFData
            return errSecSuccess
        },
        addItem: { _, _ in errSecAuthFailed },
        updateItem: { _, _ in errSecAuthFailed }
    )
}

private actor BalanceSender: HTTPTransport {
    let status: Int
    let body: Data
    private(set) var requests: [URLRequest] = []

    init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        return (body, try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
    }
}
