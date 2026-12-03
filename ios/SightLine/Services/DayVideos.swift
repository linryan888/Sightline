//
//  DayVideos.swift
//  SightLine
//  For iOS: loads the day's full videos for the recap screen
//
//  The full videos uploaded on a day, so the recap screen can play each one
//  (not just the highlights). Read straight from Supabase as the signed-in
//  user, like SupabaseRecaps / SupabaseScores:
//
//    1. the day's `chunks` rows (one per upload), oldest first:
//
//       curl "$SUPABASE_URL/rest/v1/chunks?select=id,storage_path,created_at&date=eq.2026-12-02&order=created_at" \
//         -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $TOKEN"
//
//    2. a one-hour signed link to each video in the private `footage` bucket:
//
//       curl -X POST "$SUPABASE_URL/storage/v1/object/sign/footage/<storage_path>" \
//         -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $TOKEN" \
//         -H "Content-Type: application/json" -d '{"expiresIn": 3600}'
//
//  Needs the read rules in ios/README.md ("Moment ratings" for chunks and
//  "Deleting videos" for reading footage). Without them the list is empty
//  and the recap screen just shows the recap, as before.
//

import Foundation

/// One uploaded video, ready to play.
struct DayVideo: Identifiable, Hashable {
    let id: String
    /// e.g. "IMG_1478"
    let name: String
    let uploadedAt: Date?
    let url: URL
}

struct SupabaseVideos {
    let baseURL: URL
    /// The public (publishable / anon) key, the same one sign-in uses.
    let anonKey: String
    /// Returns the signed-in user's Supabase access token.
    let accessToken: () async throws -> String
    var session: URLSession = .shared

    /// The day's uploads, oldest first. Videos that can't be signed (e.g. a
    /// file that was removed) are left out.
    func videos(for date: Date) async throws -> [DayVideo] {
        let url = baseURL.appending(path: "rest/v1/chunks").appending(queryItems: [
            URLQueryItem(name: "select", value: "id,storage_path,created_at"),
            URLQueryItem(name: "date", value: "eq.\(UploadService.dayString(date))"),
            URLQueryItem(name: "order", value: "created_at"),
        ])
        let rows = try JSONDecoder().decode([Row].self, from: try await send(URLRequest(url: url)))

        // Sign them all at once, then put them back in upload order.
        let signed = await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, row) in rows.enumerated() {
                group.addTask { (index, try? await signedURL(for: row.storagePath)) }
            }
            var urls: [Int: URL] = [:]
            for await (index, url) in group { urls[index] = url }
            return urls
        }
        return rows.enumerated().compactMap { index, row in
            guard let url = signed[index] else { return nil }
            return DayVideo(id: row.id,
                            name: ClipScores.name(fromStoragePath: row.storagePath),
                            uploadedAt: Self.timestamp(row.createdAt),
                            url: url)
        }
    }

    /// A link to the private video that works for an hour.
    private func signedURL(for storagePath: String) async throws -> URL {
        var request = URLRequest(url: baseURL.appending(path: "storage/v1/object/sign/footage/\(storagePath)"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["expiresIn": 3600])
        let response = try JSONDecoder().decode(SignResponse.self, from: try await send(request))
        guard let signed = response.signedURL ?? response.signedUrl else { throw URLError(.badServerResponse) }
        // Storage answers with a path relative to <SUPABASE_URL>/storage/v1.
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/storage/v1" + signed) else { throw URLError(.badURL) }
        return url
    }

    /// Adds the two headers Supabase needs and sends.
    private func send(_ request: URLRequest) async throws -> Data {
        var request = request
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        try APIError.check(response, data: data)
        return data
    }

    /// Supabase sends "2026-12-02T09:50:15.123456+00:00".
    private static func timestamp(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    private struct Row: Decodable {
        let id: String
        let storagePath: String
        let createdAt: String

        enum CodingKeys: String, CodingKey {
            case id
            case storagePath = "storage_path"
            case createdAt = "created_at"
        }
    }

    /// Storage has spelled this both ways over the years.
    private struct SignResponse: Decodable {
        let signedURL: String?
        let signedUrl: String?
    }
}

extension SupabaseVideos {
    /// SUPABASE_URL and the public key from Secrets.xcconfig + the signed-in
    /// user's token. Nil if either setting is missing.
    static func live() -> SupabaseVideos? {
        guard let url = try? AppConfig.supabaseURL, let key = try? AppConfig.supabaseAnonKey else { return nil }
        return SupabaseVideos(baseURL: url, anonKey: key, accessToken: { try await AuthSession.shared.accessToken() })
    }
}
