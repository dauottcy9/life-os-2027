import Foundation
import UIKit
import Security
import CryptoKit
import AuthenticationServices

// One account per installation. The app supplies only the public iOS OAuth client ID
// (GIDClientID) and its reversed URL scheme in Info.plist. Tokens never enter WebKit.
@MainActor
final class NouraGmail: NSObject, ASWebAuthenticationPresentationContextProviding {
    struct Message: Codable, Equatable, Sendable {
        let id, threadId, from, replyTo, subject, body, date: String
        let unread: Bool
    }

    private struct Configuration {
        let clientID: String
        let scheme: String
        var redirect: String { scheme + ":/oauth2callback" }
    }
    private struct Login: Codable {
        let email, access, refresh: String
        let expiration: Date
    }

    private var configuration: Configuration?
    private var login: Login?
    private var busy = false
    private var browser: ASWebAuthenticationSession?
    private var anchor: UIWindow?
    private var requestID: UUID?
    private var completion: CheckedContinuation<URL, Error>?
    private static let scopes = ["https://www.googleapis.com/auth/gmail.readonly",
                                 "https://www.googleapis.com/auth/gmail.send"]
    var isConfigured: Bool { configuration != nil }
    var isConnected: Bool { login != nil }
    var email: String? { login?.email }

    override init() {
        super.init()
        try? configure()
    }

    func configure() throws {
        guard !busy else { throw MailFailure.busy }
        guard let id = (Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              id.range(of: #"^[0-9]+-[a-zA-Z0-9-]+\.apps\.googleusercontent\.com$"#,
                       options: .regularExpression) != nil,
              let urls = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String:Any]]
        else { throw MailFailure.configuration }
        let scheme = id.split(separator: ".").reversed().joined(separator: ".").lowercased()
        let schemes = urls.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        guard schemes.contains(where: { $0.lowercased() == scheme }) else { throw MailFailure.configuration }
        configuration = Configuration(clientID: id, scheme: scheme)
        login = nil
        if let data = try MailKeychain.load(id) {
            guard let saved = try? JSONDecoder().decode(Login.self, from: data),
                  !saved.refresh.isEmpty, !saved.access.isEmpty, MailMIME.isAddress(saved.email)
            else { throw MailFailure.keychain }
            login = saved
        }
    }

    private func begin() throws -> Configuration {
        try Task.checkCancellation()
        guard !busy else { throw MailFailure.busy }
        if login == nil { try configure() }
        guard let configuration else { throw MailFailure.configuration }
        busy = true
        return configuration
    }

    private func save(_ value: Login, for config: Configuration) throws {
        try MailKeychain.store(JSONEncoder().encode(value), id: config.clientID)
        login = value
    }

    @discardableResult
    func connect(window: UIWindow) async throws -> String {
        let config = try begin()
        defer { busy = false }
        if let login {
            _ = try await credential(config)
            return login.email
        }
        let state = try Self.randomString()
        let verifier = try Self.randomString()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).mailBase64URL
        var auth = URLComponents()
        auth.scheme = "https"
        auth.host = "accounts.google.com"
        auth.path = "/o/oauth2/v2/auth"
        auth.percentEncodedQuery = MailHTTP.parameters([
            "client_id": config.clientID, "redirect_uri": config.redirect,
            "response_type": "code", "state": state,
            "scope": Self.scopes.joined(separator: " "),
            "code_challenge": challenge, "code_challenge_method": "S256",
            "access_type": "offline", "prompt": "select_account consent"
        ])
        guard let authURL = auth.url else { throw MailFailure.configuration }
        let callback = try await authorize(authURL, scheme: config.scheme, window: window)
        let code = try MailHTTP.callbackCode(callback, scheme: config.scheme, state: state)
        let token = try await Self.exchange(config, parameters: [
            "code": code, "code_verifier": verifier, "grant_type": "authorization_code",
            "redirect_uri": config.redirect
        ])
        guard let refresh = token.refresh_token, !refresh.isEmpty else { throw MailFailure.offlineAccess }
        struct Profile: Decodable { let emailAddress: String }
        let profile: Profile = try await MailHTTP.get("profile", bearer: token.access_token,
                                                     query: ["fields":"emailAddress"])
        guard MailMIME.isAddress(profile.emailAddress) else { throw MailFailure.profile }
        try Task.checkCancellation()
        try save(Login(email: profile.emailAddress, access: token.access_token, refresh: refresh,
                       expiration: Date().addingTimeInterval(token.expires_in)), for: config)
        return profile.emailAddress
    }

    // ASWebAuthenticationSession receives the callback itself, including on iPadOS 16.
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // The window is retained from before start() until the session finishes.
        anchor ?? ASPresentationAnchor()
    }

    private func authorize(_ url: URL, scheme: String, window: UIWindow) async throws -> URL {
        let id = UUID()
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) {
                    [weak self] callback, error in
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    Task { @MainActor in
                        guard let self, self.requestID == id else { return }
                        if error == nil, let callback {
                            self.finish(.success(callback))
                        } else {
                            self.finish(.failure(cancelled ? MailFailure.cancelled : MailFailure.authorization))
                        }
                    }
                }
                requestID = id
                browser = session
                anchor = window
                completion = continuation
                session.presentationContextProvider = self
                if !session.start() { finish(.failure(MailFailure.authorization)) }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, self.requestID == id else { return }
                self.browser?.cancel()
                self.finish(.failure(CancellationError()))
            }
        })
    }

    private func finish(_ result: Result<URL,Error>) {
        let pending = completion
        completion = nil
        requestID = nil
        browser = nil
        anchor = nil
        pending?.resume(with: result)
    }

    private static func randomString() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess
        else { throw MailFailure.authorization }
        return Data(bytes).mailBase64URL
    }

    private struct Token: Decodable {
        let access_token, token_type: String
        let refresh_token, scope: String?
        let expires_in: TimeInterval
    }

    private static func exchange(_ config: Configuration, parameters: [String:String]) async throws -> Token {
        var form = parameters
        form["client_id"] = config.clientID
        let data = try await MailHTTP.oauth("token", form: form)
        guard let token = try? JSONDecoder().decode(Token.self, from: data),
              token.token_type.lowercased() == "bearer", token.expires_in > 0,
              !token.access_token.isEmpty else { throw MailFailure.authorization }
        // A refresh may omit "scope" when the grant is unchanged.
        if let scope = token.scope {
            guard Set(scope.split(separator: " ").map(String.init)) == Set(scopes)
            else { throw MailFailure.scopes }
        } else if parameters["grant_type"] != "refresh_token" {
            throw MailFailure.scopes
        }
        return token
    }

    private func credential(_ config: Configuration, force: Bool = false) async throws -> Login {
        guard let login else { throw MailFailure.signIn }
        if !force && login.expiration.timeIntervalSinceNow > 120 { return login }
        do {
            let token = try await Self.exchange(config, parameters: [
                "grant_type": "refresh_token", "refresh_token": login.refresh
            ])
            let refreshed = Login(email: login.email, access: token.access_token,
                                  refresh: token.refresh_token.flatMap { $0.isEmpty ? nil : $0 } ?? login.refresh,
                                  expiration: Date().addingTimeInterval(token.expires_in))
            try save(refreshed, for: config)
            return refreshed
        } catch let error as MailFailure where error == .signIn || error == .scopes {
            try MailKeychain.remove(config.clientID)
            self.login = nil
            throw error
        }
    }

    // Revoke only on explicit disconnect. Local removal precedes the network request.
    func disconnect(revoke: Bool = true) async throws {
        if let browser {
            browser.cancel()
            finish(.failure(MailFailure.cancelled))
            return
        }
        let config = try begin()
        defer { busy = false }
        let previous = login
        try MailKeychain.remove(config.clientID)
        login = nil
        guard revoke, let previous else { return }
        do {
            _ = try await MailHTTP.oauth("revoke", form: ["token": previous.refresh])
        } catch {
            throw MailFailure.localOnly
        }
    }

    private func read<Value>(_ config: Configuration, _ operation: (String) async throws -> Value) async throws -> Value {
        let bearer = try await credential(config).access
        do {
            return try await operation(bearer)
        } catch MailFailure.expired {
            let renewed = try await credential(config, force: true)
            return try await operation(renewed.access)
        }
    }

    // Includes archived received mail. Local midnight to local midnight also works on DST days.
    func listToday(limit: Int = 50) async throws -> [Message] {
        let config = try begin()
        defer { busy = false }
        guard limit > 0 else { return [] }
        guard let today = Calendar.current.dateInterval(of: .day, for: Date())
        else { throw MailFailure.response }
        return try await read(config) { bearer in
            try await MailReader.fetch(interval: today, limit: limit, bearer: bearer)
        }
    }

    // The host must show the exact recipient, subject and full text, then obtain confirmation.
    // These are the only entry points that can transmit a message.
    @discardableResult
    func send(to: String, subject: String, body: String) async throws -> String {
        let config = try begin()
        defer { busy = false }
        return try await submit(config, to: to, subject: subject, body: body, original: nil)
    }

    @discardableResult
    func reply(to message: Message, body: String) async throws -> String {
        let config = try begin()
        defer { busy = false }
        // Re-read the immutable Gmail headers. Never trust a thread, address or Message-ID
        // supplied by the UI, the email body, or an assistant.
        let original = try await read(config) { bearer in
            try await MailReader.message(message.id, metadata: true, bearer: bearer)
        }
        guard original.id == message.id, original.threadId == message.threadId,
              original.replyAddress == message.replyTo, original.subject == message.subject
        else { throw MailFailure.changed }
        return try await submit(config, to: message.replyTo, subject: message.subject,
                                body: body, original: original)
    }

    private func submit(_ config: Configuration, to: String, subject: String,
                        body: String, original: MailReader.Envelope?) async throws -> String {
        guard let email else { throw MailFailure.signIn }
        let raw = try MailMIME.compose(from: email, to: to, subject: subject,
                                      body: body, original: original)
        let token = try await credential(config)
        var payload = ["raw": raw.mailBase64URL]
        payload["threadId"] = original?.threadId
        do {
            return try await MailHTTP.submit(payload, bearer: token.access)
        } catch MailFailure.expired {
            // Do not automatically replay a write, even on an authentication failure.
            _ = try await credential(config, force: true)
            throw MailFailure.confirmAgain
        }
    }
}

private enum MailFailure: LocalizedError, Equatable {
    case configuration, busy, keychain, signIn, authorization, cancelled, scopes, offlineAccess
    case profile, expired, network, response, denied, missing, rateLimit, localOnly
    case address, header, empty, changed, thread, uncertain, confirmAgain

    var errorDescription: String? {
        switch self {
        case .configuration: return "Gmail est facultatif. Configure le client OAuth iOS dans Local.xcconfig sur le Mac, puis recompile Life OS."
        case .busy: return "Une opération Gmail est déjà en cours."
        case .keychain: return "Impossible d’accéder au trousseau sécurisé de l’iPad."
        case .signIn, .expired: return "Connecte de nouveau ton compte Gmail."
        case .authorization: return "Google n’a pas validé la connexion. Vérifie le client iOS et son schéma de retour."
        case .cancelled: return "Connexion à Gmail annulée."
        case .scopes: return "Autorise la lecture et l’envoi Gmail pour cette application."
        case .offlineAccess: return "Impossible de conserver la connexion. Reconnecte ton compte en autorisant l’accès hors ligne."
        case .profile: return "Impossible de vérifier l’adresse Gmail du compte."
        case .network: return "Gmail est inaccessible. Vérifie la connexion Internet."
        case .response: return "Réponse inattendue de Gmail."
        case .denied: return "Google refuse cet accès. Vérifie l’activation de l’API Gmail et les autorisations du compte."
        case .missing: return "Ce message n’est plus disponible."
        case .rateLimit: return "Gmail reçoit trop de requêtes. Réessaie dans un instant."
        case .localOnly: return "Compte retiré de cet iPad. La révocation n’a pas été confirmée par Google. Vérifie les accès dans ton compte Google."
        case .address: return "Vérifie l’adresse du destinataire. Une seule adresse e-mail est acceptée."
        case .header: return "Vérifie l’objet du message. Il doit tenir sur une ligne."
        case .empty: return "Le message est vide ou trop long."
        case .changed: return "Ce message ne correspond plus à la réponse préparée. Rouvre-le dans Gmail."
        case .thread: return "Impossible de rattacher cette réponse à la conversation. Réponds directement dans Gmail."
        case .uncertain: return "Envoi non confirmé. Vérifie tes messages envoyés dans Gmail avant de réessayer."
        case .confirmAgain: return "Connexion renouvelée. Vérifie le message et confirme à nouveau l’envoi."
        }
    }
}

private enum MailKeychain {
    private static func query(_ id: String) -> [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "LifeOS") + ".Noura.Gmail.v1",
         kSecAttrAccount as String: id,
         kSecAttrSynchronizable as String: false]
    }

    static func load(_ id: String) throws -> Data? {
        var attributes = query(id)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data else { throw MailFailure.keychain }
        return bytes
    }

    static func store(_ data: Data, id: String) throws {
        var attributes = query(id)
        let update: [String:Any] = [kSecValueData as String:data,
                                    kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(attributes as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            attributes.merge(update) { _, value in value }
            guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw MailFailure.keychain }
        } else if status != errSecSuccess { throw MailFailure.keychain }
    }

    static func remove(_ id: String) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MailFailure.keychain }
    }
}

private extension Data {
    var mailBase64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(mailBase64URL string: String) {
        let base = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: base + String(repeating: "=", count: (4 - base.utf8.count % 4) % 4))
    }
}

private final class MailNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum MailHTTP {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 25
        c.timeoutIntervalForResource = 45
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c, delegate: MailNoRedirect(), delegateQueue: nil)
    }()

    static func parameters(_ fields: [String:String]) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escaped(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: safe) ?? "" }
        return fields.sorted { $0.key < $1.key }.map { escaped($0.key) + "=" + escaped($0.value) }.joined(separator:"&")
    }

    static func callbackCode(_ url: URL, scheme: String, state: String) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme, components.host == nil,
              components.percentEncodedPath == "/oauth2callback", components.fragment == nil,
              let items = components.queryItems else { throw MailFailure.authorization }
        func unique(_ name: String) -> String? {
            let matches = items.filter { $0.name == name }
            return matches.count == 1 ? matches.first?.value : nil
        }
        guard unique("state") == state else { throw MailFailure.authorization }
        if unique("error") == "access_denied" { throw MailFailure.cancelled }
        guard !items.contains(where: { $0.name == "error" }),
              let code = unique("code"), !code.isEmpty else { throw MailFailure.authorization }
        return code
    }

    static func oauth(_ action: String, form: [String:String]) async throws -> Data {
        guard ["token","revoke"].contains(action),
              let url = URL(string: "https://oauth2.googleapis.com/" + action)
        else { throw MailFailure.configuration }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(parameters(form).utf8)
        return try await perform(request)
    }

    private static func gmail(_ resource: String, bearer: String, query: [String:String]) throws -> URLRequest {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "gmail.googleapis.com"
        url.path = "/gmail/v1/users/me/" + resource
        if !query.isEmpty { url.percentEncodedQuery = parameters(query) }
        guard let endpoint = url.url else { throw MailFailure.configuration }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func get<T:Decodable>(_ resource: String, bearer: String, query: [String:String]) async throws -> T {
        let data = try await perform(gmail(resource, bearer: bearer, query: query))
        guard let result = try? JSONDecoder().decode(T.self, from: data) else { throw MailFailure.response }
        return result
    }

    static func submit(_ payload: [String:String], bearer: String) async throws -> String {
        var request = try gmail("messages/send", bearer: bearer, query: ["fields":"id"])
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        let data = try await perform(request, sending: true)
        struct Sent: Decodable { let id: String }
        guard let receipt = try? JSONDecoder().decode(Sent.self, from: data), !receipt.id.isEmpty
        else { throw MailFailure.uncertain }
        return receipt.id
    }

    private static func perform(_ request: URLRequest, sending: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            if sending { throw MailFailure.uncertain }
            try Task.checkCancellation()
            throw MailFailure.network
        }
        let (data, response) = result
        guard let http = response as? HTTPURLResponse else {
            throw sending ? MailFailure.uncertain : MailFailure.response
        }
        switch http.statusCode {
        case 200...299: return data
        case 400 where request.url?.host == "oauth2.googleapis.com":
            struct Problem: Decodable { let error: String }
            let reason = try? JSONDecoder().decode(Problem.self, from: data).error
            if reason == "invalid_grant" { throw MailFailure.signIn }
            if reason == "invalid_token", request.url?.path == "/revoke" { return Data() }
            throw MailFailure.authorization
        case 401: throw MailFailure.expired
        case 403: throw MailFailure.denied
        case 404: throw MailFailure.missing
        case 429: throw MailFailure.rateLimit
        default: throw sending ? MailFailure.uncertain : MailFailure.response
        }
    }
}

private enum MailReader {
    private struct ListPage: Decodable {
        struct Item: Decodable { let id: String }
        let messages: [Item]?
        let nextPageToken: String?
    }
    struct Part: Decodable {
        struct Header: Decodable { let name, value: String }
        struct Body: Decodable { let data: String? }
        let mimeType, filename: String?
        let headers: [Header]?
        let body: Body?
        let parts: [Part]?

        func header(_ name: String) -> String? {
            headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        // Decode only inline text. No attachment download, external resource or HTML view.
        func content(_ type: String, depth: Int = 0) -> String? {
            guard depth < 16, (filename ?? "").isEmpty,
                  !(header("Content-Disposition") ?? "").lowercased().contains("attachment")
            else { return nil }
            let mime = mimeType?.lowercased() ?? ""
            if mime.hasPrefix("multipart/") {
                for part in parts ?? [] {
                    if let text = part.content(type, depth: depth + 1), !text.isEmpty { return text }
                }
            }
            guard mime == type, let encoded = body?.data, !encoded.isEmpty,
                  encoded.utf8.count <= 4_000_000, let bytes = Data(mailBase64URL: encoded) else { return nil }
            let value = MailMIME.decode(bytes, charset: header("Content-Type") ?? "")
            let text = type == "text/html" ? MailMIME.plainHTML(value) : value
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    struct Envelope: Decodable {
        let id, threadId: String
        let labelIds: [String]?
        let internalDate, snippet: String?
        let payload: Part?

        var subject: String { MailMIME.header(payload?.header("Subject") ?? "") }
        var replyAddress: String {
            let key = payload?.header("Reply-To") != nil ? "Reply-To" : "From"
            let candidates = payload?.headers?.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame } ?? []
            guard candidates.count == 1 else { return "" }
            return MailMIME.address(candidates[0].value) ?? ""
        }

        func asMessage(in interval: DateInterval) -> NouraGmail.Message? {
            let labels = Set(labelIds ?? [])
            guard labels.isDisjoint(with: ["SPAM","TRASH","SENT","DRAFT"]),
                  let millis = Int64(internalDate ?? "") else { return nil }
            let stamp = Date(timeIntervalSince1970: Double(millis) / 1000)
            guard stamp >= interval.start, stamp < interval.end else { return nil }
            let text = payload?.content("text/plain") ?? payload?.content("text/html")
                ?? MailMIME.entities(snippet ?? "")
            let from = MailMIME.header(payload?.header("From") ?? "")
            let plain = text.utf8.count <= 120_000 ? text : String(text.prefix(30_000)) + "…"
            return NouraGmail.Message(id: id, threadId: threadId, from: from, replyTo: replyAddress,
                                      subject: subject, body: plain,
                                      date: ISO8601DateFormatter().string(from: stamp),
                                      unread: labels.contains("UNREAD"))
        }
    }

    static func message(_ id: String, metadata: Bool, bearer: String) async throws -> Envelope {
        guard id.range(of: #"^[a-zA-Z0-9_-]{1,128}$"#, options: .regularExpression) != nil
        else { throw MailFailure.missing }
        let query = metadata
            ? ["format":"metadata","fields":"id,threadId,payload/headers"]
            : ["format":"full","fields":"id,threadId,labelIds,internalDate,snippet,payload"]
        let original: Envelope = try await MailHTTP.get("messages/" + id, bearer: bearer, query: query)
        guard original.id == id else { throw MailFailure.response }
        return original
    }

    static func fetch(interval: DateInterval, limit: Int, bearer: String) async throws -> [NouraGmail.Message] {
        let start = Int64(interval.start.timeIntervalSince1970) - 1
        let end = Int64(interval.end.timeIntervalSince1970)
        let q = "after:\(start) before:\(end) -in:sent -in:drafts -in:trash -in:spam"
        var token: String?
        var visited = Set<String>()
        var seen = Set<String>()
        var results = [NouraGmail.Message]()
        repeat {
            try Task.checkCancellation()
            var query = ["q":q, "maxResults":String(min(limit - results.count, 500)),
                         "includeSpamTrash":"false","fields":"messages(id),nextPageToken"]
            query["pageToken"] = token
            let page: ListPage = try await MailHTTP.get("messages", bearer: bearer, query: query)
            let ids = (page.messages ?? []).map(\.id).filter { seen.insert($0).inserted }
            for startIndex in stride(from: 0, to: ids.count, by: 4) {
                try Task.checkCancellation()
                let batch = ids[startIndex..<min(startIndex + 4, ids.count)]
                try await withThrowingTaskGroup(of: NouraGmail.Message?.self) { group in
                    for id in batch {
                        group.addTask {
                            do {
                                let item = try await message(id, metadata: false, bearer: bearer)
                                return item.asMessage(in: interval)
                            } catch MailFailure.missing { return nil }
                        }
                    }
                    for try await item in group {
                        if let item { results.append(item) }
                    }
                }
            }
            guard let next = page.nextPageToken, !next.isEmpty, visited.insert(next).inserted else { break }
            token = next
        } while results.count < limit
        return Array(results.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }.prefix(limit))
    }
}

private enum MailMIME {
    static func isAddress(_ value: String) -> Bool {
        guard value.utf8.count <= 254, value.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }),
              let at = value.firstIndex(of: "@"), value[..<at].utf8.count <= 64,
              !value.hasPrefix("."), !value[..<at].hasSuffix("."), !value.contains("..")
        else { return false }
        let pattern = #"^[a-zA-Z0-9.!#$%&'*+/=?^_{}|~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$"#
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    static func address(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if isAddress(value) { return value }
        guard value.hasSuffix(">"), let left = value.firstIndex(of: "<"),
              !value[..<left].contains(">"), !value[..<left].contains("@")
        else { return nil }
        let recipient = String(value[value.index(after: left)...].dropLast())
        return isAddress(recipient) ? recipient : nil
    }

    static func decode(_ data: Data, charset: String) -> String {
        let lower = charset.lowercased()
        if lower.contains("8859-1") { return String(data: data, encoding: .isoLatin1) ?? "" }
        if lower.contains("1252") { return String(data: data, encoding: .windowsCP1252) ?? "" }
        if lower.contains("1256") {
            let code = CFStringConvertIANACharSetNameToEncoding("windows-1256" as CFString)
            if code != kCFStringEncodingInvalidId {
                let raw = CFStringConvertEncodingToNSStringEncoding(code)
                return String(data: data, encoding: String.Encoding(rawValue: raw)) ?? ""
            }
        }
        if lower.contains("utf-16") { return String(data: data, encoding: .utf16) ?? "" }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? ""
    }

    // Decode common RFC 2047 encoded words without rendering HTML.
    static func header(_ value: String) -> String {
        let raw = String(value.prefix(16_384))
            .replacingOccurrences(of: #"(\r?\n)[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\?=)[ \t]+(?==\?)"#, with: "", options: .regularExpression)
        let decoded = replace(raw, pattern: #"=\?([^?\s]{1,48})\?([bBqQ])\?([^?\r\n]{1,1024})\?="#) { parts in
            var data: Data?
            if parts[2].lowercased() == "b" { data = Data(base64Encoded: parts[3]) }
            else {
                let input = parts[3].replacingOccurrences(of: "_", with: " ")
                var bytes = Data()
                var i = input.startIndex
                while i < input.endIndex {
                    let remainder = input[i...]
                    if remainder.first == "=" {
                        guard remainder.prefix(3).count == 3,
                              let byte = UInt8(remainder.dropFirst().prefix(2), radix: 16) else { return parts[0] }
                        bytes.append(byte)
                        i = input.index(i, offsetBy: 3)
                    } else {
                        bytes.append(contentsOf: input[i].utf8)
                        i = input.index(after: i)
                    }
                }
                data = bytes
            }
            return data.map { decode($0, charset: parts[1]) } ?? parts[0]
        }
        return decoded.replacingOccurrences(of: #"[\p{Cc}\p{Zl}\p{Zp}\u202A-\u202E\u2066-\u2069]+"#,
                                             with: " ", options: .regularExpression)
    }

    private static func replace(_ text: String, pattern: String,
                                with replacement: @escaping ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let input = text as NSString
        var position = 0
        var result = ""
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: input.length)) { match, _, _ in
            guard let match else { return }
            result += input.substring(with: NSRange(location: position, length: match.range.location - position))
            result += replacement((0..<match.numberOfRanges).map { input.substring(with: match.range(at: $0)) })
            position = NSMaxRange(match.range)
        }
        return result + input.substring(from: position)
    }

    static func entities(_ text: String) -> String {
        let named = ["amp":"&","lt":"<","gt":">","quot":"\"","apos":"'","nbsp":" ","rsquo":"’",
                     "lsquo":"‘","laquo":"«","raquo":"»","hellip":"…","eacute":"é","egrave":"è",
                     "agrave":"à","ecirc":"ê","ccedil":"ç","ndash":"–","mdash":"—"]
        return replace(text, pattern: #"&([a-zA-Z]{2,12}|#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7});"#) { parts in
            let key = parts[1]
            if let value = named[key] { return value }
            guard key.hasPrefix("#") else { return parts[0] }
            let hex = key.lowercased().hasPrefix("#x")
            guard let n = UInt32(key.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                  n >= 32, let scalar = Unicode.Scalar(n) else { return " " }
            return String(scalar)
        }
    }

    static func plainHTML(_ html: String) -> String {
        var text = String(html.prefix(500_000))
        for (pattern, replacement) in [
            (#"(?is)<!--.*?-->|<(script|style|head|noscript)\b[^>]*>.*?</\1\s*>"#, ""),
            (#"(?i)</?(?:br|p|div|li|tr|hr|h[1-6]|blockquote)\b[^>]*>"#, "\n"),
            (#"<[^>]{0,4096}>"#, " "),
            (#"[ \t]+"#, " "),
            (#"\s*\n\s*"#, "\n")
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return entities(text)
    }

    private static func encodedSubject(_ subject: String) throws -> String {
        guard subject.utf8.count <= 16_384,
              subject.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        else { throw MailFailure.header }
        if subject.utf8.count <= 68 && subject.utf8.allSatisfy({ $0 < 127 }) && !subject.contains("=?") {
            return subject
        }
        // Keep each encoded word below 75 characters and split only at Unicode scalar boundaries.
        var chunk = Data()
        var words = [String]()
        func appendWord() {
            if !chunk.isEmpty { words.append("=?UTF-8?B?" + chunk.base64EncodedString() + "?=") }
            chunk.removeAll(keepingCapacity: true)
        }
        for scalar in subject.unicodeScalars {
            let bytes = String(scalar).utf8
            if chunk.count + bytes.count > 42 { appendWord() }
            chunk.append(contentsOf: bytes)
        }
        appendWord()
        return words.joined(separator: "\r\n ")
    }

    private static func identifiers(_ value: String) -> [String] {
        let text = String(value.prefix(32_768))
        let pattern = #"<[!-;=?-~]{1,440}@[!-;=?-~]{1,440}>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let input = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: input.length))
            .map { input.substring(with: $0.range) }
    }

    static func compose(from: String, to: String, subject: String, body: String,
                        original: MailReader.Envelope? = nil) throws -> Data {
        guard isAddress(from), isAddress(to) else { throw MailFailure.address }
        guard body.utf8.count <= 5_000_000, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw MailFailure.empty }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var headers = ["From: " + from, "To: " + to, "Date: " + date.string(from: Date()),
                       "Subject: " + (try encodedSubject(subject))]
        if let original {
            guard !original.threadId.isEmpty, let part = original.payload,
                  let id = part.header("Message-ID")?.trimmingCharacters(in: .whitespaces),
                  identifiers(id) == [id] else { throw MailFailure.thread }
            var references = identifiers(part.header("References") ?? part.header("In-Reply-To") ?? "")
            if references.last != id { references.append(id) }
            headers += ["In-Reply-To: " + id, "References: " + references.joined(separator: "\r\n ")]
        }
        headers += ["MIME-Version: 1.0", "Content-Type: text/plain; charset=UTF-8",
                    "Content-Transfer-Encoding: base64"]
        let clean = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        let encoded = Data(clean.utf8).base64EncodedString(options: [
            .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed
        ])
        return Data((headers.joined(separator: "\r\n") + "\r\n\r\n" + encoded + "\r\n").utf8)
    }
}
