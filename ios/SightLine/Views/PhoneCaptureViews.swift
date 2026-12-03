//
//  PhoneCaptureViews.swift
//  SightLine
//  For iOS: list row + detail screen for iPhone photos/videos in Captures
//
//  Same look as CaptureRow / CaptureDetailView (glasses captures), for items
//  from the phone's Photos library (PhoneLibrary).
//

import Photos
import SwiftUI

struct PhoneCaptureRow: View {
    let asset: PHAsset
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.black)
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: asset.mediaType == .video ? "video.fill" : "photo")
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                HStack(spacing: 4) {
                    if let date = asset.creationDate {
                        Text(date, format: Date.FormatStyle(date: .numeric, time: .shortened))
                    }
                    Text("· iPhone")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .task(id: asset.localIdentifier) {
            thumbnail = await PhoneLibrary.image(for: asset, size: CGSize(width: 144, height: 144))
        }
    }

    private var title: String {
        asset.mediaType == .video ? "Video · \(VideoLength.text(asset.duration))" : "Photo"
    }
}

struct PhoneCaptureDetailView: View {
    let asset: PHAsset

    @State private var image: UIImage?
    @State private var videoURL: URL?
    @State private var loadError: String?

    var body: some View {
        VStack(spacing: 16) {
            if let loadError {
                ContentUnavailableView("Couldn't open it", systemImage: "exclamationmark.triangle",
                                       description: Text(loadError))
            } else if asset.mediaType == .video {
                if let videoURL {
                    CaptureVideoPlayer(url: videoURL)
                    // Counts toward the day it was filmed, like glasses videos.
                    UploadButton(title: "Add to recap", fileURL: videoURL, date: asset.creationDate ?? Date())
                } else {
                    ProgressView("Getting the video…")
                        .frame(maxHeight: .infinity)
                }
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
                    .frame(maxHeight: .infinity)
            }
            Label("From your iPhone's Photos", systemImage: "iphone")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .navigationTitle(asset.mediaType == .video ? "Video" : "Photo")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: asset.localIdentifier) { await load() }
    }

    private func load() async {
        if asset.mediaType == .video {
            do {
                videoURL = try await PhoneLibrary.exportVideo(asset)
            } catch {
                loadError = "The video couldn't be read from Photos. \(error.localizedDescription)"
            }
        } else {
            image = await PhoneLibrary.image(for: asset, size: CGSize(width: 2048, height: 2048), mode: .aspectFit)
            if image == nil { loadError = "The photo couldn't be read from Photos." }
        }
    }
}
