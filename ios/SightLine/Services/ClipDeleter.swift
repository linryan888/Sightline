//
//  ClipDeleter.swift
//  SightLine
//  For iOS: deletes an uploaded video
//
//  Deletes one uploaded video (a `chunks` row) for the signed-in user, e.g. a
//  duplicate upload. The backend has no delete endpoint, so this goes straight
//  to Supabase in two steps:
//
//    1. The `delete_my_clip` database function (SQL in ios/README.md,
//       "Deleting videos"). In one go it checks the clip is the user's, removes
//       its rated moments (`windows`), the clip row, and the day's `recaps`
//       row, and returns the video's path in Storage. Removing the recap row
//       makes `ml/recap/run_day.py --loop` re-make the day's recap without it.
//
//         curl -X POST "$SUPABASE_URL/rest/v1/rpc/delete_my_clip" \
//           -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $TOKEN" \
//           -H "Content-Type: application/json" -d '{"clip_id": "<chunk id>"}'
//
//    2. Deletes the video file from the private `footage` bucket.
//
//         curl -X DELETE "$SUPABASE_URL/storage/v1/object/footage/<storage_path>" \
//           -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $TOKEN"
//

import Foundation

struct ClipDeleter {
    let baseURL: URL
    /// The public (publishable / anon) key, the same one sign-in uses.
    let anonKey: String
    /// Returns the signed-in user's Supabase access token.
    let accessToken: () async throws -> String
    var session: URLSession = .shared

    enum DeleteError: LocalizedError {
        case notSetUp

        var errorDescription: String? {
            "Deleting isn't set up in Supabase yet. Run the SQL in ios/README.md, section \"Deleting videos\"."
        }
    }

    /// Deletes the clip, its ratings and its video file. Returns false if the
    /// clip is gone but its file couldn't be removed from Storage (harmless,
    /// it just takes up space).
    @discardableResult
    func delete(clipID: String) async throws -> Bool {
        var call = URLRequest(url: baseURL.appending(path: "rest/v1/rpc/delete_my_clip"))
        call.httpMethod = "POST"
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.httpBody = try JSONEncoder().encode(["clip_id": clipID])
        let storagePath: String
        do {
            storagePath = try JSONDecoder().decode(String.self, from: try await send(call))
        } catch APIError.badStatus(404, _) {
            throw DeleteError.notSetUp  // the function doesn't exist yet
        }

        var removeFile = URLRequest(url: baseURL.appending(path: "storage/v1/object/footage/\(storagePath)"))
        removeFile.httpMethod = "DELETE"
        return (try? await send(removeFile)) != nil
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
}

extension ClipDeleter {
    /// SUPABASE_URL and the public key from Secrets.xcconfig + the signed-in
    /// user's token. Nil if either setting is missing.
    static func live() -> ClipDeleter? {
        guard let url = try? AppConfig.supabaseURL, let key = try? AppConfig.supabaseAnonKey else { return nil }
        return ClipDeleter(baseURL: url, anonKey: key, accessToken: { try await AuthSession.shared.accessToken() })
    }
}
