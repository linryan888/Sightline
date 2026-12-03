//
//  BestMomentsReel.swift
//  SightLine
//  For iOS: a best-moments recap made on the phone
//
//  Plays the day's best moments back to back, right in the app, as soon
//  as the day's moments are rated. It doesn't wait for the recap file from
//  the ML pipeline (ml/recap), so a day has something to watch before
//  that's made, or while it's being re-made.
//
//  It uses the same moments the recap would (DayScores.recapPicks: the top
//  scores, at most 12, at least 20 seconds apart within a video), in the
//  order they happened. Nothing is downloaded or uploaded up front:
//  AVFoundation streams just those parts of the full videos, joined into
//  one video with one timeline (or one after the other, if joining fails).
//

import AVFoundation

enum BestMomentsReel {
    struct Segment: Hashable {
        let url: URL
        let start: Double
        let end: Double
    }

    /// The picked moments as parts of the day's videos, in the order they
    /// happened (videos oldest first, then by time within each video).
    static func segments(scores: DayScores?, videos: [DayVideo]) -> [Segment] {
        guard let scores else { return [] }
        let picks = scores.recapPicks
        let order = Dictionary(videos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let urls = Dictionary(videos.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        return scores.ranked
            .filter { picks.contains($0.id) && urls[$0.clipID] != nil && $0.end > $0.start }
            .sorted { (order[$0.clipID] ?? 0, $0.start) < (order[$1.clipID] ?? 0, $1.start) }
            .map { Segment(url: urls[$0.clipID]!, start: $0.start, end: $0.end) }
    }

    /// A moment ready to play: its video, and where to start and stop.
    struct Clip {
        let asset: AVURLAsset
        let start: CMTime
        let end: CMTime
    }

    /// Checks each segment can be read and keeps it inside its video's
    /// length. Each clip plays straight from the original video (no edited
    /// copy is made), so portrait and landscape moments each show the right
    /// way up at their own shape.
    static func makeClips(_ segments: [Segment]) async throws -> [Clip] {
        var clips: [Clip] = []
        var assets: [URL: AVURLAsset] = [:]
        for segment in segments {
            try Task.checkCancellation()
            let asset = assets[segment.url] ?? AVURLAsset(url: segment.url)
            assets[segment.url] = asset
            guard try await !asset.loadTracks(withMediaType: .video).isEmpty else { continue }
            let length = try await asset.load(.duration).seconds
            let start = min(segment.start, length)
            let end = min(segment.end, length)
            guard end - start > 0.2 else { continue }  // past the end of a shorter-than-expected video
            clips.append(Clip(asset: asset,
                              start: CMTime(seconds: start, preferredTimescale: 600),
                              end: CMTime(seconds: end, preferredTimescale: 600)))
        }
        guard !clips.isEmpty else { throw ReelError.empty }
        return clips
    }

    /// Puts the clips in `player`'s queue (replacing what was there), to
    /// play in a row from the first. The backup for when the combined video
    /// (`combine`) can't be made or played. Each item starts at its moment and
    /// stops at the moment's end, then the next one starts.
    static func load(_ clips: [Clip], into player: AVQueuePlayer) {
        player.removeAllItems()
        for clip in clips {
            let item = AVPlayerItem(asset: clip.asset)
            item.forwardPlaybackEndTime = clip.end
            item.seek(to: clip.start, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            player.insert(item, after: nil)
        }
    }

    // For iOS: one combined video

    /// The whole reel as one video with one timeline.
    struct Combined {
        let asset: AVComposition
        /// Only when portrait and landscape are mixed.
        let videoComposition: AVVideoComposition?

        /// A fresh item to play it (an item can only be in one player once).
        func makeItem() -> AVPlayerItem {
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = videoComposition
            return item
        }
    }

    /// Joins the clips into one video.
    ///
    /// When every video has the same rotation and (nearly) the same shape,
    /// the usual case, the parts go one after another on a single track,
    /// which plays anywhere.
    ///
    /// When portrait and landscape are mixed, each video gets its own track
    /// and each part is turned upright and fitted into one frame (portrait if
    /// most parts are), with black bars where the shape differs. That needs
    /// a video composition, which phones play but the Simulator doesn't; the
    /// pager then plays the moments one by one instead.
    static func combine(_ clips: [Clip]) async throws -> Combined {
        struct Source {
            let video: AVAssetTrack
            let audio: AVAssetTrack?
            let size: CGSize
            let transform: CGAffineTransform
        }
        var sources: [URL: Source] = [:]
        for clip in clips where sources[clip.asset.url] == nil {
            try Task.checkCancellation()
            guard let video = try await clip.asset.loadTracks(withMediaType: .video).first else { continue }
            let (size, transform) = try await video.load(.naturalSize, .preferredTransform)
            let audio = try await clip.asset.loadTracks(withMediaType: .audio).first
            sources[clip.asset.url] = Source(video: video, audio: audio, size: size, transform: transform)
        }
        guard let first = sources.values.first else { throw ReelError.empty }
        // Same rotation and nearly the same shape (e.g. 716x960 and 724x960,
        // which edited or trimmed videos often differ by) count as the same.
        let firstAspect = first.size.width / max(first.size.height, 1)
        let sameShape = sources.values.allSatisfy {
            $0.transform == first.transform && abs($0.size.width / max($0.size.height, 1) - firstAspect) <= firstAspect * 0.03
        }

        let composition = AVMutableComposition()
        guard let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ReelError.empty
        }
        var tracks: [String: AVMutableCompositionTrack] = [:]
        var parts: [(range: CMTimeRange, track: AVMutableCompositionTrack, source: Source)] = []
        var cursor = CMTime.zero
        for clip in clips {
            guard let source = sources[clip.asset.url] else { continue }
            // Same shape: one shared track. Mixed: one track per video.
            let key = sameShape ? "shared" : clip.asset.url.absoluteString
            if tracks[key] == nil {
                guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                track.preferredTransform = source.transform
                tracks[key] = track
            }
            guard let track = tracks[key] else { continue }
            let range = CMTimeRange(start: clip.start, end: clip.end)
            try track.insertTimeRange(range, of: source.video, at: cursor)
            let hasSound = source.audio.map { (try? audio.insertTimeRange(range, of: $0, at: cursor)) != nil } ?? false
            if !hasSound { audio.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: range.duration)) }
            parts.append((CMTimeRange(start: cursor, duration: range.duration), track, source))
            cursor = cursor + range.duration
        }
        guard !parts.isEmpty else { throw ReelError.empty }
        if sameShape { return Combined(asset: composition, videoComposition: nil) }

        let portraitCount = parts.filter {
            let shown = orientedSize($0.source.size, $0.source.transform)
            return shown.height > shown.width
        }.count
        let renderSize = portraitCount * 2 >= parts.count ? CGSize(width: 720, height: 1280) : CGSize(width: 1280, height: 720)

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = parts.map { part in
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: part.track)
            layer.setTransform(fit(part.source.size, part.source.transform, into: renderSize), at: part.range.start)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = part.range
            instruction.layerInstructions = [layer]
            return instruction
        }
        return Combined(asset: composition, videoComposition: videoComposition)
    }

    /// The size the video shows at once its rotation is applied.
    private static func orientedSize(_ size: CGSize, _ transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    /// Turns the video upright, scales it to fit `renderSize`, and centers it.
    private static func fit(_ size: CGSize, _ transform: CGAffineTransform, into renderSize: CGSize) -> CGAffineTransform {
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        let upright = transform.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        let scale = min(renderSize.width / rect.width, renderSize.height / rect.height)
        let x = (renderSize.width - rect.width * scale) / 2
        let y = (renderSize.height - rect.height * scale) / 2
        return upright
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: x, y: y))
    }

    enum ReelError: LocalizedError {
        case empty
        var errorDescription: String? { "None of the best moments could be read from the videos." }
    }
}
