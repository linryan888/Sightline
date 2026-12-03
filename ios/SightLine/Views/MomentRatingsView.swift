//
//  MomentRatingsView.swift
//  SightLine
//  For iOS: ML ratings and deleting videos
//
//  The ML ratings for one day: how many moments are checked, how many are in
//  the recap and how many are highlights, every moment ranked best first
//  (with the ones the recap uses marked), and each uploaded clip's progress.
//  Opened from the recap screen.
//
//  Scores come from ml/scoring_worker (0–1), read from Supabase
//  (SupabaseScores.swift).
//  For iOS: plain words. For people who don't know how the scoring works,
//  scores show as Highlight / Good / Okay / Quiet (MomentRating.swift), with
//  a "How ratings work" card at the top, instead of 0–100 numbers.
//  Swiping a clip deletes it (ClipDeleter.swift), e.g. a video that was
//  uploaded twice.
//

import SwiftUI

struct MomentRatingsView: View {
    let day: Date

    private enum Phase {
        case loading
        case loaded(DayScores)
        case failed(String)
    }

    @State private var phase: Phase = .loading

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView("Loading ratings…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't load the ratings", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message).textSelection(.enabled)
                } actions: {
                    Button("Try again") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            case .loaded(let scores) where scores.clips.isEmpty:
                ContentUnavailableView(
                    "No footage this day",
                    systemImage: "chart.bar",
                    description: Text("Ratings show up here after you upload video."))
            case .loaded(let scores):
                RatingsList(scores: scores, onDelete: deleteAction)
            }
        }
        .navigationTitle("Ratings")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load(showSpinner: false) }
    }

    /// Nil (no swipe-to-delete) if the Supabase settings are missing.
    private var deleteAction: ((ClipScores) async throws -> Void)? {
        guard let deleter = ClipDeleter.live() else { return nil }
        return { clip in
            try await deleter.delete(clipID: clip.id)
            await load(showSpinner: false)
        }
    }

    private func load(showSpinner: Bool = true) async {
        if showSpinner { phase = .loading }
        do {
            phase = .loaded(try await ScoresService.live().scores(for: day))
        } catch is CancellationError {
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

/// The loaded screen, split out so previews can feed it sample scores.
struct RatingsList: View {
    let scores: DayScores
    /// Deletes a clip and reloads; nil hides swipe-to-delete.
    var onDelete: ((ClipScores) async throws -> Void)? = nil

    @State private var pendingDelete: ClipScores?
    @State private var deletingID: String?
    @State private var deleteError: String?
    @State private var deletedNote: String?

    var body: some View {
        let picks = scores.recapPicks
        let repeats = Self.repeats(in: scores.clips)
        List {
            if let deletedNote {
                Section {
                    Label(deletedNote, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                }
            }

            Section {
                SummaryRow(scores: scores)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                RatingsExplainer()
            }

            if scores.hasMomentScores && scores.ranked.isEmpty {
                Section {
                    Label {
                        Text("SightLine hasn't checked this day's moments yet. That usually takes a few minutes after uploading; pull down to refresh.")
                    } icon: {
                        Image(systemName: "hourglass")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            } else if scores.hasMomentScores {
                Section {
                    ForEach(Array(scores.ranked.enumerated()), id: \.element.id) { rank, moment in
                        MomentRow(rank: rank + 1, moment: moment, inRecap: picks.contains(moment.id))
                    }
                } header: {
                    Text("Your moments, best first")
                } footer: {
                    Text("★ = in your recap. The recap uses up to 12 of your best moments, spread out so it doesn't show the same scene twice.")
                }
            } else {
                Section {
                    Label {
                        Text(scores.hasCounts
                             ? "Only the number of checked moments is available right now, so your best moments can't be listed yet."
                             : "Ratings aren't available right now, so only your videos are listed. Pull down to try again.")
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    #if DEBUG
                    // For iOS: developer detail, debug builds only
                    if let problem = scores.problem {
                        // Why the direct Supabase read didn't work.
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }
                    #endif
                }
            }

            Section {
                ForEach(scores.clips) { clip in
                    ClipRow(clip: clip, sameAs: repeats[clip.id], isDeleting: deletingID == clip.id,
                            onDelete: onDelete == nil ? nil : { pendingDelete = clip })
                        .swipeActions(edge: .trailing) {
                            if onDelete != nil {
                                // Not role: .destructive, which would hide the
                                // row before the delete is confirmed.
                                Button("Delete", systemImage: "trash") { pendingDelete = clip }
                                    .tint(.red)
                            }
                        }
                }
            } header: {
                Text("Videos")
            } footer: {
                if onDelete != nil {
                    Text("Tap the trash can (or swipe left) to delete a video, e.g. one you uploaded twice.")
                }
            }
        }
        .disabled(deletingID != nil)
        .confirmationDialog(
            "Delete \(pendingDelete.map(Self.title) ?? "this video")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { clip in
            Button("Delete Video", role: .destructive) {
                Task { await delete(clip) }
            }
        } message: { _ in
            Text("This removes the video and its ratings and can't be undone. The day's recap is re-made without it in a few minutes.")
        }
        .alert("Couldn't delete the video",
               isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    private func delete(_ clip: ClipScores) async {
        guard let onDelete else { return }
        deletingID = clip.id
        defer { deletingID = nil }
        do {
            try await onDelete(clip)
            deletedNote = "Deleted \(Self.title(clip)). The recap is being re-made without it; check back in a few minutes."
        } catch {
            deleteError = error.localizedDescription
        }
    }

    static func title(_ clip: ClipScores) -> String {
        clip.name ?? "Clip \(clip.number)"
    }

    /// Clip ID -> number of the earlier clip with the same file name, for
    /// videos that were uploaded more than once.
    static func repeats(in clips: [ClipScores]) -> [String: Int] {
        var first: [String: Int] = [:]
        var repeats: [String: Int] = [:]
        for clip in clips {
            guard let name = clip.name else { continue }
            if let earlier = first[name] { repeats[clip.id] = earlier } else { first[name] = clip.number }
        }
        return repeats
    }
}

// MARK: - Rows

/// [ 40/40 moments checked ] [ 12 in your recap ] [ 9 highlights ]
private struct SummaryRow: View {
    let scores: DayScores

    var body: some View {
        let rated = !scores.ranked.isEmpty
        HStack(spacing: 10) {
            StatTile(value: scores.hasCounts ? "\(scores.scoredWindows)/\(scores.totalWindows)" : "–", label: "moments checked")
            StatTile(value: rated ? "\(scores.recapPicks.count)" : "–", label: "in your recap")
            StatTile(value: rated ? "\(highlights)" : "–", label: highlights == 1 ? "highlight" : "highlights")
        }
    }

    private var highlights: Int {
        scores.ranked.filter { MomentRating(score: $0.score ?? 0) == .highlight }.count
    }
}

private struct StatTile: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct MomentRow: View {
    let rank: Int
    let moment: Moment
    let inRecap: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("\(rank)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 24, alignment: .trailing)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    // For iOS: says which video, not just "Clip 2"
                    Text("\(moment.clipName ?? "Clip \(moment.clipNumber)") · \(clock(moment.start))–\(clock(moment.end))")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                    if inRecap {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("In the recap")
                    }
                }
                ScoreBar(score: moment.score ?? 0)
            }

            if let score = moment.score {
                RatingPill(rating: MomentRating(score: score))
                    .frame(minWidth: 76, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct ClipRow: View {
    let clip: ClipScores
    /// The earlier clip this one repeats, if it's the same file uploaded again.
    var sameAs: Int? = nil
    var isDeleting = false
    // For iOS: a visible Delete button, not only swipe-to-delete
    /// Asks to delete this video; nil hides the trash button.
    var onDelete: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(RatingsList.title(clip))
                        .font(.subheadline.weight(.medium))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isDeleting {
                    ProgressView()
                } else {
                    Text(statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(statusColor)
                    if let onDelete {
                        // Borderless, so tapping the rest of the row doesn't trigger it.
                        Button(action: onDelete) {
                            Image(systemName: "trash")
                                .font(.subheadline)
                                .foregroundStyle(.red)
                                .frame(width: 32, height: 28)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(RatingsList.title(clip))")
                    }
                }
            }
            if let sameAs {
                Label("Same video as Clip \(sameAs), probably uploaded twice", systemImage: "square.on.square")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if clip.hasCounts {
                ProgressView(value: Double(clip.scoredWindows), total: Double(max(clip.totalWindows, 1)))
                    .tint(statusColor)
                Text("\(clip.scoredWindows) of \(clip.totalWindows) moments checked")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Delete") { onDelete?() }
    }

    /// "Clip 2 · uploaded 1:57 AM"
    private var subtitle: String {
        guard let uploadedAt = clip.uploadedAt else { return "Clip \(clip.number)" }
        return "Clip \(clip.number) · uploaded \(uploadedAt.formatted(date: .omitted, time: .shortened))"
    }

    private var statusText: String {
        switch clip.status {
        case "uploaded": return "Getting ready…"
        case "split":
            // The scoring worker leaves the status at "split", so go by the
            // scores. Without them (the Supabase rules in ios/README.md aren't
            // set up) we can't tell, so don't claim it's still rating.
            if !clip.hasCounts { return "Ready to check" }
            return clip.scoredWindows == clip.totalWindows && clip.totalWindows > 0 ? "Checked" : "Checking…"
        case "split_failed": return "Couldn't read video"
        case "scored": return "Checked"
        case "recap_ready": return "In recap"
        default: return clip.status
        }
    }

    private var statusColor: Color {
        switch clip.status {
        case "split_failed": return .orange
        case "scored", "recap_ready": return .green
        default: return clip.scoredWindows == clip.totalWindows && clip.totalWindows > 0 ? .green : .accentColor
        }
    }
}

/// A capsule filled to `score` (0–1) in the app's indigo→pink: how much is
/// going on compared with the rest of the day.
private struct ScoreBar: View {
    let score: Double

    var body: some View {
        Capsule()
            .fill(.fill.tertiary)
            .frame(height: 6)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(LinearGradient(colors: [.indigo, .purple, .pink],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * min(max(score, 0), 1))
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Formatting

/// 65 -> "1:05"
private func clock(_ seconds: Double) -> String {
    let s = Int(seconds.rounded(.down))
    return "\(s / 60):" + String(format: "%02d", s % 60)
}

#Preview {
    let moments: [Moment] = [0.31, 0.82, 0.77, 0.12, 0.64, 0.93].enumerated().map { i, score in
        Moment(clipID: i < 3 ? "a" : "b", clipNumber: i < 3 ? 1 : 2,
               start: Double(i % 3) * 25, end: Double(i % 3) * 25 + 5, score: score)
    }
    return NavigationStack {
        RatingsList(scores: DayScores(clips: [
            ClipScores(id: "a", number: 1, status: "scored", hasCounts: true, totalWindows: 3, scoredWindows: 3,
                       moments: Array(moments.prefix(3))),
            ClipScores(id: "b", number: 2, status: "split", hasCounts: true, totalWindows: 4, scoredWindows: 3,
                       moments: Array(moments.suffix(3))),
        ]))
        .navigationTitle("Ratings")
    }
}
