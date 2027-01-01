import Foundation
import Security
import GlossaCore

public enum ChatGPTClientConfig {
    // WHY: Use the official public-client registration endpoint.
    public static let registrationClientID = "dynamic_agent_client"
    static let resource = "https://api.openai.com/v1"
    static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
}

private enum OAuthTokenError: Error { case unusableRefresh }

struct ChatGPTTokens: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var idToken: String
    var expiresAt: Date
    var scopes: [String]
    var earliestRefreshAt: Date?
    static func needsRefresh(expiresAt: Date, now: Date = Date()) -> Bool { expiresAt.timeIntervalSince(now) <= 60 }
}
struct ChatGPTRegistration: Codable, Sendable {
    var clientID: String
    var subject: String
    var tokens: ChatGPTTokens?
}
struct ChatGPTVault: Codable, Sendable {
    var hostID = "urn:uuid:\(UUID().uuidString.lowercased())"
    var registrations: [ChatGPTRegistration] = []
    var active: Int?
}

public protocol ChatGPTBrowserAuthorizing: Sendable {
    func authorize(parameters: [String: String]) async throws -> (callback: URL, redirectURI: String)
}

public actor ChatGPTAccountService: ChatGPTAccount {
    private let secrets: any SecretStoring
    private let session: URLSession
    private let browser: any ChatGPTBrowserAuthorizing
    private var refresh: (id: UUID, task: Task<ChatGPTTokens, Error>)?
    private var generation = 0
    private var catalogVersion = 0
    private var modelCatalog: (generation: Int, data: Data)?
    private var catalogFetch: (id: UUID, generation: Int, task: Task<Data, Error>)?
    private var signingIn = false
    private var signingOut = false
    public init(secrets: any SecretStoring, session: URLSession = URLSession(configuration: .ephemeral),
                browser: any ChatGPTBrowserAuthorizing = LoopbackChatGPTAuthorization()) {
        self.secrets = secrets; self.session = session; self.browser = browser
    }
    private func load() throws -> ChatGPTVault {
        guard let text = try secrets.secret(for: .chatGPTTokens) else { return ChatGPTVault() }
        guard let vault = try? JSONDecoder().decode(ChatGPTVault.self, from: Data(text.utf8)) else {
            throw EngineError.notConfigured("Your ChatGPT sign-in is no longer valid. Sign in again.")
        }
        if let active = vault.active, !vault.registrations.indices.contains(active) {
            throw EngineError.notConfigured("Your saved ChatGPT account is no longer valid. Sign in again.")
        }
        return vault
    }
    private func save(_ vault: ChatGPTVault) throws {
        try secrets.setSecret(String(decoding: JSONEncoder().encode(vault), as: UTF8.self), for: .chatGPTTokens)
    }
    public var isSignedIn: Bool {
        guard !signingOut, let vault = try? load(), let index = vault.active, vault.registrations.indices.contains(index),
              let tokens = vault.registrations[index].tokens else { return false }
        return !tokens.accessToken.isEmpty && tokens.scopes.contains("chatgpt.tokens.use.direct") && tokens.scopes.contains("resource.invoke")
    }
    public func signIn() async throws {
        guard !signingIn, !signingOut else { throw EngineError.notConfigured("ChatGPT sign-in is already in progress") }
        signingIn = true
        defer { signingIn = false }
        var vault = try load()
        try save(vault) // WHY: The host identifier must survive cancelled authorization.
        let version = generation
        let selected = vault.active.flatMap { vault.registrations.indices.contains($0) ? vault.registrations[$0] : nil }
        let state = try OAuthCrypto.random(), nonce = try OAuthCrypto.random(), verifier = try OAuthCrypto.random()
        var parameters = ["client_id": selected?.clientID ?? ChatGPTClientConfig.registrationClientID,
                          "ext_agent_host_id": vault.hostID, "response_type": "code",
                          "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
                          "resource": ChatGPTClientConfig.resource, "state": state, "nonce": nonce,
                          "code_challenge_method": "S256", "code_challenge": try OAuthCrypto.challenge(verifier)]
        if let selected {
            if let token = selected.tokens?.idToken { parameters["id_token_hint"] = token }
        } else { parameters["agent_name_hint"] = "Keyling" }
        let result = try await browser.authorize(parameters: parameters)
        let callback = try Self.validateCallback(result.callback, state: state, existingClientID: selected?.clientID)
        let reply = try await Self.tokenRequest(["grant_type": "authorization_code", "client_id": callback.clientID,
            "code": callback.code, "code_verifier": verifier, "redirect_uri": result.redirectURI,
            "resource": ChatGPTClientConfig.resource], session: session)
        do {
            try Task.checkCancellation()
            guard generation == version else { throw CancellationError() }
            let subject = try await OAuthCrypto.validateIDToken(reply.idToken, clientID: callback.clientID, nonce: nonce, session: session)
            if let selected, selected.subject != subject { throw EngineError.unauthorized }
            try Task.checkCancellation()
            guard generation == version else { throw CancellationError() }
            let registration = ChatGPTRegistration(clientID: callback.clientID, subject: subject, tokens: reply)
            if let index = vault.active { vault.registrations[index] = registration }
            else { vault.registrations.append(registration); vault.active = vault.registrations.count - 1 }
            try save(vault)
            generation += 1
            invalidateCatalog()
            refresh = nil
        } catch {
            // WHY: An unstructured task can revoke even when the caller has already cancelled.
            let session = session
            _ = await Task { try? await Self.revoke(reply, clientID: callback.clientID, session: session) }.value
            throw error
        }
    }

    static func validateCallback(_ url: URL, state: String, existingClientID: String?) throws -> (code: String, clientID: String) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var query: [String: String] = [:]
        for item in items {
            guard query[item.name] == nil else { throw EngineError.unauthorized }
            query[item.name] = item.value ?? ""
        }
        guard query["state"] == state, query["error"] == nil, let code = query["code"], !code.isEmpty else { throw EngineError.unauthorized }
        let id = query["client_id"] ?? existingClientID ?? ""
        guard !id.isEmpty, id != ChatGPTClientConfig.registrationClientID,
              existingClientID == nil || id == existingClientID else { throw EngineError.unauthorized }
        return (code, id)
    }
    public func signOut() async throws {
        guard !signingOut else { return }
        signingOut = true
        defer { signingOut = false }
        // WHY: Let a rotating refresh finish so revocation uses its newest credential.
        if let pending = refresh { _ = try? await pending.task.value }
        generation += 1
        invalidateCatalog()
        refresh = nil
        var vault = try load()
        guard let index = vault.active, vault.registrations.indices.contains(index) else { return }
        let registration = vault.registrations[index]
        vault.registrations[index].tokens = nil
        try save(vault)
        guard let tokens = registration.tokens else { return }
        do { try await Self.revoke(tokens, clientID: registration.clientID, session: session) }
        catch { throw EngineError.network("Signed out locally. Remote revocation was not confirmed. Disconnect Keyling in ChatGPT Settings. Older sign-ins may be listed as Glossa.") }
    }
    private static func revoke(_ tokens: ChatGPTTokens, clientID: String, session: URLSession) async throws {
        let (discoveryData, response) = try await HTTP.data(from: URL(string: "https://auth.openai.com/.well-known/openid-configuration")!, session: session)
        try HTTP.validate(response)
        let discovery = try JSONSerialization.jsonObject(with: discoveryData) as? [String: Any]
        guard let value = discovery?["revocation_endpoint"] as? String, let url = URL(string: value), url.scheme == "https", url.host == "auth.openai.com" else { throw EngineError.invalidResponse("Invalid revocation endpoint") }
        let (_, revoked) = try await HTTP.data(for: Self.formRequest(url, ["token": tokens.refreshToken, "token_type_hint": "refresh_token", "client_id": clientID]), session: session)
        try HTTP.validate(revoked)
    }

    func accessToken() async throws -> String {
        guard !signingOut else { throw CancellationError() }
        let vault = try load()
        guard let index = vault.active, vault.registrations.indices.contains(index), let tokens = vault.registrations[index].tokens else { throw EngineError.notConfigured("Sign in with ChatGPT") }
        guard !tokens.accessToken.isEmpty, tokens.scopes.contains("chatgpt.tokens.use.direct"), tokens.scopes.contains("resource.invoke") else {
            throw EngineError.notConfigured("Sign in and authorize ChatGPT plan usage")
        }
        guard ChatGPTTokens.needsRefresh(expiresAt: tokens.expiresAt) else { return tokens.accessToken }
        if let earliest = tokens.earliestRefreshAt, earliest > Date(), tokens.expiresAt > Date() { return tokens.accessToken }
        if let refresh {
            let version = generation
            let updated = try await refresh.task.value
            guard version == generation else { throw CancellationError() }
            return updated.accessToken
        }
        let registration = vault.registrations[index], version = generation, session = session
        let id = UUID()
        let task = Task {
            let updated: ChatGPTTokens
            do {
                updated = try await Self.tokenRequest(["grant_type": "refresh_token", "client_id": registration.clientID,
                    "refresh_token": tokens.refreshToken, "resource": ChatGPTClientConfig.resource], session: session, previous: tokens)
            } catch OAuthTokenError.unusableRefresh {
                guard self.generation == version else { throw CancellationError() }
                var latest = try self.load()
                latest.registrations[index].tokens = nil
                try self.save(latest)
                throw EngineError.unauthorized
            }
            guard self.generation == version else { throw CancellationError() }
            var latest = try self.load()
            guard latest.active == index, latest.registrations[index].clientID == registration.clientID else { throw CancellationError() }
            latest.registrations[index].tokens = updated
            try self.save(latest) // WHY: Persist rotation before any waiting caller receives the token.
            return updated
        }
        refresh = (id, task)
        defer { if refresh?.id == id { refresh = nil } }
        let updated = try await task.value
        guard generation == version else { throw CancellationError() }
        return updated.accessToken
    }
    func catalog(token: String, session: URLSession) async throws -> Data {
        let version = catalogVersion
        guard !signingOut else { throw CancellationError() }
        let vault = try load()
        guard let index = vault.active, vault.registrations[index].tokens?.accessToken == token else { throw CancellationError() }
        if let modelCatalog, modelCatalog.generation == version { return modelCatalog.data }
        let pending: (id: UUID, generation: Int, task: Task<Data, Error>)
        if let catalogFetch, catalogFetch.generation == version { pending = catalogFetch }
        else {
            pending = (UUID(), version, Task {
                var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
                request.timeoutInterval = 15
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let (data, response) = try await HTTP.boundedData(for: request, session: session, maxBytes: 2_097_152)
                try HTTP.validate(response)
                return data
            })
            catalogFetch = pending
        }
        defer { if catalogFetch?.id == pending.id { catalogFetch = nil } }
        let data = try await pending.task.value
        guard catalogVersion == version, !signingOut else { throw CancellationError() }
        modelCatalog = (version, data)
        return data
    }
    func invalidateCatalog() {
        catalogVersion += 1
        modelCatalog = nil
        catalogFetch?.task.cancel()
        catalogFetch = nil
    }
    static func formRequest(_ url: URL, _ values: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = Data(values.sorted { $0.key < $1.key }.map {
            "\($0.key.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)"
        }.joined(separator: "&").utf8)
        return request
    }
    static func tokenRequest(_ values: [String: String], session: URLSession, previous: ChatGPTTokens? = nil) async throws -> ChatGPTTokens {
        let (data, response) = try await HTTP.data(for: formRequest(ChatGPTClientConfig.tokenURL, values), session: session)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let code = (json["error"] as? String) ?? (json["error"] as? [String: Any])?["code"] as? String
            if values["grant_type"] == "refresh_token", let code,
               ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains(code) {
                throw OAuthTokenError.unusableRefresh
            }
        }
        try HTTP.validate(response)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String, !access.isEmpty,
              let refresh = (json["refresh_token"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) ?? previous?.refreshToken, !refresh.isEmpty,
              let expires = json["expires_in"] as? Double, expires > 0,
              let id = json["id_token"] as? String ?? previous?.idToken,
              (json["token_type"] as? String)?.lowercased() == "bearer" else { throw EngineError.invalidResponse("Invalid OAuth token response") }
        let scopes = (json["scope"] as? String)?.split(separator: " ").map(String.init) ?? previous?.scopes ?? []
        guard scopes.contains("chatgpt.tokens.use.direct"), scopes.contains("resource.invoke") else { throw EngineError.notConfigured("Authorize ChatGPT plan usage during sign-in") }
        return ChatGPTTokens(accessToken: access, refreshToken: refresh, idToken: id, expiresAt: Date().addingTimeInterval(expires), scopes: scopes,
            earliestRefreshAt: (json["earliest_refresh_at"] as? Double).map(Date.init(timeIntervalSince1970:)))
    }
}
