//
//  UploadButton.swift
//  SightLine
//
//  For iOS: available in release builds now, not only debug
//
//  A button that uploads one video to the backend and shows "Uploaded" or
//  the error underneath, so failures are never silent. Used for videos from
//  Photos (PhotoUploadButton), saved glasses recordings (CaptureDetailView),
//  and in debug builds the bundled test clip and the Files picker. Videos are
//  converted to a small .mp4 first (VideoTranscoder), since storage refuses
//  big .mov files. Developer hints (chunk IDs, Supabase settings) only show
//  in debug builds. Videos over 60 seconds open a trim screen first
//  (VideoTrimmer) to pick which 60 seconds to upload.
//

import SwiftUI

struct UploadButton: View {
    let title: String
    /// nil shows an error when tapped (e.g. the test clip isn't in the bundle).
    let fileURL: URL?
    /// The day the footage belongs to.
    let date: Date

    private enum Status {
        case idle
        // For iOS: converting the video before upload
        case preparing
        case uploading
        case uploaded(String)
        case failed(String)
    }

    @State private var status: Status = .idle
    // For iOS: videos over 60 s are trimmed to 60 s first (VideoTrimmer)
    /// The video's length, once read.
    @State private var seconds: Double?
    @State private var isTrimming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if isTooLong {
                    isTrimming = true
                } else {
                    Task { await upload(fileURL) }
                }
            } label: {
                if isUploading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(isPreparing ? "Preparing video…" : "Uploading…")
                    }
                } else {
                    Label(title, systemImage: "icloud.and.arrow.up")
                }
            }
            .disabled(isUploading)

            switch status {
            case .idle:
                if isTooLong, let seconds {
                    Label("This video is \(VideoLength.text(seconds)) long. You'll pick which 60 seconds to upload.",
                          systemImage: "scissors")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .preparing, .uploading:
                EmptyView()
            case .uploaded(let message):
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .task(id: fileURL) {
            seconds = nil
            guard let fileURL else { return }
            // For iOS: wake the backend now, so it's up by the time the
            // video is converted and sent (see UploadService.backendCheck).
            UploadService.wakeBackend()
            seconds = await VideoLength.seconds(of: fileURL)
        }
        .fullScreenCover(isPresented: $isTrimming) {
            if let fileURL, let seconds {
                VideoTrimmer(source: fileURL, duration: seconds) { start in
                    isTrimming = false
                    if let start { Task { await upload(fileURL, from: start) } }
                }
            }
        }
    }

    private var isTooLong: Bool {
        (seconds ?? 0) > VideoLength.maxSeconds + 0.5
    }

    private var isUploading: Bool {
        switch status {
        case .preparing, .uploading: return true
        default: return false
        }
    }

    private var isPreparing: Bool {
        if case .preparing = status { return true }
        return false
    }

    /// `start`: where the 60 seconds picked in VideoTrimmer begin (0 for
    /// short videos).
    private func upload(_ fileURL: URL?, from start: Double = 0) async {
        guard let fileURL else {
            status = .failed("No video file to upload. For the test clip, add test-clip.mp4 to SightLine/Resources.")
            return
        }
        status = .preparing
        do {
            // For iOS: convert to a small .mp4 first
            let prepared = try await VideoTranscoder.prepareForUpload(
                fileURL, from: start, maxSeconds: VideoLength.maxSeconds)
            defer { VideoTranscoder.cleanUp(prepared) }
            status = .uploading
            let chunk = try await UploadService.live().uploadChunk(fileURL: prepared.url, date: date)
            #if DEBUG
            if let chunk {
                status = .uploaded("Uploaded. Chunk \(chunk.id), status: \(chunk.status ?? "unknown")")
                return
            }
            #endif
            _ = chunk
            status = .uploaded("Uploaded. It'll show up in your recap in a few minutes.")
        } catch let error as URLError where error.code == .timedOut {
            // For iOS: timeout + server error messages
            // The server may have finished after we stopped waiting, and
            // uploading again makes a second copy (backend/README.md).
            #if DEBUG
            status = .failed("The server took too long to answer. The upload may still have gone through: check the chunks table in Supabase before trying again.")
            #else
            status = .failed("The server took too long to answer. Your video may still have been saved, so check the day's videos in a few minutes before trying again.")
            #endif
        } catch APIError.badStatus(let code, let message) where (502...504).contains(code) {
            // Videos are already converted to a small .mp4, so a storage
            // refusal now points at the bucket's settings, not the file.
            #if DEBUG
            let hint = message.contains("storage")
                ? "Check the footage bucket's allowed file types and size limit in Supabase (Storage → footage → Edit bucket)."
                : "Wait a minute and try again."
            status = .failed("Upload failed (\(code)). \(message) \(hint)")
            #else
            _ = message
            status = .failed("The upload didn't go through because the server had a problem. Wait a minute and try again.")
            #endif
        } catch {
            status = .failed(error.localizedDescription)
        }
    }
}
