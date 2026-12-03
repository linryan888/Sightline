//
//  VideoTrimmer.swift
//  SightLine
//  For iOS: pick which 60 seconds of a longer video to upload
//
//  A trim screen like the Photos app's: the video's frames in a strip with a
//  yellow 60-second box on top. Drag the box (or tap the strip) to choose
//  the part to upload; the player above loops that part. UploadButton opens
//  it for videos over 60 seconds, then VideoTranscoder cuts that part out
//  while it shrinks the video, so the video is only re-encoded once.
//

import AVFoundation
import AVKit
import Combine
import SwiftUI

nonisolated enum VideoLength {
    /// The longest video the app uploads.
    static let maxSeconds: Double = 60

    /// The video's length in seconds, or nil if it can't be read.
    static func seconds(of url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration), time.isNumeric else { return nil }
        return time.seconds
    }

    /// "2:35"
    static func text(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }
}

struct VideoTrimmer: View {
    let source: URL
    /// The whole video's length in seconds.
    let duration: Double
    /// Called once: with where the chosen 60 seconds start, or nil for Cancel.
    let onFinish: (Double?) -> Void

    @State private var player: AVPlayer
    @State private var start: Double = 0
    @State private var frames: [UIImage] = []
    /// Where the box started when the current drag began.
    @State private var dragOrigin: Double?

    private static let stripHeight: CGFloat = 56
    private static let frameCount = 10

    init(source: URL, duration: Double, onFinish: @escaping (Double?) -> Void) {
        self.source = source
        self.duration = duration
        self.onFinish = onFinish
        _player = State(initialValue: AVPlayer(url: source))
    }

    private var length: Double { min(VideoLength.maxSeconds, duration) }
    private var latestStart: Double { max(0, duration - length) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VideoPlayer(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .frame(maxHeight: .infinity)

                Text("\(VideoLength.text(start)) – \(VideoLength.text(start + length))")
                    .font(.headline.monospacedDigit())
                    .accessibilityLabel("Uploading \(VideoLength.text(start)) to \(VideoLength.text(start + length))")

                filmstrip

                Text("Drag the yellow box to choose which 60 seconds to upload. The rest of the video isn't uploaded.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .navigationTitle("Choose 60 Seconds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { finish(nil) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Upload") { finish(start) }
                        .bold()
                }
            }
        }
        .task { frames = await Self.frames(of: source, duration: duration, count: Self.frameCount) }
        .onAppear { player.play() }
        .onDisappear { player.pause() }
        // Loop the chosen part.
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
            guard dragOrigin == nil else { return }
            if player.currentTime().seconds >= start + length - 0.1 { seek(to: start, thenPlay: true) }
        }
    }

    private var filmstrip: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let boxX = width * start / duration
            let boxWidth = max(width * length / duration, 24)
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { index in
                        Image(uiImage: frames[index])
                            .resizable()
                            .scaledToFill()
                            .frame(width: width / CGFloat(frames.count), height: Self.stripHeight)
                            .clipped()
                    }
                }
                .frame(width: width, height: Self.stripHeight, alignment: .leading)
                .background(Color.secondary.opacity(0.25))

                // Dim what won't be uploaded.
                Color.black.opacity(0.55)
                    .frame(width: boxX)
                Color.black.opacity(0.55)
                    .frame(width: max(0, width - boxX - boxWidth))
                    .offset(x: boxX + boxWidth)

                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.yellow, lineWidth: 4)
                    .frame(width: boxWidth, height: Self.stripHeight)
                    .offset(x: boxX)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragOrigin == nil {
                            player.pause()
                            // Grabbing the box moves it; touching elsewhere
                            // centers it there first.
                            let onBox = (boxX...(boxX + boxWidth)).contains(value.startLocation.x)
                            dragOrigin = onBox ? start : clamp(value.startLocation.x / width * duration - length / 2)
                        }
                        let moved = value.translation.width / width * duration
                        start = clamp((dragOrigin ?? start) + moved)
                        seek(to: start, thenPlay: false)
                    }
                    .onEnded { _ in
                        dragOrigin = nil
                        seek(to: start, thenPlay: true)
                    }
            )
        }
        .frame(height: Self.stripHeight)
        .accessibilityElement()
        .accessibilityLabel("Part to upload")
        .accessibilityValue("Starts at \(VideoLength.text(start))")
        .accessibilityAdjustableAction { direction in
            start = clamp(start + (direction == .increment ? 5 : -5))
            seek(to: start, thenPlay: true)
        }
    }

    private func clamp(_ value: Double) -> Double {
        min(latestStart, max(0, value))
    }

    private func seek(to seconds: Double, thenPlay: Bool) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        if thenPlay { player.play() }
    }

    private func finish(_ result: Double?) {
        player.pause()
        onFinish(result)
    }

    /// `count` small frames spread evenly across the video, for the strip.
    nonisolated private static func frames(of url: URL, duration: Double, count: Int) async -> [UIImage] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true  // portrait stays upright
        generator.maximumSize = CGSize(width: 160, height: 160)
        var images: [UIImage] = []
        for index in 0..<count {
            let seconds = duration * (Double(index) + 0.5) / Double(count)
            if let frame = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image {
                images.append(UIImage(cgImage: frame))
            }
        }
        return images
    }
}
