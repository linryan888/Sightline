//
//  FileUploadButton.swift
//  SightLine
//  For iOS: debug upload of a video from the Files app
//
//  DEBUG ONLY. Pick any video from the Files app (e.g. an iPhone .mov saved
//  from Google Drive) and upload it with the usual UploadButton, to test
//  real footage without the glasses.
//

#if DEBUG
import SwiftUI
import UniformTypeIdentifiers

struct FileUploadButton: View {
    /// The day the footage belongs to.
    let date: Date

    @State private var isPicking = false
    /// Our own copy of the picked file, in the temp folder.
    @State private var pickedURL: URL?
    @State private var pickError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isPicking = true
            } label: {
                Label("Choose a video from Files", systemImage: "folder")
            }

            if let pickedURL {
                // .id resets the button's "Uploaded"/error message for each new file.
                UploadButton(title: "Upload \(pickedURL.lastPathComponent)", fileURL: pickedURL, date: date)
                    .id(pickedURL)
            }
            if let pickError {
                Label(pickError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        // For iOS: fixes one tap opening the Files picker again
        // In a List row, tapping any button fires every button in the row,
        // so tapping "Upload" also re-opened the picker. Borderless buttons
        // only react to taps on themselves.
        .buttonStyle(.borderless)
        // .movie covers .mov, .mp4 and other video files.
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.movie]) { result in
            pickError = nil
            do {
                pickedURL = try copyToTemp(try result.get())
            } catch {
                pickError = "Couldn't open that file. \(error.localizedDescription)"
            }
        }
    }

    /// Files hands us a URL we may only read while "accessing" it, so copy the
    /// file somewhere we own before UploadService reads it later.
    private func copyToTemp(_ url: URL) throws -> URL {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        if let pickedURL {  // the previous pick isn't needed anymore
            try? FileManager.default.removeItem(at: pickedURL.deletingLastPathComponent())
        }
        // A folder per pick keeps the original file name without name clashes.
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }
}
#endif
