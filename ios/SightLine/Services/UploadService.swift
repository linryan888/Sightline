//
//  UploadService.swift
//  SightLine
//
//  Sends a recorded video to the backend's POST /chunks/upload, which puts
//  the file in the Supabase `footage` bucket and adds a row to `chunks`.
//
//  It's the same request as this curl (see backend/README.md):
//
//    curl -X POST "$API_BASE_URL/chunks/upload" \
//      -H "Authorization: Bearer $TOKEN" \
//      -F "file=@clip.mp4;type=video/mp4" \
//      -F "date=2026-11-17"
//
//  or in Python:
//
//    requests.post(f"{base}/chunks/upload",
//                  headers={"Authorization": f"Bearer {token}"},
//                  files={"file": ("clip.mp4", f, "video/mp4")},
//                  data={"date": "2026-11-17"})
//
//  The backend takes the user from the token (SIG-58), so there is no
//  user_id field anymore.
//
//  For iOS: faster uploads. When the backend has POST /chunks/register, the
//  video goes straight to Supabase Storage instead (one trip, not phone ->
//  backend -> storage), and the backend only records it:
//
//    curl -X POST "$SUPABASE_URL/storage/v1/object/footage/<user id>/2026-11-17/<32 hex>_clip.mp4" \
//      -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $TOKEN" \
//      -H "Content-Type: video/mp4" --data-binary @clip.mp4
//    curl -X POST "$API_BASE_URL/chunks/register" \
//      -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
//      -d '{"storage_path": "<user id>/2026-11-17/<32 hex>_clip.mp4", "date": "2026-11-17"}'
//
//  That needs the "Users upload their own footage" rule from ios/README.md.
//  Without it, or while the deployed backend is older, uploads use
//  POST /chunks/upload as before.
//

import Foundation
import UniformTypeIdentifiers

struct UploadService {
    let api: APIClient
    /// Returns a Supabase access token for the signed-in user.
    let accessToken: () async throws -> String
    /// For iOS: where direct uploads go. Nil = always go through the backend.
    var storage: (url: URL, anonKey: String)? = nil

    /// Uploads one video. `date` is the day the footage belongs to (sent as
    /// YYYY-MM-DD in the phone's time zone). Returns the new `chunks` row if
    /// the response could be read.
    @discardableResult
    func uploadChunk(fileURL: URL, date: Date) async throws -> UploadedChunk? {
        // For iOS: straight to storage when possible
        if let storage, await Self.backendCheck(api).value {
            do {
                return try await uploadDirect(fileURL: fileURL, date: date, storage: storage)
            } catch DirectUploadError.storageRefused {
                // The storage rule isn't set up; send it the old way.
            }
        }
        return try await uploadThroughBackend(fileURL: fileURL, date: date)
    }

    /// The old way: the whole video goes to the backend, which puts it in
    /// storage (POST /chunks/upload).
    private func uploadThroughBackend(fileURL: URL, date: Date) async throws -> UploadedChunk? {
        let token = try await accessToken()
        let fileData = try Data(contentsOf: fileURL, options: .mappedIfSafe)

        // multipart/form-data: each field is a "part" separated by a boundary
        // string that can't appear in the content.
        let boundary = "SightLine-\(UUID().uuidString)"
        let form = MultipartForm(boundary: boundary)
            .field(name: "date", value: Self.dayString(date))
            .file(name: "file", fileName: fileURL.lastPathComponent,
                  mimeType: Self.mimeType(for: fileURL), data: fileData)

        var request = URLRequest(url: api.url(for: "chunks/upload"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        // For iOS: timeout raised from 120 s to 600 s
        // How long to wait with nothing happening. After the last byte is
        // sent, the server still copies the video to storage and splits it
        // before answering, and it can take ~a minute to wake up after
        // idling, so a big video needs several minutes.
        request.timeoutInterval = 600

        let responseData = try await api.upload(request, body: form.finish())
        return try? JSONDecoder().decode(UploadResponse.self, from: responseData).chunk.first
    }

    // For iOS: the direct upload (storage first, then POST /chunks/register)
    private func uploadDirect(fileURL: URL, date: Date, storage: (url: URL, anonKey: String)) async throws -> UploadedChunk? {
        let token = try await accessToken()
        let day = Self.dayString(date)
        // Same layout as the backend uses: <user id>/<date>/<32 hex>_<name>
        let name = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            + "_" + fileURL.lastPathComponent
        let path = "\(try Self.userID(fromToken: token))/\(day)/\(name)"

        // 1. The video, straight to the footage bucket.
        var put = URLRequest(url: storage.url.appending(path: "storage/v1/object/footage/\(path)"))
        put.httpMethod = "POST"
        put.setValue(storage.anonKey, forHTTPHeaderField: "apikey")
        put.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        put.setValue(Self.mimeType(for: fileURL), forHTTPHeaderField: "Content-Type")
        put.setValue("false", forHTTPHeaderField: "x-upsert")
        put.timeoutInterval = 600
        let (putData, putResponse) = try await api.session.upload(for: put, fromFile: fileURL)
        let putStatus = (putResponse as? HTTPURLResponse)?.statusCode ?? 0
        if [400, 401, 403].contains(putStatus) {
            // Storage says "Unauthorized" / "row-level security policy" when
            // the upload rule is missing.
            let text = String(decoding: putData.prefix(500), as: UTF8.self).lowercased()
            if text.contains("security") || text.contains("unauthorized") { throw DirectUploadError.storageRefused }
        }
        try APIError.check(putResponse, data: putData)

        // 2. Ask the backend to record it (and split it after answering).
        var register = URLRequest(url: api.url(for: "chunks/register"))
        register.httpMethod = "POST"
        register.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        register.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // It may still be waking up (see backendCheck).
        register.timeoutInterval = 120
        let body = try JSONEncoder().encode(["storage_path": path, "date": day])
        do {
            let data = try await api.upload(register, body: body)
            return try? JSONDecoder().decode(UploadResponse.self, from: data).chunk.first
        } catch let error as APIError {
            // The backend said no, so nothing points at the file: remove it.
            // (Not after a timeout: the backend may have recorded it anyway.)
            var delete = URLRequest(url: put.url!)
            delete.httpMethod = "DELETE"
            delete.setValue(storage.anonKey, forHTTPHeaderField: "apikey")
            delete.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            _ = try? await api.session.data(for: delete)
            throw error
        }
    }

    /// The signed-in user's ID: the "sub" field of the Supabase access token
    /// (a JWT: header.payload.signature, each part base64url).
    static func userID(fromToken token: String) throws -> String {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { throw DirectUploadError.badToken }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sub = json["sub"] as? String, !sub.isEmpty else { throw DirectUploadError.badToken }
        return sub
    }

    // MARK: - For iOS: checking (and waking) the backend

    private static var check: (task: Task<Bool, Never>, until: Date)?

    /// Whether the deployed backend has POST /chunks/register (read from its
    /// /openapi.json). Asking also wakes it up: Render puts it to sleep when
    /// nobody uses it, and waking takes about a minute. UploadButton calls
    /// this as soon as a video is picked, so the wake-up happens while the
    /// video is converted. The answer is reused for 10 minutes.
    @discardableResult
    static func backendCheck(_ api: APIClient) -> Task<Bool, Never> {
        if let check, Date() < check.until { return check.task }
        let task = Task {
            var request = URLRequest(url: api.url(for: "openapi.json"))
            request.timeoutInterval = 120
            guard let (data, response) = try? await api.session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
            return String(decoding: data, as: UTF8.self).contains("\"/chunks/register\"")
        }
        check = (task, Date().addingTimeInterval(600))
        return task
    }

    /// Starts backendCheck if the app is set up (see backendCheck).
    static func wakeBackend() {
        if let api = try? APIClient.live() { backendCheck(api) }
    }

    // For iOS: uploads work in release builds (not only debug)
    /// Our backend + the signed-in user's token (AuthSession refreshes it).
    static func live() throws -> UploadService {
        var service = UploadService(api: try APIClient.live(), accessToken: { try await AuthSession.shared.accessToken() })
        if let url = try? AppConfig.supabaseURL, let key = try? AppConfig.supabaseAnonKey {
            service.storage = (url, key)
        }
        return service
    }

    /// "2026-11-17" for the given moment, in the phone's time zone.
    /// (Plain .iso8601 would use UTC and give tomorrow's date in the evening.)
    static func dayString(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    /// video/mp4 for .mp4, video/quicktime for .mov (what the glasses recorder saves).
    static func mimeType(for fileURL: URL) -> String {
        UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}

// For iOS: why a direct upload didn't happen
enum DirectUploadError: LocalizedError {
    /// Storage refused the file (the upload rule isn't set up).
    case storageRefused
    case badToken

    var errorDescription: String? {
        switch self {
        case .storageRefused: return "Storage refused the upload."
        case .badToken: return "Your sign-in looks broken. Sign out and back in."
        }
    }
}

/// The part of the backend's response we use:
/// {"message": "...", "chunk": [{"id": "...", "storage_path": "...", "status": "split", ...}]}
struct UploadResponse: Decodable {
    let chunk: [UploadedChunk]
}

struct UploadedChunk: Decodable {
    let id: String
    let storagePath: String
    let status: String?

    enum CodingKeys: String, CodingKey {
        case id
        case storagePath = "storage_path"
        case status
    }
}

/// Builds a multipart/form-data body, one part at a time.
struct MultipartForm {
    let boundary: String
    private var body = Data()

    init(boundary: String) {
        self.boundary = boundary
    }

    /// A plain text field, like `-F "date=2026-11-17"`.
    func field(name: String, value: String) -> MultipartForm {
        var copy = self
        copy.append("--\(boundary)\r\n")
        copy.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        copy.append("\(value)\r\n")
        return copy
    }

    /// A file field, like `-F "file=@clip.mp4;type=video/mp4"`.
    func file(name: String, fileName: String, mimeType: String, data: Data) -> MultipartForm {
        var copy = self
        copy.append("--\(boundary)\r\n")
        copy.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\n")
        copy.append("Content-Type: \(mimeType)\r\n\r\n")
        copy.body.append(data)
        copy.append("\r\n")
        return copy
    }

    /// The finished body, with the closing boundary.
    func finish() -> Data {
        var copy = self
        copy.append("--\(boundary)--\r\n")
        return copy.body
    }

    private mutating func append(_ text: String) {
        body.append(Data(text.utf8))
    }
}
