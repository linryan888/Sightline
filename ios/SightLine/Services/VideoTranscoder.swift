//
//  VideoTranscoder.swift
//  SightLine
//  For iOS: shrinks videos to a small .mp4 before upload
//
//  Makes a video safe to upload: an HEVC (or H.264) .mp4 small enough for Supabase
//  Storage. iPhone .mov files were being refused ("Failed to upload video to
//  storage") because of their file type and size, so UploadButton runs every
//  video through here first.
//
//  - An .mp4 that's already small (2 Mbps or less, under the size limit, and
//    short enough when a length limit is given) is used as it is.
//  - Anything else is re-encoded: long side at most 1280 px, the bitrate
//    picked so the file lands under the limit, AAC audio. Orientation and
//    sound are kept; location and other hidden details aren't copied.
//  - For iOS: smaller uploads. Re-encoding uses HEVC (H.265) when the
//    device has an HEVC encoder (every iPhone since the iPhone 7), which
//    looks the same as H.264 at about half the size, so uploads take about
//    half as long. The backend and the ML read it with FFmpeg / OpenCV, and
//    the recap is re-encoded to H.264 when it's made. Otherwise: H.264.
//

import AVFoundation

nonisolated enum VideoTranscoder {
    /// Stays under Supabase's 50 MB per-file cap with room to spare.
    static let maxUploadBytes = 45_000_000
    /// .mp4 files at or under this many bits per second skip re-encoding.
    static let passThroughBitrate = 2_000_000

    struct Prepared: Sendable {
        let url: URL
        /// True if `url` is a converted copy that should be deleted after use.
        let isConverted: Bool
    }

    // For iOS: keep only part of a long video
    /// `start` + `maxSeconds`: keep only that part of the video, e.g. the 60
    /// seconds picked in VideoTrimmer. Without them the whole video is kept.
    static func prepareForUpload(_ source: URL, from start: Double = 0, maxSeconds: Double? = nil) async throws -> Prepared {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        let seconds = await VideoLength.seconds(of: source)
        var cut = start > 0
        if let maxSeconds, let seconds {
            cut = cut || seconds > maxSeconds + 0.5
        }
        // For iOS: smaller uploads. An .mp4 is only sent as it is if it's
        // already about as small as re-encoding would make it (2 Mbps or
        // less); a bigger one is worth a few seconds of converting.
        var alreadySmall = true
        if let seconds {
            let bitsPerSecond = Double(size) * 8 / max(seconds, 1)
            alreadySmall = bitsPerSecond <= Double(passThroughBitrate)
        }
        if source.pathExtension.lowercased() == "mp4", size <= maxUploadBytes, !cut, alreadySmall {
            return Prepared(url: source, isConverted: false)
        }

        // Keep the original name (the backend puts it in the storage path),
        // in a folder of its own so names never collide.
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder
            .appending(path: source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("mp4")

        do {
            try await transcode(source, to: output, start: start, maxSeconds: maxSeconds)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return Prepared(url: output, isConverted: true)
    }

    /// Deletes a converted copy (and its folder). Does nothing for originals.
    static func cleanUp(_ prepared: Prepared) {
        guard prepared.isConverted else { return }
        try? FileManager.default.removeItem(at: prepared.url.deletingLastPathComponent())
    }

    // MARK: - Re-encoding

    /// HEVC if this device can encode it in hardware, else H.264.
    static let videoCodec: AVVideoCodecType =
        AVAssetExportSession.allExportPresets().contains(AVAssetExportPresetHEVCHighestQuality) ? .hevc : .h264

    private static func transcode(_ source: URL, to output: URL, start: Double, maxSeconds: Double?) async throws {
        let asset = AVURLAsset(url: source)
        let fullDuration = try await asset.load(.duration).seconds
        let start = min(max(0, start), max(0, fullDuration - 1))
        let duration = min(fullDuration - start, maxSeconds ?? .infinity)
        let startTime = CMTime(seconds: start, preferredTimescale: 600)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw TranscodeError.noVideo
        }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let (naturalSize, transform) = try await videoTrack.load(.naturalSize, .preferredTransform)

        // Long side at most 1280 px; encoders want even dimensions.
        let scale = min(1, 1280 / max(naturalSize.width, naturalSize.height, 1))
        let width = Int((naturalSize.width * scale / 2).rounded()) * 2
        let height = Int((naturalSize.height * scale / 2).rounded()) * 2

        // Spend 90% of the size limit, up to 2.5 Mbps for H.264 or 1.4 Mbps
        // for HEVC (about the same picture). Very long videos can still end
        // up too big; the upload error says so then.
        let codec = Self.videoCodec
        let isHEVC = codec == .hevc
        let audioBitrate = 96_000
        let budget = Double(maxUploadBytes) * 8 * 0.9 / max(duration, 1) - Double(audioBitrate)
        let videoBitrate = Int(min(isHEVC ? 1_400_000 : 2_500_000, max(isHEVC ? 300_000 : 500_000, budget)))
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: videoBitrate,
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
        ]
        if !isHEVC { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }

        let reader = try AVAssetReader(asset: asset)
        if duration < fullDuration {  // only read the part being kept
            reader.timeRange = CMTimeRange(start: startTime, duration: CMTime(seconds: duration, preferredTimescale: 600))
        }
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(videoOut)
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compression,
        ])
        videoIn.transform = transform  // keeps portrait videos upright
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)

        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(videoOut, videoIn)]
        if let audioTrack {
            let audioOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
            ])
            reader.add(audioOut)
            let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44_100,
                AVEncoderBitRateKey: audioBitrate,
            ])
            audioIn.expectsMediaDataInRealTime = false
            writer.add(audioIn)
            pairs.append((audioOut, audioIn))
        }

        guard reader.startReading() else { throw reader.error ?? TranscodeError.failed }
        guard writer.startWriting() else { throw writer.error ?? TranscodeError.failed }
        writer.startSession(atSourceTime: startTime)  // the kept part starts at 0:00

        // Copy each track: read decoded samples, hand them to the encoder
        // whenever it's ready for more, until the track runs out.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for (index, (readerOutput, writerInput)) in pairs.enumerated() {
                group.enter()
                writerInput.requestMediaDataWhenReady(on: DispatchQueue(label: "VideoTranscoder.\(index)")) {
                    while writerInput.isReadyForMoreMediaData {
                        guard let sample = readerOutput.copyNextSampleBuffer(),
                              writerInput.append(sample) else {
                            writerInput.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }
            group.notify(queue: .global()) { done.resume() }
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? TranscodeError.failed
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? TranscodeError.failed }
    }
}

enum TranscodeError: LocalizedError {
    case noVideo
    case failed

    var errorDescription: String? {
        switch self {
        case .noVideo: return "That file has no video in it."
        case .failed: return "Couldn't convert the video for upload."
        }
    }
}
