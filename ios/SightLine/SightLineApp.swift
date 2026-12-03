//
//  SightLineApp.swift
//  SightLine
//
//  Created by Brian Tran on 10/9/26.
//

import SwiftUI
import SwiftData
import MWDATCore

@main
struct SightLineApp: App {
    // Meta glasses: SDK setup + shared manager (see App/GlassesManager.swift)
    @State private var glasses: GlassesManager
    // For iOS: sign-in state
    // Who's signed in (see Networking/AuthSession.swift)
    @State private var auth = AuthSession.shared

    init() {
        do {
            try Wearables.configure()
        } catch {
            print("Failed to configure Meta Wearables SDK: \(error)")
        }
        _glasses = State(wrappedValue: GlassesManager())
    }

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            Item.self,
        ])
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            // For iOS: sign-in state
            // Sign-in screen until someone is signed in, then ContentView.
            AppRootView()
                .environment(auth)
                .environment(glasses)
                // Meta AI app calls back here after pairing / permission prompts
                .onOpenURL { url in
                    Task { await glasses.handleURL(url) }
                }
        }
        .modelContainer(sharedModelContainer)
    }
}
