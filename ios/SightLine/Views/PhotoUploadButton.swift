//
//  PhotoUploadButton.swift
//  SightLine
//  For iOS: upload a video from the Photos library (all builds)
//
//  Pick a video from the Photos library and upload it with the usual
//  UploadButton (which converts it to a small .mp4 first). Uses the system
//  Photos picker, so the app doesn't need permission to see the whole
//  library: only the picked video is shared.
//

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PhotoUploadButton: View {
    /// The day the footage belongs to.
    let date: Date

    @State private var selection: PhotosPickerItem?
    /// Our own copy of the picked video, in the temp folder.
    @State private var pickedURL: URL?
    @State private var isLoading = false
    @State private var pickError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // .current keeps the video as it is (no re-encoding by Photos);
            // UploadButton converts it anyway.
            PhotosPicker(selection: $selection, matching: .videos, preferredItemEncoding: .current) {
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Getting the video…")
                    }
                } else {
                    Label("Choose a video from Photos", systemImage: "photo.on.rectangle")
                }
            }
            .disabled(isLoading)

            if let pickedURL {
                // .id resets the button's "Uploaded"/error message for each new video.
                UploadButton(title: "Upload \(pickedURL.lastPathComponent)", fileURL: pickedURL, date: date)
                    .id(pickedURL)
            }
            if let pickError {
                Label(pickError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        // For iOS: fixes one tap opening the Photos picker again
        // In a List row, tapping any button fires every button in the row,
        // so tapping "Upload" also re-opened the picker. Borderless buttons
        // only react to taps on themselves.
        .buttonStyle(.borderless)
        .onChange(of: selection) {
            guard let item = selection else { return }
            Task { await load(item) }
        }
    }

    /// Copies the picked video out of Photos (an iCloud video may download
    /// first, hence the spinner).
    private func load(_ item: PhotosPickerItem) async {
        isLoading = true
        pickError = nil
        defer {
            isLoading = false
            selection = nil  // so picking the same video again still works
        }
        do {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                pickError = "That item isn't a video."
                return
            }
            if let pickedURL {  // the previous pick isn't needed anymore
                try? FileManager.default.removeItem(at: pickedURL.deletingLastPathComponent())
            }
            pickedURL = movie.url
        } catch {
            pickError = "Couldn't get that video from Photos. \(error.localizedDescription)"
        }
    }
}

/// A video handed over by the Photos picker. Photos gives a file that's only
/// valid during the hand-off, so it's copied into a folder of its own in the
/// temp directory (keeping its name, e.g. IMG_1234.MOV).
nonisolated struct PickedMovie: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}
