//
//  MomentRating.swift
//  SightLine
//  For iOS: ratings in plain words
//
//  Turns a moment's ML score (0–1) into a word people understand without
//  knowing how the scoring works: Highlight, Good, Okay, or Quiet.
//
//  The scoring worker (ml/scoring_shreyas) compares every 5-second moment
//  with the rest of the same day: it looks for people having a good time,
//  people talking, and sharp, well-lit footage. So a score of 0.8 means
//  "more is going on than in about 80% of today's moments", which is what
//  the words below describe.
//

import SwiftUI

nonisolated enum MomentRating: CaseIterable {
    case highlight, good, okay, quiet

    init(score: Double) {
        switch score {
        case 0.75...: self = .highlight
        case 0.5..<0.75: self = .good
        case 0.25..<0.5: self = .okay
        default: self = .quiet
        }
    }

    var title: String {
        switch self {
        case .highlight: return "Highlight"
        case .good: return "Good"
        case .okay: return "Okay"
        case .quiet: return "Quiet"
        }
    }

    /// One line for the "How ratings work" card.
    var meaning: String {
        switch self {
        case .highlight: return "One of the best moments of your day"
        case .good: return "More going on than most of your day"
        case .okay: return "An ordinary moment"
        case .quiet: return "Not much happening, like walking or an empty room"
        }
    }

    var color: Color {
        switch self {
        case .highlight: return .pink
        case .good: return .purple
        case .okay: return .indigo
        case .quiet: return .gray
        }
    }
}

/// "Highlight" in a small colored capsule.
struct RatingPill: View {
    let rating: MomentRating

    var body: some View {
        Text(rating.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(rating.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(rating.color.opacity(0.15), in: Capsule())
    }
}

/// The explainer at the top of Ratings: what's rated, how, and what the
/// words mean.
struct RatingsExplainer: View {
    @State private var isExpanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("SightLine watches your videos 5 seconds at a time and compares each moment with the rest of your day. It looks for people having a good time, people talking, and clear, sharp footage. The moments that stand out most go into your recap.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(MomentRating.allCases, id: \.self) { rating in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        RatingPill(rating: rating)
                            .frame(width: 86, alignment: .leading)
                        Text(rating.meaning)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Label("Star = used in your recap", systemImage: "star.fill")
                    .font(.footnote)
                    .labelStyle(StarLabelStyle())
            }
            .padding(.top, 8)
        } label: {
            Label("How ratings work", systemImage: "questionmark.circle")
                .font(.subheadline.weight(.semibold))
        }
    }
}

private struct StarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(.yellow)
            configuration.title
        }
    }
}
