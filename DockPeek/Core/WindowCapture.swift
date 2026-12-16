import ScreenCaptureKit

/// Resolve the CG window IDs once per window-list snapshot. Both capture slots
/// can start together, so they must share even the first, still-pending lookup.
actor WindowCapture {
    private lazy var windows = Task {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func image(for id: CGWindowID, maxPixels: CGFloat? = nil) async -> CGImage? {
        do {
            guard let window = try await windows.value[id], !Task.isCancelled else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            guard let size = Self.pixelSize(filter.contentRect.size, maxPixels: maxPixels) else { return nil }

            let config = SCStreamConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.captureResolution = .nominal
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            dpLog("Window capture failed for \(id): \(error.localizedDescription)")
            return nil
        }
    }

    /// The overlay uses nominal pixels. Request card-sized output directly for
    /// thumbnails so a preview never needs an intermediate full-size bitmap.
    static func pixelSize(_ size: CGSize, maxPixels: CGFloat?) -> CGSize? {
        guard size.width > 0, size.height > 0 else { return nil }
        let ratio = maxPixels.map { min(1, $0 / max(size.width, size.height)) } ?? 1
        return CGSize(width: max(1, (size.width * ratio).rounded()),
                      height: max(1, (size.height * ratio).rounded()))
    }
}
