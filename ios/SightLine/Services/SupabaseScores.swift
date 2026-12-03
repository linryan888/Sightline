//
//  SupabaseScores.swift
//  SightLine
//  For iOS: reads ML ratings straight from Supabase
//
//  Reads the day's ML ratings straight from Supabase, as the signed-in user.
//  The deployed backend doesn't send each moment's score (and on Render it
//  doesn't have GET /chunks/{id} at all), but ml/scoring_worker saves every
//  score in the `windows` table, so the app can read them from there.
//
//  One request: the day's clips (`chunks` rows) with their windows inside,
//  the same as this curl:
//
//    curl "$SUPABASE_URL/rest/v1/chunks?select=id,status,created_at,storage_path,windows(start_seconds,end_seconds,score)&date=eq.2026-12-02&order=created_at" \
//      -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $TOKEN"
//
//  Supabase only allows this with the two read-only rules in ios/README.md
//  ("Moment ratings"). Without them the day looks empty, and ScoresService
//  falls back to the backend (counts only).
//

import Foundation

struct SupabaseScores {
    let baseURL: URL
    /// The public (publishable / anon) key, the same one sign-in uses.
    let anonKey: String
    /// Returns the signed-in user's Supabase access token.
    let accessToken: () async throws -> String
    var session: URLSession = .shared

    /// The day's clips (oldest upload first), each with its rated moments.
    func scores(for date: Date) async throws -> DayScores {
        let url = baseURL.appending(path: "rest/v1/chunks").appending(queryItems: [
            URLQueryItem(name: "select", value: "id,status,created_at,storage_path,windows(start_seconds,end_seconds,score)"),
            URLQueryItem(name: "date", value: "eq.\(UploadService.dayString(date))"),
            URLQueryItem(name: "order", value: "created_at"),
        ])
        var request = URLRequest(url: url)
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        try APIError.check(response, data: data)
        let rows = try JSONDecoder().decode([ChunkRow].self, from: data)

        let clips = rows.enumerated().map { index, row in
            let name = ClipScores.name(fromStoragePath: row.storagePath)
            let moments = row.windows
                .sorted { $0.startSeconds < $1.startSeconds }
                .map { Moment(clipID: row.id, clipNumber: index + 1,
                              start: $0.startSeconds, end: $0.endSeconds, score: $0.score,
                              clipName: name) }
            return ClipScores(
                id: row.id,
                number: index + 1,
                status: row.status,
                hasCounts: true,
                totalWindows: moments.count,
                scoredWindows: moments.filter { $0.score != nil }.count,
                moments: moments,
                name: name,
                uploadedAt: Self.timestamp(row.createdAt))
        }
        return DayScores(clips: clips)
    }

    /// Supabase sends "2026-12-02T09:50:15.123456+00:00".
    private static func timestamp(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    private struct ChunkRow: Decodable {
        let id: String
        let status: String
        let createdAt: String
        let storagePath: String
        let windows: [Window]

        enum CodingKeys: String, CodingKey {
            case id, status, windows
            case createdAt = "created_at"
            case storagePath = "storage_path"
        }

        struct Window: Decodable {
            let startSeconds: Double
            let endSeconds: Double
            /// Null until the scoring worker has run.
            let score: Double?

            enum CodingKeys: String, CodingKey {
                case startSeconds = "start_seconds"
                case endSeconds = "end_seconds"
                case score
            }
        }
    }
}

extension SupabaseScores {
    /// SUPABASE_URL and the public key from Secrets.xcconfig + the signed-in
    /// user's token. Nil if either setting is missing.
    static func live() -> SupabaseScores? {
        guard let url = try? AppConfig.supabaseURL, let key = try? AppConfig.supabaseAnonKey else { return nil }
        return SupabaseScores(baseURL: url, anonKey: key, accessToken: { try await AuthSession.shared.accessToken() })
    }
}
