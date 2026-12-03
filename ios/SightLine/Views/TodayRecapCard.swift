//
//  TodayRecapCard.swift
//  SightLine
//  For iOS: today's recap card on the home screen
//
//  The big card at the top of the home screen that opens today's recap.
//

import SwiftUI

struct TodayRecapCard: View {
    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "play.fill")
                .font(.title2)
                .frame(width: 56, height: 56)
                .background(.white.opacity(0.22), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text("Today's recap")
                    .font(.title3.bold())
                Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.subheadline)
                    .opacity(0.85)
                Text("Your day in 60 seconds")
                    .font(.caption)
                    .opacity(0.7)
            }

            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.headline)
                .opacity(0.7)
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(
            LinearGradient(
                colors: [.indigo, .purple, .pink],
                startPoint: .topLeading,
                endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

#Preview {
    TodayRecapCard().padding()
}
