//
//  ContentView.swift
//  SightLine
//
//  Created by Brian Tran on 10/9/26.
//

import Photos
import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    // For iOS: signed-in user, for the Account menu
    @Environment(AuthSession.self) private var auth
    @Query(sort: \Item.timestamp, order: .reverse) private var items: [Item]
    @State private var showGlasses = false // Meta glasses screen
    // For iOS: glasses captures saved here + iPhone photos/videos in Captures
    @Environment(GlassesManager.self) private var glasses
    @Environment(\.scenePhase) private var scenePhase
    @State private var phone = PhoneLibrary.shared

    var body: some View {
        NavigationSplitView {
            List {
                // For iOS: today's recap card + captures list
                Section {
                    // Hidden link + card on top: a full-width card without
                    // the list's disclosure chevron.
                    ZStack {
                        NavigationLink {
                            RecapPlayerView(date: Date())
                        } label: {
                            EmptyView()
                        }
                        .opacity(0)
                        TodayRecapCard()
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                Section {
                    if items.isEmpty && phone.assets.isEmpty {
                        ContentUnavailableView(
                            "No captures yet",
                            systemImage: "eyeglasses",
                            description: Text("Photos and videos from your glasses (tap +) and your iPhone show up here."))
                    }
                    // Taken on the glasses screen (+); swipe to delete.
                    ForEach(items) { item in
                        NavigationLink {
                            CaptureDetailView(item: item)
                        } label: {
                            CaptureRow(item: item)
                        }
                    }
                    .onDelete(perform: deleteItems)
                    // For iOS: from the iPhone's Photos (iPhone camera, and
                    // glasses captures the Meta AI app imported). Read-only.
                    ForEach(phone.assets, id: \.localIdentifier) { asset in
                        NavigationLink {
                            PhoneCaptureDetailView(asset: asset)
                        } label: {
                            PhoneCaptureRow(asset: asset)
                        }
                    }
                    phoneAccessRow
                } header: {
                    Text("Captures")
                } footer: {
                    Text("Includes photos and videos from your iPhone's last \(PhoneLibrary.days) days, like ones the Meta AI app saved from your glasses. Open a video to add it to a recap.")
                }

                // For iOS: Photos upload for everyone, not only debug builds
                Section {
                    // Any video from the Photos library.
                    PhotoUploadButton(date: Date())
                } header: {
                    Text("Add footage")
                } footer: {
                    Text("Videos you add count toward today's recap.")
                }

                #if DEBUG
                Section {
                    // Bundled clip from SightLine/Resources; tests the upload
                    // without needing glasses (SIG ticket: upload a video).
                    UploadButton(
                        title: "Upload test clip",
                        fileURL: Bundle.main.url(forResource: "test-clip", withExtension: "mp4"),
                        date: Date()
                    )
                    // For iOS: Files upload button
                    // Any video from the Files app, e.g. iPhone .mov footage.
                    FileUploadButton(date: Date())
                } header: {
                    Text("Debug")
                } footer: {
                    Text("Only in debug builds. Uploads count toward today's recap.")
                }
                #endif
            }
            .navigationTitle("SightLine")
            .toolbar {
                // For iOS: account menu: email, appearance, sign out
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Text("Signed in as \(auth.email ?? "")")
                        AppearancePicker()
                        Divider()
                        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            auth.signOut()
                        }
                    } label: {
                        Label("Account", systemImage: "person.crop.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                        .disabled(items.isEmpty)
                }
                ToolbarItem {
                    // For iOS: + opens the glasses screen
                    Button(action: addItem) {
                        Label("Connect glasses", systemImage: "plus")
                    }
                }
            }
        } detail: {
            // For iOS: empty detail screen
            ContentUnavailableView(
                "Nothing selected",
                systemImage: "film.stack",
                description: Text("Open today's recap or a capture."))
        }
        .sheet(isPresented: $showGlasses) {
            GlassesView()
        }
        // For iOS: save glasses captures here, not in GlassesView, so a
        // recording that finishes after that screen closes isn't lost.
        .onChange(of: glasses.lastPhoto) { _, photo in
            if let photo { CaptureStorage.savePhoto(photo, in: modelContext) }
        }
        .onChange(of: glasses.lastVideoURL) { _, url in
            if let url { CaptureStorage.saveVideo(from: url, in: modelContext) }
        }
        // For iOS: refresh iPhone photos/videos when the app opens
        .task { phone.reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { phone.reload() }
        }
    }

    // For iOS: asks for Photos access, or explains how to give more
    @ViewBuilder
    private var phoneAccessRow: some View {
        switch phone.status {
        case .notDetermined:
            Button("Show photos and videos from your iPhone", systemImage: "photo.on.rectangle") {
                Task { await phone.requestAccess() }
            }
        case .denied, .restricted:
            Button("Allow Photos access in Settings to see your iPhone's photos and videos", systemImage: "gear") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        case .limited:
            Button("Choose more photos and videos", systemImage: "plus.circle") {
                phone.chooseMore()
            }
        default:
            EmptyView()
        }
    }

    /// + opens the glasses screen; photos/videos taken there are saved to this list.
    private func addItem() {
        showGlasses = true
    }

    private func deleteItems(offsets: IndexSet) {
        withAnimation {
            for index in offsets {
                CaptureStorage.deleteFile(for: items[index])
                modelContext.delete(items[index])
            }
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: Item.self, inMemory: true)
        .environment(AuthSession.shared)
        .environment(GlassesManager())
}
