//
//  RecapPlayerView.swift
//  SightLine
//  For iOS: the recap screen (day strip, player, progress)
//
//  Fetches one day's recap through RecapService and plays it.
//  Follows light/dark mode. Layout: a strip of the last two weeks (dots mark days with a recap),
//  the day's title, then the player, or the loading / "No recap for this
//  day yet" / error state in its place. The calendar button reaches older days.
//  If the day has uploads but no recap yet, it shows the ML pipeline's
//  progress (PipelineProgressView) and checks again every 30 seconds.
//  The player is a pager (DayVideosPager): the recap first, then each of the
//  day's uploaded videos in full, with each video's ratings and a Delete
//  button. While a recap is being (re-)made, the videos still show, with a
//  note above them. For iOS: the same when the recap can't be loaded, so
//  the videos and Best moments are never hidden behind an error.
//
//  Until GET /recaps is deployed (SIG-76), it says the server isn't updated
//  yet. Debug builds also offer a "Play test clip" button there (the bundled
//  test-clip.mp4), so the player can be tested without mistaking it for a
//  real recap.
//

import AVKit
import SwiftUI

struct RecapPlayerView: View {
    /// The day being shown, sent as YYYY-MM-DD in the phone's time zone.
    /// Starts at the `date` passed in; the day strip and calendar change it.
    @State private var day: Date

    init(date: Date) {
        _day = State(initialValue: Calendar.current.startOfDay(for: date))
    }

    private enum Phase {
        case loading
        /// `recap` is nil when playing the debug test clip instead.
        case playing(AVPlayer, recap: Recap?)
        /// No recap yet, but the day's footage is in the ML pipeline.
        case processing(PipelineStatus)
        case noRecap
        /// The deployed backend doesn't have GET /recaps yet (SIG-76).
        case serverNotUpdated
        case failed(String)
    }

    @State private var phase: Phase = .loading
    /// "YYYY-MM-DD" days that have a recap, for the strip's dots.
    @State private var recapDays: Set<String> = []
    @State private var showCalendar = false
    /// The day's full uploads, for the pages after the recap.
    @State private var videos: [DayVideo] = []
    @State private var videosDay: Date?
    // For iOS: ratings + delete on the recap screen
    /// The day's ratings, for the pager's moment bars and numbers.
    @State private var scores: DayScores?
    /// Bumped after a delete, so the recap (now being re-made) is fetched again.
    @State private var reloadCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DayStrip(selection: $day, recapDays: recapDays)
            header.padding(.horizontal)
            stage.padding(.horizontal)
        }
        .padding(.bottom)
        .background(Color(.systemBackground).ignoresSafeArea())
        .navigationTitle("Recap")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCalendar = true
                } label: {
                    Label("Pick a day", systemImage: "calendar")
                }
            }
        }
        .sheet(isPresented: $showCalendar) {
            CalendarSheet(day: $day)
        }
        // Runs on open, whenever `day` changes, and after a delete.
        .task(id: "\(day.timeIntervalSince1970)-\(reloadCount)") {
            await load()
            // While the recap is being made, check again every 30 seconds.
            while !Task.isCancelled, case .processing = phase {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                await load(showSpinner: false)
            }
        }
        .task { await loadRecapDays() }
        // Also on coming back from Ratings, where videos can be deleted.
        .onAppear { Task { await loadVideos() } }
        .onChange(of: day) { Task { await loadVideos() } }
        .onDisappear { player?.pause() }
    }

    // MARK: - Pieces

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.title2.bold())
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            // The ML scores behind this day's recap.
            NavigationLink {
                MomentRatingsView(day: day)
            } label: {
                Label("Ratings", systemImage: "chart.bar.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
    }

    // For iOS: best moments before the recap file exists
    /// True when DayVideosPager can show a Best moments reel.
    private var hasBestMoments: Bool {
        !BestMomentsReel.segments(scores: scores, videos: videos).isEmpty
    }

    private var subtitle: String {
        switch phase {
        case .loading:
            return "Fetching your recap…"
        case .playing(_, let recap?):
            if let made = recap.createdDate {
                return "Your day in highlights · made \(made.formatted(date: .omitted, time: .shortened))"
            }
            return "Your day in highlights"
        case .playing(_, nil):
            return "Debug: test clip, not your footage."
        case .serverNotUpdated:
            return hasBestMoments ? "Your best moments" : "Waiting on the server"
        case .processing:
            return hasBestMoments ? "Your best moments so far" : "Your recap is on its way"
        case .noRecap:
            return hasBestMoments ? "Your best moments" : "Nothing here yet"
        case .failed:
            return hasBestMoments ? "Your best moments" : "Something went wrong"
        }
    }

    /// The rounded area that holds the player or the current state.
    private var stage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color(.secondarySystemBackground))

            switch phase {
            case .loading:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("The server can take up to a minute to wake up.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            case .playing(let player, _):
                DayVideosPager(recapPlayer: player, videos: videos, scores: scores, onDelete: deleteAction)
            case .noRecap where !videos.isEmpty:
                DayVideosPager(recapPlayer: nil, videos: videos, scores: scores, onDelete: deleteAction)
            case .processing where !videos.isEmpty:
                // The recap is being made (or re-made after a delete), but
                // the full videos can be watched meanwhile.
                VStack(spacing: 0) {
                    Label(hasBestMoments
                          ? "Your full recap is being made. Until then, here are your best moments."
                          : "Making your recap. It shows up here when it's done.",
                          systemImage: "hourglass")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    DayVideosPager(recapPlayer: nil, videos: videos, scores: scores, onDelete: deleteAction)
                }
            case .serverNotUpdated where !videos.isEmpty, .failed where !videos.isEmpty:
                // For iOS: the recap couldn't be loaded, but the day's
                // videos (and Best moments) still can be watched.
                VStack(spacing: 0) {
                    HStack {
                        Label("Couldn't load your recap.", systemImage: "exclamationmark.triangle")
                        Spacer(minLength: 8)
                        Button("Try again") { Task { await load() } }
                            .buttonStyle(.borderless)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    DayVideosPager(recapPlayer: nil, videos: videos, scores: scores, onDelete: deleteAction)
                }
            case .processing(let status):
                PipelineProgressView(status: status)
            case .noRecap:
                ContentUnavailableView(
                    "No recap for this day yet",
                    systemImage: "film.stack",
                    description: Text("Recaps show up here once the day's footage has been processed."))
            case .serverNotUpdated:
                ContentUnavailableView {
                    Label("Recaps aren't available right now", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Your uploads are saved. Your recap plays here as soon as it can be loaded.")
                } actions: {
                    Button("Try again") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                    #if DEBUG
                    if let clip = Bundle.main.url(forResource: "test-clip", withExtension: "mp4") {
                        Button("Play test clip") { play(clip, recap: nil) }
                            .buttonStyle(.bordered)
                    }
                    #endif
                }
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't load the recap", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message).textSelection(.enabled)
                } actions: {
                    Button("Try again") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Loading

    private var player: AVPlayer? {
        if case .playing(let player, _) = phase { return player }
        return nil
    }

    /// `showSpinner: false` is for the 30-second re-checks, so the progress
    /// stays on screen instead of flashing back to the spinner.
    private func load(showSpinner: Bool = true) async {
        player?.pause()  // stop the previous day's video
        if showSpinner { phase = .loading }
        do {
            let service = try RecapService.live()
            if let recap = try await service.recap(for: day) {
                play(recap.url, recap: recap)
            } else if let status = try? await service.pipelineStatus(for: day), status.total > 0 {
                phase = .processing(status)
            } else {
                phase = .noRecap
            }
        } catch RecapError.endpointNotDeployed {
            phase = .serverNotUpdated
        } catch is CancellationError {
            // The day changed mid-request; the new load takes over.
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func play(_ url: URL, recap: Recap?) {
        let player = AVPlayer(url: url)
        phase = .playing(player, recap: recap)
        player.play()
    }

    /// The day's uploaded videos and their ratings. Failures (or missing
    /// Supabase rules) just mean no extra pages, so they're ignored.
    private func loadVideos() async {
        let requested = day
        if videosDay != requested {
            videos = []
            scores = nil
        }
        async let loadedScores = try? await SupabaseScores.live()?.scores(for: requested)
        guard let loaded = try? await SupabaseVideos.live()?.videos(for: requested),
              requested == day else { return }
        // Keep the same list (and players) if nothing changed.
        if loaded.map(\.id) != videos.map(\.id) { videos = loaded }
        videosDay = requested
        if let fresh = await loadedScores, requested == day { scores = fresh }
    }

    /// Deletes a video, then reloads the videos and the recap. Nil (no
    /// Delete buttons) if the Supabase settings are missing.
    private var deleteAction: ((DayVideo) async throws -> Void)? {
        guard let deleter = ClipDeleter.live() else { return nil }
        return { video in
            try await deleter.delete(clipID: video.id)
            await loadVideos()
            reloadCount += 1
        }
    }

    /// Dots for this month and last month (the strip spans both). Failures
    /// only mean no dots, so they're ignored.
    private func loadRecapDays() async {
        guard let service = try? RecapService.live() else { return }
        let today = Date()
        let lastMonth = Calendar.current.date(byAdding: .month, value: -1, to: today) ?? today
        var days: Set<String> = []
        for month in [today, lastMonth] {
            days.formUnion((try? await service.recapDays(inMonthOf: month)) ?? [])
        }
        recapDays = days
    }
}

// MARK: - Day strip

/// The last 14 days as tappable pills, newest on the right.
private struct DayStrip: View {
    @Binding var selection: Date
    let recapDays: Set<String>

    private let days: [Date] = {
        let today = Calendar.current.startOfDay(for: Date())
        return (0..<14).reversed().compactMap {
            Calendar.current.date(byAdding: .day, value: -$0, to: today)
        }
    }()

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(days, id: \.self) { day in
                    Button {
                        selection = day
                    } label: {
                        DayPill(
                            day: day,
                            isSelected: Calendar.current.isDate(day, inSameDayAs: selection),
                            hasRecap: recapDays.contains(UploadService.dayString(day)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .defaultScrollAnchor(.trailing)  // start on today, at the right
        .padding(.top, 8)
    }
}

private struct DayPill: View {
    let day: Date
    let isSelected: Bool
    let hasRecap: Bool

    var body: some View {
        VStack(spacing: 4) {
            Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                .font(.caption2.weight(.semibold))
                .opacity(0.7)
            Text(day.formatted(.dateTime.day()))
                .font(.title3.weight(.semibold))
            Circle()
                .fill(hasRecap ? Color.accentColor : .clear)
                .frame(width: 5, height: 5)
        }
        .frame(width: 48, height: 72)
        // Selected: inverted (dark pill in light mode, light pill in dark mode).
        .foregroundStyle(isSelected ? Color(.systemBackground) : .primary)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isSelected ? Color.primary : Color(.secondarySystemBackground)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted) + (hasRecap ? ", has a recap" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Calendar sheet

/// Month calendar for reaching days older than the strip.
private struct CalendarSheet: View {
    @Binding var day: Date
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DatePicker("Day", selection: $day, in: ...Date(), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding(.horizontal)
                .navigationTitle("Pick a day")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                .onChange(of: day) { dismiss() }
        }
        // Solid sheet, so the playing video doesn't show through the glass.
        .presentationBackground(Color(.systemBackground))
        .presentationDetents([.medium, .large])
    }
}

#Preview {
    NavigationStack {
        RecapPlayerView(date: Date())
    }
}
