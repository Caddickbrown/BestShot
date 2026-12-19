import Foundation
import Photos
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Sharing the photo in front of you, as Photos does (Dan, 19 Dec): the file
/// itself at full quality with all its metadata (place, camera, date), never a
/// re-encoded copy. A Live Photo goes as its still and its movie together, which
/// AirDrop, Messages and Save to Photos put back together as Live; a video goes
/// as the video. An edited photo goes as its edit, as Photos shares it.
///
/// Sharing never decides anything and never deletes: the Triage decision stays
/// where it was. Hidden photos need Hidden unlocked first, as everywhere else.
enum PhotoShare {
    /// One resource of an asset, as far as choosing goes.
    struct Resource: Equatable {
        let type: PHAssetResourceType
        let filename: String
    }

    enum Kind: Equatable { case photo, live, video }

    static func kind(of asset: PHAsset) -> Kind {
        if asset.mediaType == .video { return .video }
        return asset.mediaSubtypes.contains(.photoLive) ? .live : .photo
    }

    /// Which resources to share, by index: the current version (the edit if there
    /// is one, else the original) of the still and, for a Live Photo, of its movie.
    static func pick(_ resources: [Resource], kind: Kind) -> [Int] {
        func first(_ types: [PHAssetResourceType]) -> Int? {
            for type in types { if let i = resources.firstIndex(where: { $0.type == type }) { return i } }
            return nil
        }
        switch kind {
        case .video:
            return first([.fullSizeVideo, .video]).map { [$0] } ?? []
        case .photo:
            return first([.fullSizePhoto, .photo]).map { [$0] } ?? []
        case .live:
            let still = first([.fullSizePhoto, .photo])
            let movie = first([.fullSizePairedVideo, .pairedVideo])
            return [still, movie].compactMap { $0 }
        }
    }

    /// The name a shared file goes by: the original's (IMG_1234), with the
    /// extension of the version shared (an edit is FullSizeRender.jpg in Photos).
    static func filename(for chosen: Resource, original: String?) -> String {
        guard let original, !original.isEmpty else { return chosen.filename }
        let stem = (original as NSString).deletingPathExtension
        let ext = (chosen.filename as NSString).pathExtension
        return ext.isEmpty ? original : "\(stem).\(ext)"
    }

    enum Failure: LocalizedError {
        case locked, nothing, download
        var errorDescription: String? {
            switch self {
            case .locked: return "Hidden stays locked without Face ID."
            case .nothing: return "There's no file to share for this one."
            case .download: return "The photo couldn't be fetched from iCloud. Try again with a connection."
            }
        }
    }

    /// Where shared files wait: one folder, emptied before each share.
    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Share", isDirectory: true)
    }

    /// The files for `asset`, written to a fresh folder (fetched from iCloud if need be).
    @MainActor
    static func files(for asset: PHAsset) async throws -> [URL] {
        if asset.isHidden, !(await HiddenGate.shared.unlock()) { throw Failure.locked }
        let all = PHAssetResource.assetResources(for: asset)
        let described = all.map { Resource(type: $0.type, filename: $0.originalFilename) }
        let chosen = pick(described, kind: kind(of: asset))
        guard !chosen.isEmpty else { throw Failure.nothing }
        let original = all.first { [.photo, .video].contains($0.type) }?.originalFilename

        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        let here = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: here, withIntermediateDirectories: true)

        var urls: [URL] = []
        for index in chosen {
            let resource = all[index]
            // The movie of a Live Photo keeps its own extension; both share the original's name.
            let name = filename(for: described[index], original: original ?? described[index].filename)
            let url = here.appendingPathComponent(name)
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            do {
                try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
            } catch {
                throw Failure.download
            }
            urls.append(url)
        }
        return urls
    }

    #if os(iOS)
    /// The system share sheet over the app, from `anchor` (a popover on iPad).
    /// `done` hears whether something was shared.
    @MainActor
    static func present(_ urls: [URL], from anchor: CGRect, done: @escaping (Bool) -> Void) {
        guard let top = topController() else { done(false); return }
        let sheet = EscapableShareSheet(activityItems: urls, applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, completed, _, _ in done(completed) }
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = anchor == .zero
                ? CGRect(x: top.view.bounds.midX, y: top.view.bounds.minY + 60, width: 1, height: 1) : anchor
            popover.permittedArrowDirections = [.up, .down]
        }
        top.present(sheet, animated: true)
    }

    /// Esc: the share sheet goes, sharing nothing.
    @MainActor
    static func dismiss() {
        (topController() as? EscapableShareSheet)?.close()
    }

    /// The share sheet, with Esc (and ⌘.) to close it, as every sheet in BestShot has.
    final class EscapableShareSheet: UIActivityViewController {
        private var closed = false

        override var canBecomeFirstResponder: Bool { true }

        override var keyCommands: [UIKeyCommand]? {
            [UIKeyCommand.inputEscape, "."].map { input in
                let c = UIKeyCommand(input: input, modifierFlags: input == "." ? .command : [], action: #selector(close))
                c.wantsPriorityOverSystemBehavior = true
                return c
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            becomeFirstResponder()
        }

        @objc func close() {
            guard !closed else { return }
            closed = true
            let handler = completionWithItemsHandler
            completionWithItemsHandler = nil
            dismiss(animated: true) { handler?(nil, false, nil, nil) }
        }
    }

    /// On the monitor, where no share sheet can be worked: the file on the
    /// clipboard instead, to paste into any app.
    @MainActor
    static func copy(_ urls: [URL]) -> Bool {
        let providers = urls.compactMap { NSItemProvider(contentsOf: $0) }
        guard !providers.isEmpty else { return false }
        UIPasteboard.general.setItemProviders(providers, localOnly: false, expirationDate: nil)
        return true
    }

    @MainActor
    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let root = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
                ?? scene?.windows.first?.rootViewController else { return nil }
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
    #else
    /// The Mac's standard share menu, from `anchor` (in the window's top-left coordinates).
    @MainActor
    static func present(_ urls: [URL], from anchor: CGRect, done: @escaping (Bool) -> Void) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let view = window.contentView else { done(false); return }
        let picker = NSSharingServicePicker(items: urls)
        let delegate = PickerDelegate(done: done)
        PickerDelegate.current = delegate
        picker.delegate = delegate
        let flipped = view.isFlipped ? anchor
            : CGRect(x: anchor.minX, y: view.bounds.height - anchor.maxY, width: anchor.width, height: anchor.height)
        let rect = anchor == .zero ? CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1) : flipped
        picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    /// The Mac's picker closes itself on Esc.
    @MainActor
    static func dismiss() {}

    private final class PickerDelegate: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
        static var current: PickerDelegate?
        let done: (Bool) -> Void
        init(done: @escaping (Bool) -> Void) { self.done = done }

        func sharingServicePicker(_ picker: NSSharingServicePicker, delegateFor service: NSSharingService) -> NSSharingServiceDelegate? {
            self
        }

        func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
            if service == nil { finish(false) }
        }

        func sharingService(_ service: NSSharingService, didShareItems items: [Any]) { finish(true) }
        func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: Error) { finish(false) }

        private func finish(_ shared: Bool) {
            done(shared)
            PickerDelegate.current = nil
        }
    }
    #endif
}
