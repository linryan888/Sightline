//
//  ScoresService.swift
//  SightLine
//  For iOS: loads the day's ML ratings
//
//  Fetches the ML ratings for a day's footage. Every uploaded clip (a
//  `chunks` row) is cut into short windows ("moments"), and
//  ml/scoring_worker gives each one a score from 0 to 1. The recap is
//  stitched from the highest-scoring moments (ml/recap/stitch.py).
//
//  Two requests, the same as these curls:
//
//    curl "$API_BASE_URL/chunks?date=2026-12-01" -H "Authorization: Bearer $TOKEN"
//    -> {"chunks": [{"id": "...", "status": "split", "created_at": "...", ...}]}
//
//    curl "$API_BASE_URL/chunks/<id>" -H "Authorization: Bearer $TOKEN"
//    -> {"chunk": {...}, "total_windows": 12, "scored_windows": 12,
//        "windows": [{"start_seconds": 0, "end_seconds": 5, "score": 0.82}, ...]}
//
//  NOTE: "windows" isn't in the backend yet. Today GET /chunks/{id} only
//  sends the two counts, so the app first reads the scores straight from
//  Supabase (SupabaseScores.swift) and only uses these requests if that
//  finds nothing (see the ios/README.md section "Moment ratings").
//

import Foundation

struct ScoresService {
    let api: APIClient
    /// Returns a Supabase access token for the signed-in user.
    let accessToken: () async throws -> String
    /// Reads the scores straight from Supabase (every moment's score). Used
    /// first; the backend is the fallback, and it only sends counts.
    var supabase: SupabaseScores? = nil

    /// All of the day's clips with their ratings, oldest upload first.
    func scores(for date: Date) async throws -> DayScores {
        // Empty from Supabase means no uploads that day, or the read-only
        // rules in ios/README.md aren't set up; then ask the backend instead.
        var supabaseProblem: String?
        if let supabase {
            do {
                let day = try await supabase.scores(for: date)
                if !day.clips.isEmpty { return day }
                supabaseProblem = "Supabase sent no clips for \(UploadService.dayString(date)). Check that both \"Moment ratings\" rules from ios/README.md exist (Supabase → Authentication → Policies)."
            } catch let error as DecodingError {
                supabaseProblem = "Supabase answered in an unexpected format: \(error)"
            } catch {
                supabaseProblem = "Supabase: \(error.localizedDescription)"
            }
        } else {
            supabaseProblem = "SUPABASE_URL or SUPABASE_ANON_KEY is missing from Secrets.xcconfig."
        }
        let chunks = try await get(
            ChunkList.self,
            api.url(for: "chunks")
                .appending(queryItems: [URLQueryItem(name: "date", value: UploadService.dayString(date))])
        ).chunks.sorted { $0.createdAt < $1.createdAt }

        // One request per clip, all at once.
        let details = try await withThrowingTaskGroup(of: (String, ChunkDetail?).self) { group in
            for chunk in chunks {
                group.addTask {
                    do {
                        return (chunk.id, try await get(ChunkDetail.self, api.url(for: "chunks/\(chunk.id)")))
                    } catch APIError.badStatus(404, "Not Found") {
                        // The deployed backend doesn't have GET /chunks/{id}
                        // yet, so there are no counts for this clip.
                        return (chunk.id, nil)
                    }
                }
            }
            var byID: [String: ChunkDetail] = [:]
            for try await (id, detail) in group { byID[id] = detail }
            return byID
        }

        let clips = chunks.enumerated().map { index, chunk in
            let detail = details[chunk.id]
            return ClipScores(
                id: chunk.id,
                number: index + 1,
                status: chunk.status,
                hasCounts: detail != nil,
                totalWindows: detail?.totalWindows ?? 0,
                scoredWindows: detail?.scoredWindows ?? 0,
                moments: detail?.windows.map { windows in
                    windows
                        .sorted { $0.startSeconds < $1.startSeconds }
                        .map { Moment(clipID: chunk.id, clipNumber: index + 1,
                                      start: $0.startSeconds, end: $0.endSeconds, score: $0.score) }
                })
        }
        var day = DayScores(clips: clips)
        day.problem = supabaseProblem
        return day
    }

    private func get<T: Decodable>(_ type: T.Type, _ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        // The deployed backend can take ~a minute to wake up after idling.
        request.timeoutInterval = 120
        let (data, response) = try await api.session.data(for: request)
        try APIError.check(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

extension ScoresService {
    /// Our backend + the signed-in user's token (AuthSession refreshes it).
    static func live() throws -> ScoresService {
        ScoresService(api: try APIClient.live(),
                      accessToken: { try await AuthSession.shared.accessToken() },
                      supabase: SupabaseScores.live())
    }
}

// MARK: - What the app shows

/// One rated window of footage.
struct Moment: Identifiable, Hashable {
    let clipID: String
    /// 1 for the day's first upload, 2 for the next, ...
    let clipNumber: Int
    let start: Double
    let end: Double
    /// 0–1 from the scoring worker; nil until it has run.
    let score: Double?
    // For iOS: lets Ratings say which video a moment is from
    /// e.g. "IMG_1478". Only known when the scores come from Supabase.
    var clipName: String? = nil

    var id: String { "\(clipID)-\(start)" }
}

/// One uploaded clip and its moments.
struct ClipScores: Identifiable {
    let id: String
    let number: Int
    let status: String
    /// False if the server couldn't say how many moments are rated.
    let hasCounts: Bool
    let totalWindows: Int
    let scoredWindows: Int
    /// Nil while the backend doesn't send the per-window list.
    let moments: [Moment]?
    /// The uploaded file's name without its extension, e.g. "IMG_1478".
    /// Only known when the scores come from Supabase.
    var name: String? = nil
    var uploadedAt: Date? = nil

    /// "…/<32 hex>_IMG_1478.mov" -> "IMG_1478"
    static func name(fromStoragePath path: String) -> String {
        var file = Substring(path.split(separator: "/").last ?? Substring(path))
        if let underscore = file.firstIndex(of: "_"), file.distance(from: file.startIndex, to: underscore) == 32 {
            file = file[file.index(after: underscore)...]
        }
        if let dot = file.lastIndex(of: "."), dot != file.startIndex { file = file[..<dot] }
        return String(file)
    }
}

struct DayScores {
    let clips: [ClipScores]
    /// Why the scores couldn't be read from Supabase, if they couldn't.
    var problem: String? = nil

    /// False if the server can't report any clip's rating counts yet.
    var hasCounts: Bool { clips.contains(where: \.hasCounts) }
    var totalWindows: Int { clips.reduce(0) { $0 + $1.totalWindows } }
    var scoredWindows: Int { clips.reduce(0) { $0 + $1.scoredWindows } }

    /// False until the backend sends each window's score.
    var hasMomentScores: Bool { clips.contains { $0.moments != nil } }

    /// Every rated moment, best first.
    var ranked: [Moment] {
        clips.flatMap { $0.moments ?? [] }
            .filter { $0.score != nil }
            .sorted { $0.score! > $1.score! }
    }

    var averageScore: Double? {
        let scores = ranked.compactMap(\.score)
        return scores.isEmpty ? nil : scores.reduce(0, +) / Double(scores.count)
    }

    /// The moments the recap uses, picked the same way as ml/recap/stitch.py:
    /// highest score first, at most 12, and none within 20 seconds of an
    /// already-picked moment from the same clip.
    var recapPicks: Set<String> {
        var picked: [Moment] = []
        for moment in ranked {
            guard picked.count < 12 else { break }
            let tooClose = picked.contains {
                $0.clipID == moment.clipID && abs($0.start - moment.start) < 20
            }
            if !tooClose { picked.append(moment) }
        }
        return Set(picked.map(\.id))
    }
}

// MARK: - Backend responses

private struct ChunkList: Decodable {
    let chunks: [Chunk]

    struct Chunk: Decodable {
        let id: String
        let status: String
        /// ISO 8601; sorting the strings sorts by time.
        let createdAt: String

        enum CodingKeys: String, CodingKey {
            case id, status
            case createdAt = "created_at"
        }
    }
}

private struct ChunkDetail: Decodable {
    let totalWindows: Int
    let scoredWindows: Int
    /// Not sent by the backend yet (see the note at the top).
    let windows: [Window]?

    enum CodingKeys: String, CodingKey {
        case totalWindows = "total_windows"
        case scoredWindows = "scored_windows"
        case windows
    }

    struct Window: Decodable {
        let startSeconds: Double
        let endSeconds: Double
        let score: Double?

        enum CodingKeys: String, CodingKey {
            case startSeconds = "start_seconds"
            case endSeconds = "end_seconds"
            case score
        }
    }
}
