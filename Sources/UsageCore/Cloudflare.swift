import Foundation
import Security

public enum CloudflareAccountID {
    public static func normalizedID(from rawValue: String?) -> String? {
        guard let value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.utf8.count == 32,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else {
            return nil
        }
        return value.lowercased()
    }
}

public protocol CloudflareTokenStoring: Sendable {
    func read(mode: CredentialAccessMode) throws -> String?
    func write(_ token: String) throws
}

/// The only Cloudflare credential source is the token explicitly pasted in Settings.
public struct KeychainCloudflareTokenStore: CloudflareTokenStoring {
    private static let service = "AIUsageBar Cloudflare API Token"

    private let copyMatching: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let addItem: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let updateItem: @Sendable (CFDictionary, CFDictionary) -> OSStatus

    public init() {
        self.init(copyMatching: SecItemCopyMatching, addItem: SecItemAdd, updateItem: SecItemUpdate)
    }

    public init(
        copyMatching: @escaping @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus,
        addItem: @escaping @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus,
        updateItem: @escaping @Sendable (CFDictionary, CFDictionary) -> OSStatus
    ) {
        self.copyMatching = copyMatching
        self.addItem = addItem
        self.updateItem = updateItem
    }

    private var itemQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: "ai-gateway"]
    }

    public func read(mode: CredentialAccessMode) throws -> String? {
        var query = itemQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        if mode == .background {
            query[kSecUseAuthenticationUI as String] = "fail"
        }
        var result: CFTypeRef?
        let status = copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data,
              let text = String(data: data, encoding: .utf8)
        else {
            throw CredentialStoreReadError.unavailable
        }
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    public func write(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw CredentialStoreReadError.unavailable
        }
        let data = Data(trimmed.utf8)
        var query = itemQuery
        query[kSecAttrLabel as String] = Self.service
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = data
        let status = addItem(query as CFDictionary, nil)
        let finalStatus = status == errSecDuplicateItem
            ? updateItem(itemQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            : status
        guard finalStatus == errSecSuccess else {
            throw CredentialStoreReadError.unavailable
        }
    }
}

public struct CloudflareBalanceParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> CreditBalance {
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.success, response.result.balance.isFinite
        else {
            throw UsageParsingError.parseFailure
        }
        return CreditBalance(balanceUSD: response.result.balance / 100)
    }

    private struct Response: Decodable {
        let success: Bool
        let result: Balance

        struct Balance: Decodable {
            let balance: Double
        }
    }
}

public struct CloudflareCreditsProvider: UsageProvider {
    private let tokenStore: any CloudflareTokenStoring
    private let accountID: @Sendable () -> String?
    private let sender: any HTTPTransport
    private let now: @Sendable () -> Date

    public init(
        tokenStore: any CloudflareTokenStoring,
        accountID: @escaping @Sendable () -> String?,
        sender: (any HTTPTransport)? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.tokenStore = tokenStore
        self.accountID = accountID
        self.sender = sender ?? CloudflareBalanceHTTPTransport()
        self.now = now
    }

    public func fetch(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderState {
        guard let accountID = CloudflareAccountID.normalizedID(from: accountID()),
              let token = try? tokenStore.read(mode: mode), !token.isEmpty,
              token.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            return .stale(last: previous, reason: .credentialUnavailable)
        }

        let url = URL(string: "https://api.cloudflare.com/client/v4/accounts/\(accountID)/ai-gateway/billing/credit-balance")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await sender.send(request)
            if response.statusCode == 401 || response.statusCode == 403 {
                return .stale(last: previous, reason: .tokenExpired)
            }
            guard (200..<300).contains(response.statusCode) else {
                return .stale(last: previous, reason: .networkError)
            }
            let credits = try CloudflareBalanceParser().parse(data)
            let emptyWindow = UsageWindow(percentRemaining: nil, resetsAt: nil)
            return .fresh(ProviderUsage(fiveHour: emptyWindow, weekly: emptyWindow, credits: credits), asOf: now())
        } catch UsageParsingError.parseFailure {
            return .stale(last: previous, reason: .parseFailure)
        } catch {
            return .stale(last: previous, reason: .networkError)
        }
    }

    public func fetchReport(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderFetchReport {
        let state = await fetch(previous: previous, mode: mode)
        return ProviderFetchReport(state: state, chain: [.singlePath(.cloudflareAIGatewayBalance, state: state)])
    }
}

private struct CloudflareBalanceHTTPTransport: HTTPTransport {
    // The response can contain billing metadata even though we only decode the balance.
    // Do not store it in a URL cache or send the token with a redirected request.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await Self.session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, response)
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
