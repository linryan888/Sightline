//
//  RecapService.swift
//  SightLine
//  For iOS: loads a day's recap
//
//  Fetches a day's recap from the backend's GET /recaps (SIG-76). The
//  response has a signed URL for the recap mp4 that's good for one hour.
//
//  It's the same request as this curl:
//
//    curl "$API_BASE_URL/recaps?date=2026-11-23" \
//      -H "Authorization: Bearer $TOKEN"
//
//  200 -> {"date": "2026-11-23", "url": "https://...", "created_at": "..."}
//  404 -> {"detail": "No recap available for 2026-11-23 yet"}
//

import Foundation

struct RecapService {
    let api: APIClient
    /// Returns a Supabase access token for the signed-in user.
    let accessToken: () async throws -> String
    /// Used when the deployed backend is too old to have /recaps (SIG-76):
    /// reads the recap straight from Supabase instead. Nil turns that off.
    var fallback: SupabaseRecaps? = nil

    /// The recap for `date` (sent as YYYY-MM-DD in the phone's time zone),
    /// or nil if the backend hasn't made one for that day yet.
    func recap(for date: Date) async throws -> Recap? {
        let token = try await accessToken()

        let url = api.url(for: "recaps")
            .appending(queryItems: [URLQueryItem(name: "date", value: UploadService.dayString(date))])
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // The deployed backend can take ~a minute to wake up after idling.
        request.timeoutInterval = 120

        let (data, response) = try await api.session.data(for: request)

        if (response as? HTTPURLResponse)?.statusCode == 404 {
            // FastAPI answers {"detail": "Not Found"} when the route itself
            // doesn't exist, i.e. the backend is older than SIG-76.
            if Self.isMissingRoute(data) {
                if let fallback { return try await fallback.recap(for: date) }
                throw RecapError.endpointNotDeployed
            }
            return nil  // "No recap available for <date> yet"
        }
        try APIError.check(response, data: data)
        return try JSONDecoder().decode(Recap.self, from: data)
    }

    /// Days in the month containing `date` that have a recap, as "YYYY-MM-DD"
    /// strings (GET /recaps/days?month=YYYY-MM). Used for the dots in the day
    /// strip, so a backend without the endpoint just gives no dots.
    func recapDays(inMonthOf date: Date) async throws -> Set<String> {
        let token = try await accessToken()

        let month = String(UploadService.dayString(date).prefix(7))  // "2026-11"
        let url = api.url(for: "recaps/days")
            .appending(queryItems: [URLQueryItem(name: "month", value: month)])
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 120

        let (data, response) = try await api.session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            if Self.isMissingRoute(data), let fallback { return try await fallback.recapDays(inMonthOf: date) }
            return []
        }
        try APIError.check(response, data: data)
        return Set(try JSONDecoder().decode(RecapDays.self, from: data).dates)
    }

    /// Where the day's footage is in the ML pipeline
    /// (GET /pipeline/status?date=YYYY-MM-DD, SIG-75). Nil if the backend
    /// doesn't have the endpoint yet, so callers just show less detail.
    func pipelineStatus(for date: Date) async throws -> PipelineStatus? {
        // For iOS: Supabase first (more accurate: it can tell scored clips apart)
        if let fallback, let status = try? await fallback.pipelineStatus(for: date), status.total > 0 {
            return status
        }
        let token = try await accessToken()

        let url = api.url(for: "pipeline/status")
            .appending(queryItems: [URLQueryItem(name: "date", value: UploadService.dayString(date))])
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 120

        let (data, response) = try await api.session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 { return nil }
        try APIError.check(response, data: data)
        return try JSONDecoder().decode(PipelineStatus.self, from: data)
    }

    private static func isMissingRoute(_ data: Data) -> Bool {
        let body = try? JSONDecoder().decode([String: String].self, from: data)
        return body?["detail"] == "Not Found"
    }
}

/// GET /recaps response.
struct Recap: Decodable {
    /// "2026-11-23"
    let date: String
    /// Signed Supabase Storage URL for the mp4. Expires after an hour.
    let url: URL
    /// When the recap was made, as the backend's ISO 8601 string.
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case date
        case url
        case createdAt = "created_at"
    }

    /// `createdAt` as a Date, to the second. The fractional seconds are
    /// dropped first because the backend sends 6 digits, which
    /// ISO8601DateFormatter doesn't reliably parse.
    var createdDate: Date? {
        ISO8601DateFormatter().date(from: createdAt.replacing(/\.\d+/, with: ""))
    }
}

/// GET /recaps/days response: {"dates": ["2026-11-27", "2026-11-28"]}
struct RecapDays: Decodable {
    let dates: [String]
}

/// GET /pipeline/status response: how many of the day's uploaded chunks are
/// at each step of the ML pipeline.
///
///   {"date": "2026-12-01",
///    "counts": {"uploaded": 0, "split": 2, "split_failed": 0, "scored": 1, "recap_ready": 0}}
///
/// The steps (backend/README.md, ml/recap/README.md):
///   uploaded     the backend saved the video
///   split        the backend cut it into 5-second windows
///   scored       ml/scoring_worker rated every window (CLIP, YOLO people
///                tracking, speech, sharpness)
///   recap_ready  ml/recap/run_day.py stitched the best windows into the
///                day's 60-second recap
struct PipelineStatus: Decodable, Equatable {
    let date: String
    let counts: [String: Int]

    /// The pipeline's steps, in order.
    enum Step: Int, CaseIterable, Comparable {
        case uploaded = 1, split, scored, recapReady

        /// The `chunks.status` value for this step.
        var key: String {
            switch self {
            case .uploaded: return "uploaded"
            case .split: return "split"
            case .scored: return "scored"
            case .recapReady: return "recap_ready"
            }
        }

        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }

    func count(_ step: Step) -> Int { counts[step.key] ?? 0 }

    /// Chunks the backend couldn't split; they never reach the recap.
    var failed: Int { counts["split_failed"] ?? 0 }

    /// Chunks still moving through the pipeline (failed ones left out).
    var active: Int { Step.allCases.reduce(0) { $0 + count($1) } }

    /// Everything uploaded that day, failed chunks included.
    var total: Int { active + failed }

    /// The step every active chunk has reached, i.e. the slowest chunk's
    /// step. Nil if there are no active chunks.
    var reached: Step? {
        Step.allCases.first { count($0) > 0 }
    }
}

enum RecapError: LocalizedError {
    case endpointNotDeployed

    var errorDescription: String? {
        switch self {
        case .endpointNotDeployed:
            return "Recaps can't be loaded from the server right now."
        }
    }
}

extension RecapService {
    /// Our backend + the signed-in user's token (AuthSession refreshes it).
    static func live() throws -> RecapService {
        RecapService(api: try APIClient.live(),
                     accessToken: { try await AuthSession.shared.accessToken() },
                     fallback: SupabaseRecaps.live())
    }
}
