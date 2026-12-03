//
//  PhoneLibrary.swift
//  SightLine
//  For iOS: iPhone photos and videos in Captures
//
//  Photos and videos taken with the iPhone camera, and the ones the Meta AI
//  app imports from the glasses (when you use the button on the glasses),
//  go to the phone's Photos library, not into SightLine. With permission,
//  this reads the last 7 days of them so they show up under Captures too.
//  Nothing is uploaded until you open one and tap "Add to recap".
//

import Photos
import PhotosUI
import SwiftUI
import UIKit

@Observable
final class PhoneLibrary: NSObject, PHPhotoLibraryChangeObserver {
    static let shared = PhoneLibrary()

    /// How far back Captures looks, and at most how many items it shows.
    static let days = 7
    static let limit = 60

    private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    /// Newest first.
    private(set) var assets: [PHAsset] = []
    @ObservationIgnored private var isObserving = false

    var canRead: Bool { status == .authorized || status == .limited }

    private override init() {
        super.init()
        // Videos copied out for upload by an earlier launch aren't needed.
        try? FileManager.default.removeItem(at: Self.exportFolder)
    }

    /// Shows the "Allow access" prompt (only the first time), then loads.
    func requestAccess() async {
        status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        reload()
    }

    /// Reads the recent photos and videos again.
    func reload() {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard canRead else {
            assets = []
            return
        }
        if !isObserving {
            PHPhotoLibrary.shared().register(self)  // new photos show up live
            isObserving = true
        }
        let since = Calendar.current.date(byAdding: .day, value: -Self.days, to: Date()) ?? .distantPast
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "creationDate >= %@ AND (mediaType == %@ OR mediaType == %@)",
            since as NSDate,
            NSNumber(value: PHAssetMediaType.image.rawValue),
            NSNumber(value: PHAssetMediaType.video.rawValue))
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = Self.limit
        var found: [PHAsset] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            if !asset.mediaSubtypes.contains(.photoScreenshot) { found.append(asset) }
        }
        assets = found
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in self.reload() }
    }

    /// Lets someone who allowed only some photos pick more.
    func chooseMore() {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              var top = scene.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    // MARK: - Loading one item

    /// A still of the photo or video (from iCloud if needed).
    static func image(for asset: PHAsset, size: CGSize, mode: PHImageContentMode = .aspectFill) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat  // one answer, not a blurry one first
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { done in
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: mode, options: options) { image, _ in
                done.resume(returning: image)
            }
        }
    }

    private static var exportFolder: URL {
        URL.temporaryDirectory.appending(path: "PhoneExports", directoryHint: .isDirectory)
    }

    /// Copies a video out of Photos into the temp folder (keeping its name,
    /// e.g. IMG_1234.MOV) so it can be played and uploaded.
    static func exportVideo(_ asset: PHAsset) async throws -> URL {
        let resources = PHAssetResource.assetResources(for: asset)
        // .fullSizeVideo is the edited version (e.g. trimmed in Photos).
        guard let resource = resources.first(where: { $0.type == .fullSizeVideo })
                ?? resources.first(where: { $0.type == .video }) else {
            throw TranscodeError.noVideo
        }
        let folder = exportFolder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: resource.originalFilename)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true  // videos kept only in iCloud
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
        return url
    }
}
