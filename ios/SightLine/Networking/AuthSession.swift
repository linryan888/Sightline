//
//  AuthSession.swift
//  SightLine
//  For iOS: sign-in, sign-up and sign-out with Supabase
//
//  Who's signed in. Signs in (or up) with Supabase email + password, keeps the
//  session in the Keychain so the app stays signed in between launches, and
//  refreshes the access token before it expires (Supabase tokens last an hour).
//
//  The backend needs this token on every request (SIG-58), so UploadService
//  and RecapService get it from `AuthSession.shared.accessToken()`.
//
//  Same requests as these curls:
//
//    curl -X POST "$SUPABASE_URL/auth/v1/token?grant_type=password" \
//      -H "apikey: $SUPABASE_ANON_KEY" -H "Content-Type: application/json" \
//      -d '{"email": "...", "password": "..."}'
//
//    curl -X POST "$SUPABASE_URL/auth/v1/signup" \
//      -H "apikey: $SUPABASE_ANON_KEY" -H "Content-Type: application/json" \
//      -d '{"email": "...", "password": "..."}'
//
//    curl -X POST "$SUPABASE_URL/auth/v1/token?grant_type=refresh_token" \
//      -H "apikey: $SUPABASE_ANON_KEY" -H "Content-Type: application/json" \
//      -d '{"refresh_token": "..."}'
//

import Foundation
import Observation
import Security

@Observable
final class AuthSession {
    /// One session for the whole app; views also get it from the environment.
    static let shared = AuthSession()

    /// The signed-in user's email, or nil when signed out. Views watch this.
    private(set) var email: String?
    var isSignedIn: Bool { email != nil }

    @ObservationIgnored private var session: StoredSession?
    /// The refresh in progress, so two requests at once don't both refresh
    /// (Supabase refresh tokens only work once).
    @ObservationIgnored private var refreshTask: Task<StoredSession, Error>?

    private init() {
        session = Keychain.load()
        email = session?.email
    }

    // MARK: - Signing in and out

    func signIn(email: String, password: String) async throws {
        let fresh = try await Self.requestToken(
            grantType: "password",
            body: ["email": email.trimmingCharacters(in: .whitespaces), "password": password])
        save(fresh)
    }

    /// What happened after signing up.
    enum SignUpResult {
        /// The account is ready and the user is signed in.
        case signedIn
        /// Supabase emailed a confirmation link (Authentication → Sign In /
        /// Providers → "Confirm email" is on). Sign in after clicking it.
        case confirmEmail
    }

    /// Creates a Supabase account. If the project doesn't require email
    /// confirmation, Supabase answers with a session right away and the user
    /// is signed in; otherwise it only sends the confirmation email.
    func signUp(email: String, password: String) async throws -> SignUpResult {
        let cleanEmail = email.trimmingCharacters(in: .whitespaces)
        let data = try await Self.post("auth/v1/signup", body: ["email": cleanEmail, "password": password])
        if let token = try? JSONDecoder().decode(TokenResponse.self, from: data) {
            save(Self.session(from: token, fallbackEmail: cleanEmail))
            return .signedIn
        }
        return .confirmEmail
    }

    func signOut() {
        let token = session?.accessToken
        session = nil
        email = nil
        Keychain.delete()
        // Tell Supabase too, so the refresh token stops working. Best effort:
        // the app is already signed out either way.
        if let token {
            Task { try? await Self.logout(accessToken: token) }
        }
    }

    // MARK: - Token for API requests

    /// A valid access token, refreshed first if it's about to expire.
    func accessToken() async throws -> String {
        guard let session else { throw AuthError.notSignedIn }
        if session.expiresAt.timeIntervalSinceNow > 60 {
            return session.accessToken
        }
        return try await refresh().accessToken
    }

    private func refresh() async throws -> StoredSession {
        if let refreshTask { return try await refreshTask.value }
        guard let refreshToken = session?.refreshToken else { throw AuthError.notSignedIn }

        let task = Task {
            try await Self.requestToken(grantType: "refresh_token", body: ["refresh_token": refreshToken])
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            save(fresh)
            return fresh
        } catch APIError.badStatus(let code, _) where code == 400 || code == 401 {
            // The refresh token was revoked or expired: sign in again.
            signOut()
            throw AuthError.sessionExpired
        }
    }

    private func save(_ fresh: StoredSession) {
        session = fresh
        email = fresh.email
        Keychain.save(fresh)
    }

    // MARK: - Supabase Auth requests

    nonisolated private static func requestToken(grantType: String, body: [String: String]) async throws -> StoredSession {
        let data = try await post("auth/v1/token",
                                  query: [URLQueryItem(name: "grant_type", value: grantType)],
                                  body: body)
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        return session(from: token, fallbackEmail: body["email"] ?? "")
    }

    /// POSTs JSON to a Supabase Auth path and returns the response body.
    nonisolated private static func post(_ path: String, query: [URLQueryItem] = [],
                                         body: [String: String]) async throws -> Data {
        var url = try AppConfig.supabaseURL.appending(path: path)
        if !query.isEmpty { url = url.appending(queryItems: query) }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(try AppConfig.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        try APIError.check(response, data: data)
        return data
    }

    nonisolated private static func session(from token: TokenResponse, fallbackEmail: String) -> StoredSession {
        StoredSession(
            accessToken: token.accessToken,
            refreshToken: token.refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(token.expiresIn)),
            email: token.user.email ?? fallbackEmail)
    }

    nonisolated private static func logout(accessToken: String) async throws {
        var request = URLRequest(url: try AppConfig.supabaseURL.appending(path: "auth/v1/logout"))
        request.httpMethod = "POST"
        request.setValue(try AppConfig.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        _ = try await URLSession.shared.data(for: request)
    }
}

enum AuthError: LocalizedError {
    case notSignedIn
    case sessionExpired

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "You're signed out. Sign in and try again."
        case .sessionExpired: return "Your session expired. Sign in again."
        }
    }
}

/// What we keep in the Keychain between launches.
private struct StoredSession: Codable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    let email: String
}

/// The part of Supabase's token response we use.
private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let user: User

    struct User: Decodable {
        let email: String?
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case user
    }
}

/// Stores the session as one Keychain item (encrypted by iOS, kept out of
/// backups to other devices, readable once the phone has been unlocked).
private enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "SightLine.auth",
        kSecAttrAccount as String: "session",
    ]

    static func load() -> StoredSession? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }

    static func save(_ session: StoredSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        delete()
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
