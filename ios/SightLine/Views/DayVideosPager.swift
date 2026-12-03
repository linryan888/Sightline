//
//  DayVideosPager.swift
//  SightLine
//  For iOS: switch between the recap and each full video, see its ratings, delete it
//
//  The recap screen's player. Layout, top to bottom:
//    - the video (swipe left/right to change it),
//    - what's playing: its name, numbers from the ratings, and for a full
//      video a bar of its rated moments (tap one to jump there) and a
//      Delete button,
//    - a strip of thumbnails: the recap first, then each upload. Tap one to
//      play it; long-press a video for Delete.
//  Only the video on screen plays. When one ends, the next one starts.
//  For iOS: best moments. Once the day's moments are rated there's a "Best
//  moments" page: the day's top-rated moments played back to back, put
//  together on the phone (BestMomentsReel.swift). It's the first page while
//  there's no recap file yet (not made, or being re-made), and comes right
//  after the recap once there is one.
//  For iOS: autoplay. Whatever is on screen when the pager opens starts by
//  itself, including a full video when there's no recap yet (or it's being
//  re-made), which used to wait for a tap.
//  For iOS: less downloading. Only the video on screen and the ones next to
//  it get a player (the neighbors buffer just a few seconds, so a swipe
//  starts right away); the rest download nothing until you get near them.
//  Thumbnails are made a few at a time instead of one by one.
//

import AVKit
import Combine
import SwiftUI

struct DayVideosPager: View {
    /// The highlight recap, shown first. Nil if the day has no recap yet.
    let recapPlayer: AVPlayer?
    /// The day's full uploads, oldest first.
    let videos: [DayVideo]
    /// The day's ratings, for the moment bar and the numbers. Nil hides them.
    var scores: DayScores? = nil
    /// Deletes a video (the caller reloads afterwards). Nil hides Delete.
    var onDelete: ((DayVideo) async throws -> Void)? = nil

    @State private var page = 0
    /// Players for the video on screen and its neighbors only.
    @State private var players: [String: AVPlayer] = [:]
    /// A frame from each video, for the strip.
    @State private var thumbnails: [String: UIImage] = [:]
    @State private var pendingDelete: DayVideo?
    @State private var deletingID: String?
    @State private var deleteError: String?
    /// Set once the first page has been started, so later list changes
    /// don't restart something the viewer paused.
    @State private var didAutoplay = false
    /// The Best moments reel, once it's put together.
    /// One player for the reel, there from the start: a player that shows
    /// up on the first page after it's on screen stays blank (gray).
    @State private var reelPlayer = AVQueuePlayer()
    @State private var reelClips: [BestMomentsReel.Clip] = []
    /// The reel as one video; nil while it's played moment by moment.
    @State private var reelCombined: BestMomentsReel.Combined?
    @State private var reelError: String?

    private enum Page: Hashable {
        case recap
        case bestMoments
        case video(DayVideo)
    }

    /// The parts of the videos the Best moments reel plays.
    private var reelSegments: [BestMomentsReel.Segment] {
        BestMomentsReel.segments(scores: scores, videos: videos)
    }

    /// Whenever the day's moments are rated: first page without a recap
    /// file, right after the recap with one.
    private var showsReel: Bool { !reelSegments.isEmpty }

    /// Where the Best moments page goes.
    private var reelIndex: Int { recapPlayer == nil ? 0 : 1 }

    private var pages: [Page] {
        (recapPlayer != nil ? [.recap] : [])
            + (showsReel ? [.bestMoments] : [])
            + videos.map(Page.video)
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(Array(pages.enumerated()), id: \.element) { index, page in
                    pageView(page).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // Rebuilt when a video is added or deleted; otherwise the page
            // view can stay blank after the page on screen is removed.
            .id(videos.map(\.id) + (showsReel ? ["best-moments"] : []))
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))

            infoPanel
                .padding(.horizontal, 16)
                .padding(.top, 12)
                // Here, so the popup points at the Delete button, not the video.
                .confirmationDialog(
                    "Delete \(pendingDelete?.name ?? "this video")?",
                    isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                    titleVisibility: .visible,
                    presenting: pendingDelete
                ) { video in
                    Button("Delete Video", role: .destructive) {
                        Task { await delete(video) }
                    }
                } message: { _ in
                    Text("This removes the video and its ratings and can't be undone. The day's recap is re-made without it in a few minutes.")
                }

            if pages.count > 1 {
                thumbnailStrip
                    .padding(.top, 12)
            }
        }
        .padding(.bottom, 12)
        .task(id: videos.map(\.id)) { await prepare() }
        .task(id: showsReel ? reelSegments : []) { await buildReel() }
        .onChange(of: showsReel) { _, shows in
            guard shows else { return }
            // The reel page was just added. Someone already watching a page
            // after it keeps watching that; with no recap and nothing
            // watched yet, the reel takes the first page and plays when
            // it's ready.
            if page >= reelIndex, page > 0 { page += 1 } else if page == 0, reelIndex == 0 { pauseAll() }
        }
        .onChange(of: page) {
            loadPlayersNearPage()
            playOnly(page)
        }
        .onChange(of: pages.count) {
            if page >= pages.count { page = max(pages.count - 1, 0) }
        }
        // When the video on screen ends, move on to the next one.
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
            .receive(on: RunLoop.main)) { note in
            guard let item = note.object as? AVPlayerItem,
                  item === player(at: page)?.currentItem,
                  page < pages.count - 1 else { return }
            // The reel moves on only after its last moment.
            if let queue = player(at: page) as? AVQueuePlayer, queue.items().count > 1 { return }
            // No animation: the paged TabView would slide one page too far.
            page += 1
        }
        .onDisappear { pauseAll() }
        .alert("Couldn't delete the video",
               isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    // MARK: - Video

    @ViewBuilder
    private func pageView(_ page: Page) -> some View {
        switch page {
        case .recap:
            if let recapPlayer { VideoPlayer(player: recapPlayer) }
        case .bestMoments:
            VideoPlayer(player: reelPlayer)
                .overlay {
                    if reelClips.isEmpty {
                        ZStack {
                            Color(.systemBackground)
                            if let reelError {
                                ContentUnavailableView("Couldn't put the best moments together", systemImage: "exclamationmark.triangle",
                                                       description: Text(reelError))
                            } else {
                                ProgressView("Putting together your best moments…")
                            }
                        }
                    }
                }
        case .video(let video):
            if let player = players[video.id] {
                VideoPlayer(player: player)
                    .overlay {
                        if deletingID == video.id {
                            ZStack {
                                Color.black.opacity(0.5)
                                ProgressView("Deleting…").tint(.white).foregroundStyle(.white)
                            }
                        }
                    }
            } else {
                ProgressView()
            }
        }
    }

    // MARK: - What's playing

    @ViewBuilder
    private var infoPanel: some View {
        if pages.indices.contains(page) {
            switch pages[page] {
            case .recap: recapInfo
            case .bestMoments: reelInfo
            case .video(let video): videoInfo(video)
            }
        }
    }

    /// Highlights
    /// 12 best moments from 2 videos
    /// [ 12 in recap ] [ 40 moments checked ]
    private var recapInfo: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Highlights").font(.headline)
                Text(recapSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            dayChips
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Best moments
    /// 8 best moments from 3 videos, in the order they happened.
    private var reelInfo: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Best moments").font(.headline)
                Text("Your \(Self.plural(reelSegments.count, "best moment")) from \(Self.plural(Set(reelSegments.map(\.url)).count, "video")), in the order they happened.\(recapPlayer == nil ? " Your full recap shows up here once it's made." : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            dayChips
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// [ ★ 12 in recap ] [ 40 moments checked ]
    @ViewBuilder
    private var dayChips: some View {
        if let scores, !scores.ranked.isEmpty {
            HStack(spacing: 8) {
                StatChip(value: "\(scores.recapPicks.count)", label: "in recap")
                StatChip(value: "\(scores.ranked.count)", label: "moments checked")
            }
        }
    }

    private var recapSubtitle: String {
        let picks = scores?.recapPicks.count ?? 0
        guard picks > 0 else { return "The best moments of your day" }
        return "\(Self.plural(picks, "best moment")) from \(Self.plural(videos.count, "video")). Tap a video below to watch it in full."
    }

    /// IMG_1478                       [Delete]
    /// Uploaded 9:50 AM · best 82 · 3 in recap
    /// ▁▃▇▂▅▁▁▆  (tap a bar to jump there)
    private func videoInfo(_ video: DayVideo) -> some View {
        let moments = moments(for: video)
        let picks = scores?.recapPicks ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(videoSubtitle(video, moments: moments, picks: picks))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                if onDelete != nil {
                    Button(role: .destructive) {
                        pendingDelete = video
                    } label: {
                        Label("Delete", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(.red)
                    .disabled(deletingID != nil)
                }
            }

            if moments.contains(where: { $0.score != nil }) {
                MomentBar(moments: moments, picks: picks, player: players[video.id]) { moment in
                    jump(to: moment, in: video)
                }
                HStack(spacing: 12) {
                    Text("Taller bar = more going on. Tap one to jump there.")
                    Spacer(minLength: 0)
                    Label("In recap", systemImage: "circle.fill")
                        .labelStyle(LegendLabelStyle(color: .pink))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else {
                Label("Ratings show up a few minutes after uploading.", systemImage: "hourglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Uploaded 9:50 AM · best: Highlight · 3 in recap"
    private func videoSubtitle(_ video: DayVideo, moments: [Moment], picks: Set<String>) -> String {
        var parts: [String] = []
        if let uploadedAt = video.uploadedAt {
            parts.append("Uploaded \(uploadedAt.formatted(date: .omitted, time: .shortened))")
        }
        if let best = moments.compactMap(\.score).max() {
            parts.append("best: \(MomentRating(score: best).title)")
            let used = moments.filter { picks.contains($0.id) }.count
            parts.append(used == 0 ? "not in recap" : "\(used) in recap")
        }
        return parts.isEmpty ? "Full video" : parts.joined(separator: " · ")
    }

    private func moments(for video: DayVideo) -> [Moment] {
        scores?.clips.first { $0.id == video.id }?.moments ?? []
    }

    // MARK: - Thumbnail strip

    private var thumbnailStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(pages.enumerated()), id: \.element) { index, item in
                        Button {
                            withAnimation { page = index }
                        } label: {
                            thumbnail(item, isSelected: index == page)
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .contextMenu {
                            if case .video(let video) = item, onDelete != nil {
                                Button("Delete Video", systemImage: "trash", role: .destructive) {
                                    pendingDelete = video
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .onChange(of: page) {
                withAnimation { proxy.scrollTo(page, anchor: .center) }
            }
        }
    }

    private func thumbnail(_ item: Page, isSelected: Bool) -> some View {
        VStack(spacing: 4) {
            ZStack {
                switch item {
                case .recap:
                    LinearGradient(colors: [.indigo, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "sparkles")
                        .font(.title3)
                        .foregroundStyle(.white)
                case .bestMoments:
                    LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "star.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                case .video(let video):
                    if let image = thumbnails[video.id] {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color(.tertiarySystemFill)
                        Image(systemName: "film")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 54, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                // How many of the video's moments are in the recap.
                if case .video(let video) = item,
                   case let used = moments(for: video).filter({ (scores?.recapPicks ?? []).contains($0.id) }).count,
                   used > 0 {
                    Label("\(used)", systemImage: "star.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(3)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2.5)
            }
            .opacity(isSelected ? 1 : 0.75)

            Text(label(for: item))
                .font(.caption2.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: 62)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(for: item))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func label(for item: Page) -> String {
        switch item {
        case .recap: return "Recap"
        case .bestMoments: return "Best moments"
        case .video(let video): return video.name
        }
    }

    // MARK: - Playback

    private func player(at index: Int) -> AVPlayer? {
        guard pages.indices.contains(index) else { return nil }
        switch pages[index] {
        case .recap: return recapPlayer
        case .bestMoments: return reelClips.isEmpty ? nil : reelPlayer
        case .video(let video): return players[video.id]
        }
    }

    /// Plays the video on screen (from the start if it had finished) and
    /// pauses the rest.
    private func playOnly(_ index: Int) {
        pauseAll()
        if pages.indices.contains(index), pages[index] == .bestMoments,
           reelPlayer.items().isEmpty, !reelClips.isEmpty {
            loadReel()  // it played to the end: start over
        }
        guard let player = player(at: index) else { return }
        player.currentItem?.preferredForwardBufferDuration = 0  // 0 = buffer as much as it likes
        if let item = player.currentItem, item.duration.isNumeric,
           player.currentTime().seconds >= item.duration.seconds - 0.5 {
            player.seek(to: .zero)
        }
        player.play()
    }

    private func pauseAll() {
        recapPlayer?.pause()
        reelPlayer.pause()
        players.values.forEach { $0.pause() }
    }

    private func jump(to moment: Moment, in video: DayVideo) {
        guard let player = players[video.id] else { return }
        player.seek(to: CMTime(seconds: moment.start, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    /// Loads players near the current page, then grabs the missing
    /// thumbnails, three at a time.
    private func prepare() async {
        loadPlayersNearPage()
        if !didAutoplay {
            didAutoplay = true
            playOnly(page)
        }
        let missing = videos.filter { thumbnails[$0.id] == nil }
        await withTaskGroup(of: (String, UIImage?).self) { group in
            var next = missing.makeIterator()
            func addNext() {
                guard let video = next.next() else { return }
                let (id, url) = (video.id, video.url)
                group.addTask { (id, await Self.thumbnail(for: url)) }
            }
            for _ in 0..<3 { addNext() }
            for await (id, image) in group {
                if let image { thumbnails[id] = image }
                if !Task.isCancelled { addNext() }
            }
        }
    }

    /// Puts the Best moments reel together (again, if the picks changed),
    /// and plays it if its page is on screen.
    private func buildReel() async {
        reelPlayer.pause()
        reelPlayer.removeAllItems()
        reelClips = []
        reelCombined = nil
        reelError = nil
        let segments = reelSegments
        guard showsReel else { return }
        do {
            let clips = try await BestMomentsReel.makeClips(segments)
            // One video with one timeline if it can be made, else moment by moment.
            let combined = try? await BestMomentsReel.combine(clips)
            guard !Task.isCancelled else { return }
            reelClips = clips
            reelCombined = combined
            loadReel()
            if pages.indices.contains(page), pages[page] == .bestMoments { playOnly(page) }
            guard combined != nil, let item = reelPlayer.currentItem else { return }
            // A combined video that can't be shown here (e.g. portrait and
            // landscape mixed, in the Simulator) fails once it starts, and
            // the player drops it, so watch it until it has clearly played.
            while !Task.isCancelled, reelCombined != nil {
                if item.status == .failed {
                    reelCombined = nil
                    loadReel()
                    if pages.indices.contains(page), pages[page] == .bestMoments { playOnly(page) }
                    return
                }
                if item.status == .readyToPlay, item.currentTime().seconds > 1 { return }
                try? await Task.sleep(for: .milliseconds(500))
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { reelError = error.localizedDescription }
        }
    }

    /// Puts the reel in its player from the start: the combined video, or
    /// each moment in a row.
    private func loadReel() {
        if let reelCombined {
            reelPlayer.removeAllItems()
            reelPlayer.insert(reelCombined.makeItem(), after: nil)
        } else {
            BestMomentsReel.load(reelClips, into: reelPlayer)
        }
    }

    /// Keeps players only for the videos on the current page and the pages
    /// on either side (existing ones keep their place); drops the rest,
    /// which stops their downloads.
    private func loadPlayersNearPage() {
        var wanted: [String: DayVideo] = [:]
        for index in (page - 1)...(page + 1) where pages.indices.contains(index) {
            if case .video(let video) = pages[index] { wanted[video.id] = video }
        }
        for (id, player) in players where wanted[id] == nil {
            player.pause()
            player.replaceCurrentItem(with: nil)
            players[id] = nil
        }
        for (id, video) in wanted where players[id] == nil {
            let item = AVPlayerItem(url: video.url)
            item.preferredForwardBufferDuration = 3  // neighbors: just enough to start
            players[id] = AVPlayer(playerItem: item)
        }
    }

    private func delete(_ video: DayVideo) async {
        guard let onDelete else { return }
        deletingID = video.id
        players[video.id]?.pause()
        defer { deletingID = nil }
        do {
            try await onDelete(video)
        } catch {
            deleteError = error.localizedDescription
        }
    }

    /// A small frame from one second in (skips a black first frame).
    nonisolated private static func thumbnail(for url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        guard let frame = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)) else {
            return nil
        }
        return UIImage(cgImage: frame.image)
    }

    // MARK: - Formatting

    /// (1, "video") -> "1 video", (2, "video") -> "2 videos"
    private static func plural(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}

// MARK: - Moment bar

/// One bar per rated moment, placed along the video's length. Taller and
/// darker = more going on (a higher rating); pink = used in the recap. Tap a bar to jump there.
/// A line follows the playback position.
private struct MomentBar: View {
    let moments: [Moment]
    let picks: Set<String>
    let player: AVPlayer?
    let onTap: (Moment) -> Void

    private let height: CGFloat = 40

    /// Seconds covered by the windows (they span the whole video).
    private var length: Double { max(moments.map(\.end).max() ?? 0, 1) }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .bottomLeading) {
                Capsule()
                    .fill(.fill.tertiary)
                    .frame(height: 3)

                ForEach(Array(moments.enumerated()), id: \.element.id) { index, moment in
                    // Up to the next moment's start, so overlapping windows don't stack.
                    let next = index + 1 < moments.count ? moments[index + 1].start : moment.end
                    let segment = max(min(moment.end, next) - moment.start, 0.5)
                    let barWidth = max(width * segment / length - 2, 3)
                    let score = moment.score ?? 0
                    let inRecap = picks.contains(moment.id)

                    Button {
                        onTap(moment)
                    } label: {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(inRecap ? Color.pink : Color.indigo.opacity(0.3 + 0.7 * score))
                            .frame(width: barWidth, height: moment.score == nil ? 4 : 8 + (height - 12) * score)
                            .frame(width: barWidth, height: height, alignment: .bottom)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: width * moment.start / length)
                    .accessibilityLabel(accessibilityText(moment, inRecap: inRecap))
                }

                // Playback position.
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let seconds = player?.currentTime().seconds ?? 0
                    Capsule()
                        .fill(.primary)
                        .frame(width: 2, height: height + 4)
                        .offset(x: width * min(max(seconds.isFinite ? seconds : 0, 0) / length, 1) - 1)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .frame(height: height + 4)
    }

    private func accessibilityText(_ moment: Moment, inRecap: Bool) -> String {
        let start = Int(moment.start)
        var text = "Moment at \(start / 60) minutes \(start % 60) seconds"
        if let score = moment.score { text += ", \(MomentRating(score: score).title)" }
        if inRecap { text += ", in the recap" }
        return text
    }
}

/// A small boxed number, like the Ratings screen's tiles.
private struct StatChip: View {
    let value: String
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Text(value).font(.subheadline.weight(.bold).monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(.tertiarySystemFill), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// A colored dot followed by text, for the moment bar's legend.
private struct LegendLabelStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(color).imageScale(.small)
            configuration.title
        }
    }
}
