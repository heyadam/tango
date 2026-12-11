import ImageIO
import PhotosUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
public typealias PhotoPickerAnchor = NSView
#else
import UIKit
public typealias PhotoPickerAnchor = UIView
#endif

/// One system picker per host, with at most one selection or iCloud download in progress.
public final class LibraryPhotoPicker: NSObject, PHPickerViewControllerDelegate {
    public var isChoosing: Bool { completion != nil }
    private var picker: PHPickerViewController?
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TangoPhotos-" + UUID().uuidString)
    private(set) var files: [String: URL] = [:]

    func registerPhotos(_ urls: [URL]) -> [String] {
        urls.map { url in
            let name = "library:" + UUID().uuidString
            files[name] = url
            return name
        }
    }
    private var loading: Task<Void, Never>?
    isolated deinit {
        loading?.cancel()
        try? FileManager.default.removeItem(at: folder)
    }

    public func image(named name: String, maxPixels: Int = 4096) -> CGImage? {
        guard let url = files[name], let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary)
    }

    #if os(macOS)
    public nonisolated static let previewSide = 4096
    nonisolated static let previewBytes = 16 << 20

    /// Keep only the pictures confirmed in the in-frame Mac Photos sheet.
    public func keepLibraryImage(_ image: CGImage) async throws -> String {
        let id = UUID().uuidString
        let file = folder.appendingPathComponent(id)
        let data = try await LinkedPhotoSelection.preview(file: nil, image: image, budget: Self.previewBytes, sideLimit: Self.previewSide)
        try Task.checkCancellation()
        try await Self.write(data, to: file)
        let name = "library:" + id
        files[name] = file
        return name
    }

    public func discardLibraryImages(_ names: [String]) {
        for name in names {
            if let url = files.removeValue(forKey: name) { try? FileManager.default.removeItem(at: url) }
        }
    }

    @concurrent private static func write(_ data: Data, to url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
    #endif
    private var onDismiss: (() -> Void)?
    private var completion: (([String]) -> Void)?
    #if os(macOS)
    private var sheet: NSWindow?
    #endif

    @discardableResult
    public func choose(from anchor: PhotoPickerAnchor, multiple: Bool, onDismiss: (() -> Void)? = nil, completion: @escaping ([String]) -> Void) -> Bool {
        guard self.completion == nil, let window = anchor.window else { completion([]); return false }
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = multiple ? 0 : 1
        if multiple { config.selection = .ordered }
        let controller = PHPickerViewController(configuration: config)
        controller.delegate = self
        #if os(macOS)
        guard window.attachedSheet == nil else { completion([]); return false }
        let sheet = NSWindow(contentViewController: controller)
        sheet.styleMask.remove(.closable)
        sheet.title = "Choose a Photo"
        sheet.setContentSize(NSSize(width: 680, height: 480))
        self.sheet = sheet
        window.beginSheet(sheet)
        #else
        var responder: UIResponder? = anchor
        while let current = responder, !(current is UIViewController) { responder = current.next }
        guard let presenter = responder as? UIViewController, presenter.view.window === window,
              presenter.presentedViewController == nil else { completion([]); return false }
        controller.modalPresentationStyle = .pageSheet
        presenter.present(controller, animated: true)
        controller.presentationController?.delegate = self
        #endif
        picker = controller
        self.completion = completion
        self.onDismiss = onDismiss
        return true
    }

    private func notifyDismissal() {
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }

    private func dismiss() {
        notifyDismissal()
        #if os(macOS)
        if let sheet {
            sheet.sheetParent?.endSheet(sheet)
            sheet.orderOut(nil)
        }
        sheet = nil
        #else
        if let picker, picker.presentingViewController != nil { picker.dismiss(animated: true) }
        #endif
    }

    public func cancel() {
        dismiss()
        loading?.cancel()
        finish([])
    }

    private func finish(_ names: [String]) {
        let callback = completion
        completion = nil
        loading = nil
        picker = nil
        callback?(names)
    }

    public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard self.picker === picker else { return }
        dismiss()
        guard !results.isEmpty else { return finish([]) }
        let batch = folder.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true) }
        catch { return finish([]) }
        loading = Task { [weak self] in
            var entries: [(String, URL)] = []
            for result in results {
                let id = UUID().uuidString
                let destination = batch.appendingPathComponent(id)
                let copied = await Self.copyImage(from: result.itemProvider, to: destination)
                guard copied, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: batch)
                    if !Task.isCancelled { self?.finish([]) }
                    return
                }
                entries.append(("library:" + id, destination))
            }
            guard let self else { return }
            for (name, url) in entries { files[name] = url }
            finish(entries.map { $0.0 })
        }
    }

    private static func copyImage(from provider: NSItemProvider, to destination: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      CGImageSourceGetCount(source) > 0 else { return continuation.resume(returning: false) }
                do {
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: true)
                } catch { continuation.resume(returning: false) }
            }
        }
    }
}

#if os(iOS)
extension LibraryPhotoPicker: UIAdaptivePresentationControllerDelegate {
    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === picker { notifyDismissal(); finish([]) }
    }
}
#endif

extension PrototypeHost {
    public func choosePhoto(from anchor: PhotoPickerAnchor, request: UUID, sheetDark: Bool? = nil) {
        let opened = photoPicker.choose(from: anchor, multiple: runtime.optionsForPhotoRequest(request).multiple, onDismiss: { [weak runtime] in
            runtime?.photoSheetDidDismiss(request)
        }) { [weak self] names in
            self?.runtime.finishPickingPhotos(request, names: names)
        }
        if opened, let sheetDark { runtime.photoSheetDidPresent(request, dark: sheetDark) }
    }
}
