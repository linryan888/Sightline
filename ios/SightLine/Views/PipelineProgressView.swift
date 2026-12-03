//
//  PipelineProgressView.swift
//  SightLine
//  For iOS: shows where a day's footage is in the ML pipeline
//
//  Shows where a day's footage is in the ML pipeline while its recap is
//  still being made. The status comes from Supabase (SupabaseRecaps), or
//  GET /pipeline/status as a fallback (see PipelineStatus in
//  RecapService.swift); the ML itself runs on the server (ml/scoring_worker
//  and ml/recap/run_day.py, via GitHub Actions), not on the phone.
//
//  RecapPlayerView shows it in place of "No recap for this day yet" when the
//  day has uploads, and checks again every 30 seconds.
//

import SwiftUI

struct PipelineProgressView: View {
    let status: PipelineStatus

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(status.reached == nil ? "Couldn't process this day" : "Making your recap")
                        .font(.headline)
                    Text(status.reached == nil
                         ? "None of the day's clips could be processed. Try uploading them again."
                         : "Checks again every 30 seconds. The recap plays here when it's done.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if status.reached != nil {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(PipelineStatus.Step.allCases, id: \.self) { step in
                            StepRow(
                                title: title(step),
                                detail: detail(step),
                                state: state(step),
                                isLast: step == .recapReady)
                        }
                    }
                }

                if status.failed > 0 {
                    Label(
                        "\(status.failed) of \(status.total) \(status.total == 1 ? "clip" : "clips") couldn't be split and won't be in the recap.",
                        systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Steps

    /// A step is done once the slowest chunk has reached it, and the one
    /// right after that is in progress.
    private func state(_ step: PipelineStatus.Step) -> StepRow.State {
        guard let reached = status.reached else { return .pending }
        if step <= reached { return .done }
        return step.rawValue == reached.rawValue + 1 ? .working : .pending
    }

    private func title(_ step: PipelineStatus.Step) -> String {
        switch step {
        case .uploaded: return "Footage uploaded"
        case .split: return "Cut into moments"
        case .scored: return "Scored by the ML models"
        case .recapReady: return "Stitched into your recap"
        }
    }

    private func detail(_ step: PipelineStatus.Step) -> String {
        switch step {
        case .uploaded:
            let n = status.active
            return "\(n) \(n == 1 ? "clip" : "clips") received"
        case .split:
            return "Each clip is split into 5-second windows"
        case .scored:
            return "CLIP, people tracking, speech and sharpness rate every moment"
        case .recapReady:
            return "The best moments become a 60-second video"
        }
    }
}

/// One step: an icon on a connecting line, a title and a detail.
private struct StepRow: View {
    enum State { case done, working, pending }

    let title: String
    let detail: String
    let state: State
    let isLast: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                icon.frame(width: 28, height: 28)
                if !isLast {
                    Rectangle()
                        .fill(state == .done ? Color.green.opacity(0.6) : Color.secondary.opacity(0.25))
                        .frame(width: 2)
                        .frame(minHeight: 22, maxHeight: .infinity)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(state == .pending ? .secondary : .primary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            .padding(.bottom, isLast ? 0 : 16)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .done ? "Done" : state == .working ? "In progress" : "Waiting")
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
        case .working:
            ProgressView()
        case .pending:
            Image(systemName: "circle")
                .font(.title2)
                .foregroundStyle(.secondary.opacity(0.5))
        }
    }
}

#Preview("Scoring") {
    PipelineProgressView(status: PipelineStatus(
        date: "2026-12-01",
        counts: ["uploaded": 0, "split": 2, "split_failed": 1, "scored": 1, "recap_ready": 0]))
}
