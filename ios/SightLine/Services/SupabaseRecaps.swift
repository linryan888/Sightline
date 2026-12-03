//
//  SupabaseRecaps.swift
//  SightLine
//  For iOS: reads recaps straight from Supabase
//
//  Reads recaps straight from Supabase, for when the deployed backend is too
//  old to have GET /recaps (SIG-76). RecapService uses it only then.
//
//  It does what the backend's /recaps does, as the signed-in user:
//    1. finds the day's newest row in the `recaps` table, and
//    2. asks Storage for a one-hour signed link to that mp4 in the private
//       `recaps` bucket (ml/recap/upload.py saves it at <user_id>/<date>/recap.mp4).
//
//  The same requests as curl:
//
//    curl "$SUPABASE_URL/rest/v1/recaps?select=date,storage_path,created_at&date=eq.2026-12-02&order=created_at.desc&limit=1" \
//      -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $TOKEN"
//
//    curl -X POST "$SUPABASE_URL/storage/v1/object/sign/recaps/<storage_path>" \
//      -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $TOKEN" \
//      -H "Content-Type: application/json" -d '{"expiresIn": 3600}'
//
//  Supabase only allows this with the two read-only rules in ios/README.md
//  ("Recaps straight from Supabase"). Without them the table looks empty to
//  the app, so every day shows "No recap for this day yet".
//

import Foundation

struct SupabaseRecaps {
    let baseURL: URL
    /// The public (publishable / anon) key, the same one sign-in uses.
    let anonKey: String
    /// Returns the signed-in user's Supabase access token.
    let accessToken: () async throws -> String
    var session: URLSession = .shared

    /// The day's recap with a fresh signed link, or nil if there isn't one
    /// (or the rules aren't set up, which looks the same).
    func recap(for date: Date) async throws -> Recap? {
        let url = baseURL.appending(path: "rest/v1/recaps").appending(queryItems: [
            URLQueryItem(name: "select", value: "date,storage_path,created_at"),
            URLQueryItem(name: "date", value: "eq.\(UploadService.dayString(date))"),
            URLQueryItem(name: "order", value: "created_at.desc"),  // newest first, like the backend
            URLQueryItem(name: "limit", value: "1"),
        ])
        let rows = try await send(URLRequest(url: url), as: [RecapRow].self)
        guard let row = rows.first else { return nil }
        return Recap(date: row.date, url: try await signedURL(for: row.storagePath), createdAt: row.createdAt)
    }

    /// "YYYY-MM-DD" days in `date`'s month that have a recap (the strip's dots).
    func recapDays(inMonthOf date: Date) async throws -> Set<String> {
        let calendar = Calendar.current
        guard let month = calendar.dateInterval(of: .month, for: date),
              let lastDay = calendar.date(byAdding: .day, value: -1, to: month.end) else { return [] }
        let url = baseURL.appending(path: "rest/v1/recaps").appending(queryItems: [
            URLQueryItem(name: "select", value: "date"),
            URLQueryItem(name: "date", value: "gte.\(UploadService.dayString(month.start))"),
            URLQueryItem(name: "date", value: "lte.\(UploadService.dayString(lastDay))"),
        ])
        return Set(try await send(URLRequest(url: url), as: [DayRow].self).map(\.date))
    }

    // For iOS: recap progress without the backend's /pipeline/status
    /// Where the day's uploads are in the ML pipeline, worked out from the
    /// `chunks` rows and their windows' scores (needs the "Moment ratings"
    /// rules in ios/README.md). The scoring worker leaves a clip at "split",
    /// so a "split" clip whose moments all have scores counts as "scored".
    func pipelineStatus(for date: Date) async throws -> PipelineStatus {
        let url = baseURL.appending(path: "rest/v1/chunks").appending(queryItems: [
            URLQueryItem(name: "select", value: "status,windows(score)"),
            URLQueryItem(name: "date", value: "eq.\(UploadService.dayString(date))"),
        ])
        var counts: [String: Int] = [:]
        for row in try await send(URLRequest(url: url), as: [ChunkStatusRow].self) {
            var status = row.status
            if status == "split", !row.windows.isEmpty, row.windows.allSatisfy({ $0.score != nil }) {
                status = "scored"
            }
            counts[status, default: 0] += 1
        }
        return PipelineStatus(date: UploadService.dayString(date), counts: counts)
    }

    /// A link to the private mp4 that works for an hour, like the backend's.
    private func signedURL(for storagePath: String) async throws -> URL {
        var request = URLRequest(url: baseURL.appending(path: "storage/v1/object/sign/recaps/\(storagePath)"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["expiresIn": 3600])
        let response = try await send(request, as: SignResponse.self)
        guard let signed = response.signedURL ?? response.signedUrl else { throw URLError(.badServerResponse) }

        // Storage answers with a path like "/object/sign/recaps/...?token=...",
        // relative to <SUPABASE_URL>/storage/v1.
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/storage/v1" + signed) else { throw URLError(.badURL) }
        return url
    }

    /// Adds the two headers Supabase needs, sends, and decodes the JSON.
    private func send<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        var request = request
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        try APIError.check(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct RecapRow: Decodable {
        let date: String
        let storagePath: String
        let createdAt: String

        enum CodingKeys: String, CodingKey {
            case date
            case storagePath = "storage_path"
            case createdAt = "created_at"
        }
    }

    private struct ChunkStatusRow: Decodable {
        let status: String
        let windows: [Window]

        struct Window: Decodable {
            let score: Double?
        }
    }

    private struct DayRow: Decodable {
        let date: String
    }

    /// Storage has spelled this both ways over the years.
    private struct SignResponse: Decodable {
        let signedURL: String?
        let signedUrl: String?
    }
}

extension SupabaseRecaps {
    /// SUPABASE_URL and the public key from Secrets.xcconfig + the signed-in
    /// user's token. Nil if either setting is missing.
    static func live() -> SupabaseRecaps? {
        guard let url = try? AppConfig.supabaseURL, let key = try? AppConfig.supabaseAnonKey else { return nil }
        return SupabaseRecaps(baseURL: url, anonKey: key, accessToken: { try await AuthSession.shared.accessToken() })
    }
}
