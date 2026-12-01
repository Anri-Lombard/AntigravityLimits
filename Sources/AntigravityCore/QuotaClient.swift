import Foundation
import Network

public struct OAuthCredentials: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiryDateMs: Double?
    public var idToken: String?
    public var email: String?
    public var projectId: String?
    public var clientId: String?
    public var clientSecret: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiryDateMs = "expiry_date"
        case idToken = "id_token"
        case email
        case projectId = "project_id"
        case clientId = "client_id"
        case clientSecret = "client_secret"
    }

    public init(
        accessToken: String,
        refreshToken: String?,
        expiryDateMs: Double?,
        idToken: String?,
        email: String?,
        projectId: String?,
        clientId: String?,
        clientSecret: String?
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiryDateMs = expiryDateMs
        self.idToken = idToken
        self.email = email
        self.projectId = projectId
        self.clientId = clientId
        self.clientSecret = clientSecret
    }

    public var expiryDate: Date? {
        expiryDateMs.map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    public var isExpiringSoon: Bool {
        guard let expiryDate else { return false }
        return expiryDate.timeIntervalSinceNow <= 60
    }
}

public actor CredentialsStore {
    public let fileURL: URL

    public init(fileURL: URL = CredentialsStore.defaultURL()) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("AntigravityLimits", isDirectory: true)
            .appendingPathComponent("oauth_creds.json")
    }

    public func load() throws -> OAuthCredentials? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(OAuthCredentials.self, from: data)
    }

    public func save(_ credentials: OAuthCredentials) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(credentials)
        let tempURL = dir.appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: tempURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

public actor QuotaClient {
    private static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    private static let loadCodeAssistEndpoint = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!
    private static let quotaSummaryEndpoint = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!

    private static let fallbackHubVersion = "2.36.0"

    // Google gates the Gemini quota group on minimum hub versions, so read the
    // installed Antigravity app version per request instead of hardcoding.
    public static func resolveUserAgent(
        plistPaths: [String]? = nil
    ) -> String {
        let installed = installedAntigravityVersion(plistPaths: plistPaths ?? defaultAntigravityPlistPaths)
        let version = installed.flatMap { isNewer($0, than: fallbackHubVersion) ? $0 : nil } ?? fallbackHubVersion
        #if arch(arm64)
        return "antigravity/hub/\(version) darwin/arm64"
        #else
        return "antigravity/hub/\(version) darwin/amd64"
        #endif
    }

    private static var defaultAntigravityPlistPaths: [String] {
        [
            "/Applications/Antigravity.app/Contents/Info.plist",
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/Antigravity.app/Contents/Info.plist").path,
        ]
    }

    private static func installedAntigravityVersion(plistPaths: [String]) -> String? {
        for path in plistPaths {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let raw = plist["CFBundleShortVersionString"] as? String
            else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        let a = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    private let store: CredentialsStore
    private let session: URLSession

    public init(store: CredentialsStore = CredentialsStore()) {
        self.store = store
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    public func fetchSnapshot() async throws -> QuotaSnapshot {
        guard var creds = try await store.load() else {
            throw QuotaError.notSignedIn
        }

        if creds.isExpiringSoon {
            creds = try await refreshAccessToken(creds)
        }

        do {
            return try await fetchSummary(with: &creds)
        } catch QuotaError.httpError(401, _) {
            creds = try await refreshAccessToken(creds)
            return try await fetchSummary(with: &creds)
        }
    }

    private func fetchSummary(with creds: inout OAuthCredentials) async throws -> QuotaSnapshot {
        let projectId: String
        if let existing = creds.projectId, !existing.isEmpty {
            projectId = existing
        } else {
            let discovered = try await discoverProjectId(accessToken: creds.accessToken)
            creds.projectId = discovered
            try? await store.save(creds)
            projectId = discovered
        }

        var request = URLRequest(url: Self.quotaSummaryEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(creds.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.resolveUserAgent(), forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["project": projectId])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QuotaError.httpError(0, "Invalid response")
        }
        guard http.statusCode == 200 else {
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw QuotaError.httpError(http.statusCode, snippet)
        }
        return try QuotaSummaryParser.parse(data: data, accountEmail: creds.email)
    }

    private func discoverProjectId(accessToken: String) async throws -> String {
        var request = URLRequest(url: Self.loadCodeAssistEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.resolveUserAgent(), forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "metadata": [
                "ideType": "ANTIGRAVITY",
                "platform": "PLATFORM_UNSPECIFIED",
                "pluginType": "GEMINI",
            ],
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return "aicode-consumers"
        }
        struct ProjectField: Decodable {
            let value: String?
            init(from decoder: Decoder) throws {
                let single = try decoder.singleValueContainer()
                if let str = try? single.decode(String.self) {
                    value = str
                    return
                }
                struct Obj: Decodable { let id: String?; let projectId: String? }
                let obj = try? single.decode(Obj.self)
                value = obj?.id ?? obj?.projectId
            }
        }
        struct Response: Decodable { let cloudaicompanionProject: ProjectField? }
        let decoded = try? JSONDecoder().decode(Response.self, from: data)
        return decoded?.cloudaicompanionProject?.value ?? "aicode-consumers"
    }

    private func refreshAccessToken(_ creds: OAuthCredentials) async throws -> OAuthCredentials {
        guard let refreshToken = creds.refreshToken, !refreshToken.isEmpty else {
            throw QuotaError.notSignedIn
        }
        guard let clientId = creds.clientId, !clientId.isEmpty,
              let clientSecret = creds.clientSecret, !clientSecret.isEmpty
        else {
            throw QuotaError.oauthClientUnavailable
        }

        var request = URLRequest(url: Self.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode([
            "client_id": clientId,
            "client_secret": clientSecret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QuotaError.tokenRefreshFailed("Invalid response")
        }
        guard http.statusCode == 200 else {
            let body = String(data: data.prefix(200), encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw QuotaError.tokenRefreshFailed(body)
        }

        struct RefreshPayload: Decodable {
            let accessToken: String
            let expiresIn: Double?
            let idToken: String?
            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case expiresIn = "expires_in"
                case idToken = "id_token"
            }
        }

        let payload = try JSONDecoder().decode(RefreshPayload.self, from: data)
        var updated = creds
        updated.accessToken = payload.accessToken
        if let expiresIn = payload.expiresIn {
            updated.expiryDateMs = (Date().timeIntervalSince1970 + expiresIn) * 1000
        }
        if let idToken = payload.idToken {
            updated.idToken = idToken
        }
        try await store.save(updated)
        return updated
    }

    /// Runs interactive browser OAuth login using the stored client_id/client_secret (or env overrides).
    public func signInInteractive(openURL: @Sendable (URL) async -> Bool) async throws -> OAuthCredentials {
        let existing = try? await store.load()
        let env = ProcessInfo.processInfo.environment
        guard let clientId = env["ANTIGRAVITY_OAUTH_CLIENT_ID"] ?? existing?.clientId,
              let clientSecret = env["ANTIGRAVITY_OAUTH_CLIENT_SECRET"] ?? existing?.clientSecret,
              !clientId.isEmpty, !clientSecret.isEmpty
        else {
            throw QuotaError.oauthClientUnavailable
        }

        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let server = LoopbackOAuthServer()
        let port = try await server.start()
        defer { server.stop() }

        let redirectURI = "http://127.0.0.1:\(port)/oauth2callback"
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/cloud-platform https://www.googleapis.com/auth/userinfo.email"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent"),
            URLQueryItem(name: "state", value: state),
        ]
        guard let authURL = components.url, await openURL(authURL) else {
            throw QuotaError.loginFailed("Could not open browser.")
        }

        let callback = try await server.waitForCode(expectedState: state, timeoutSeconds: 120)

        var tokenReq = URLRequest(url: Self.tokenEndpoint)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenReq.httpBody = Self.formEncode([
            "code": callback,
            "client_id": clientId,
            "client_secret": clientSecret,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code",
        ])
        let (data, resp) = try await session.data(for: tokenReq)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw QuotaError.loginFailed("Token exchange failed.")
        }
        struct TokenExchange: Decodable {
            let accessToken: String
            let refreshToken: String?
            let expiresIn: Double?
            let idToken: String?
            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case refreshToken = "refresh_token"
                case expiresIn = "expires_in"
                case idToken = "id_token"
            }
        }
        let exchanged = try JSONDecoder().decode(TokenExchange.self, from: data)
        let email = await fetchEmail(accessToken: exchanged.accessToken) ?? existing?.email
        let creds = OAuthCredentials(
            accessToken: exchanged.accessToken,
            refreshToken: exchanged.refreshToken ?? existing?.refreshToken,
            expiryDateMs: exchanged.expiresIn.map { (Date().timeIntervalSince1970 + $0) * 1000 },
            idToken: exchanged.idToken,
            email: email,
            projectId: existing?.projectId,
            clientId: clientId,
            clientSecret: clientSecret
        )
        try await store.save(creds)
        return creds
    }

    private func fetchEmail(accessToken: String) async -> String? {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200
        else { return nil }
        struct UserInfo: Decodable { let email: String? }
        return (try? JSONDecoder().decode(UserInfo.self, from: data))?.email
    }

    private static func formEncode(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = params
            .sorted { $0.key < $1.key }
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
        return Data(body.utf8)
    }
}

/// Minimal loopback HTTP server for Google OAuth desktop redirect.
private final class LoopbackOAuthServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "AntigravityLimits.OAuthLoopback")
    private var listener: NWListener?
    private var startContinuation: CheckedContinuation<UInt16, Error>?
    private var continuation: CheckedContinuation<String, Error>?
    private var expectedState: String = ""

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener

        return try await withCheckedThrowingContinuation { cont in
            self.startContinuation = cont
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, let pending = self.startContinuation else { return }
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue {
                        self.startContinuation = nil
                        pending.resume(returning: port)
                    }
                case let .failed(error):
                    self.startContinuation = nil
                    pending.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
        }
    }

    func waitForCode(expectedState: String, timeoutSeconds: Int) async throws -> String {
        self.expectedState = expectedState
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { cont in
                    self.queue.async { self.continuation = cont }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                throw QuotaError.loginFailed("Sign-in timed out.")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.continuation?.resume(throwing: CancellationError())
            self.continuation = nil
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let firstLine = requestText.split(separator: "\r\n").first ?? ""
            let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let comps = URLComponents(string: "http://127.0.0.1\(path)")
            let items = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })

            let html: String
            let result: Result<String, Error>
            if let error = items["error"], !error.isEmpty {
                html = "<html><body><h3>Sign-in cancelled</h3><p>You can close this tab.</p></body></html>"
                result = .failure(QuotaError.loginFailed(error))
            } else if items["state"] != self.expectedState {
                html = "<html><body><h3>Invalid OAuth state</h3></body></html>"
                result = .failure(QuotaError.loginFailed("State mismatch"))
            } else if let code = items["code"], !code.isEmpty {
                html = "<html><body><h3>Signed in to AntigravityLimits</h3><p>You can close this tab.</p></body></html>"
                result = .success(code)
            } else {
                html = "<html><body><h3>Missing authorization code</h3></body></html>"
                result = .failure(QuotaError.loginFailed("Missing code"))
            }

            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })

            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(with: result)
            }
        }
    }
}
