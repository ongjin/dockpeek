// Headless checks for the pure pieces of DockPeek. Run with `make test`.
// No permissions, no UI, no cursor. Anything that needs a live Dock belongs in scripts/e2e.swift.

import AppKit

@main
struct Checks {
    static var failures = 0

    static func expect(_ passed: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        let note = detail()
        print(passed ? "PASS" : "FAIL", name, note.isEmpty ? "" : "— \(note)")
        if !passed { failures += 1 }
    }

    static func main() {
        checkVersionOrdering()
        checkHoverMotion()
        checkDownscale()
        checkCaptureSize()
        checkThumbnailDelivery()
        checkPreparedThumbnails()
        checkPreviewSwitch()
        checkSlowTail()
        checkOverlayCapture()
        checkSelectedCard()
        checkCaptureOrder()
        checkPreviewFit()
        checkL10nParity()

        print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - UpdateChecker

    /// The self-updater offers an update only when the release is newer, so this ordering decides
    /// who gets prompted.
    static func checkVersionOrdering() {
        let newer: [(String, String)] = [("1.5.24", "1.5.23"), ("1.10.0", "1.9.9"), ("2", "1.9.9"), ("1.5.1", "1.5")]
        for (a, b) in newer {
            expect(UpdateChecker.compareVersions(a, isGreaterThan: b), "version \(a) > \(b)")
            expect(!UpdateChecker.compareVersions(b, isGreaterThan: a), "version \(b) is not > \(a)")
        }

        let equal: [(String, String)] = [("1.5.24", "1.5.24"), ("1.5", "1.5.0")]
        for (a, b) in equal {
            expect(!UpdateChecker.compareVersions(a, isGreaterThan: b) && !UpdateChecker.compareVersions(b, isGreaterThan: a),
                   "version \(a) == \(b)")
        }
    }

    // MARK: - Hover

    static func checkHoverMotion() {
        let dock = CGRect(x: 0, y: 900, width: 1440, height: 80)
        let icon = CGPoint(x: 600, y: 940)
        var sampler = HoverSampler()

        _ = sampler.sample(.zero, at: 0, in: dock)
        expect(sampler.sample(icon, at: 0.25, in: dock) == .fast, "skip a fast arrival")
        expect(sampler.sample(icon, at: 0.316, in: dock) == .settled, "retry a fast arrival when the cursor stops")
        expect(sampler.sample(icon, at: 0.382, in: dock) == .unchanged, "do not repeat stationary hit tests")

        let next = CGPoint(x: 730, y: 940)
        expect(sampler.sample(next, at: 0.448, in: dock) == .fast, "skip icons crossed while browsing")
        expect(sampler.sample(next, at: 0.514, in: dock) == .settled, "switch to the final icon without another mouse move")
        expect(sampler.sample(next, at: 0.580, in: .zero) == .settled, "detect the Dock moving away from a stationary cursor")
        expect(sampler.sample(icon, at: 0.830, in: dock) == .settled, "measure speed over the actual idle interval")
    }

    // MARK: - Thumbnails

    static func makeImage(width: Int, height: Int, space: CGColorSpace, bitmapInfo: UInt32) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: bitmapInfo) else { return nil }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func pixels(_ image: NSImage?) -> (width: Int, height: Int)? {
        image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map { ($0.width, $0.height) }
    }

    /// Thumbnails must come out at display size: caching full-size captures is what used to hold
    /// tens of megabytes per preview.
    static func checkDownscale() {
        let rgba = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let p3 = CGColorSpace(name: CGColorSpace.displayP3) else {
            expect(false, "Display P3 color space available")
            return
        }

        func image(_ width: Int, _ height: Int) -> CGImage? { makeImage(width: width, height: height, space: p3, bitmapInfo: rgba) }

        let landscape = image(2880, 1800).flatMap { WindowManager.downscale($0, maxSize: 200, scale: 2) }
        expect(pixels(landscape).map { $0 == (400, 250) } ?? false, "landscape capture downscales to 400x250 px", "\(String(describing: pixels(landscape)))")
        expect(landscape?.size == NSSize(width: 200, height: 125), "landscape thumbnail is 200x125 pt", "\(String(describing: landscape?.size))")

        let small = image(300, 200).flatMap { WindowManager.downscale($0, maxSize: 200, scale: 2) }
        expect(pixels(small).map { $0 == (300, 200) } ?? false, "small window is never upscaled", "\(String(describing: pixels(small)))")

        let portrait = image(1000, 2000).flatMap { WindowManager.downscale($0, maxSize: 200, scale: 2) }
        expect(pixels(portrait).map { $0 == (200, 400) } ?? false, "portrait capture downscales to 200x400 px", "\(String(describing: pixels(portrait)))")
        expect(portrait?.size == NSSize(width: 100, height: 200), "portrait thumbnail is 100x200 pt", "\(String(describing: portrait?.size))")

        let colorKept = image(800, 500).flatMap { WindowManager.downscale($0, maxSize: 200, scale: 2) }?
            .cgImage(forProposedRect: nil, context: nil, hints: nil)?.colorSpace?.name == p3.name
        expect(colorKept, "thumbnail keeps the capture's color space")

        // A space the bitmap context can't render into must still yield a thumbnail.
        let gray = makeImage(width: 800, height: 600, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        expect(gray.flatMap { WindowManager.downscale($0, maxSize: 200, scale: 2) } != nil, "unsupported color space falls back instead of dropping the thumbnail")
        let grayThumb = gray.flatMap { WindowManager.downscale($0, maxSize: 200, scale: 2) }
        expect(pixels(grayThumb).map { $0 == (400, 300) } ?? false, "non-RGB thumbnails do not retain a full capture")
    }

    static func checkCaptureSize() {
        let size = CGSize(width: 3840, height: 2160)
        expect(WindowCapture.pixelSize(size, maxPixels: 266) == CGSize(width: 266, height: 150),
               "request a card-sized image from ScreenCaptureKit")
        expect(WindowCapture.pixelSize(size, maxPixels: nil) == size, "overlay keeps nominal pixels")
        expect(WindowCapture.pixelSize(.zero, maxPixels: 200) == nil, "skip a window without capture bounds")
        let thin = CGSize(width: 1, height: 2400)
        expect(WindowCapture.pixelSize(thin, maxPixels: 200) == CGSize(width: 1, height: 200),
               "neither capture dimension rounds to zero")
    }

    /// A system capture can finish after cancellation. Keep the blocking test
    /// gate off Swift's cooperative executor while simulating that delay.
    static func awaitCapture(_ gate: DispatchSemaphore) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = gate.wait(timeout: .now() + 2)
                continuation.resume()
            }
        }
    }

    /// Replace only the WindowServer read. Exercise the real scaling, cache and
    /// main-thread delivery, including a failed capture at each end of the list.
    static func checkThumbnailDelivery() {
        let image = makeImage(width: 320, height: 200, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        let manager = WindowManager()
        manager.isPreviewVisible = true
        var batches: [[CGWindowID]] = []
        let firstDelivered = DispatchSemaphore(value: 0)
        manager.loadThumbnails(for: [1, 2, 3, 4], maxSize: 120, scale: 1, capture: { id in
            if id == 3 { await awaitCapture(firstDelivered) }
            return id == 2 || id == 3 ? image : nil
        }) { batch in
            batches.append(batch.keys.sorted())
            if batch[2] != nil { firstDelivered.signal() }
        }
        func waitForThumbnails() {
            let deadline = Date().addingTimeInterval(2)
            while batches.joined().count < 2, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
        }
        waitForThumbnails()
        expect(batches.first == [2], "deliver the first good thumbnail without waiting for the rest")
        expect(batches.flatMap { $0 } == [2, 3], "deliver remaining thumbnails once even when the last capture fails")
        expect(manager.cachedThumbnail(for: 3, maxSize: 120, scale: 1) != nil, "cache the final partial batch")
        let standard = manager.cachedThumbnail(for: 3, maxSize: 120, scale: 1)
        expect(pixels(standard).map { $0 == (120, 75) } ?? false, "a 1x panel stores only 1x pixels")
        expect(manager.cachedThumbnail(for: 3, maxSize: 120, scale: 2) == nil, "a 1x bitmap cannot serve a Retina panel")

        // A slow window must not hold up the next card.
        batches.removeAll()
        let releaseSlow = DispatchSemaphore(value: 0)
        var owner: NSObject? = NSObject()
        let ownerReleased = { [weak owner] in owner == nil }
        manager.loadThumbnails(for: [7, 8], maxSize: 120, scale: 2, capture: { id in
            if id == 7 { await awaitCapture(releaseSlow) }
            return image
        }) { [owner] batch in
            _ = owner
            batches.append(batch.keys.sorted())
            if batch[8] != nil { releaseSlow.signal() }
        }
        owner = nil
        expect(!ownerReleased(), "keep the callback alive while captures are pending")
        waitForThumbnails()
        expect(ownerReleased(), "a finished load releases its callback while the preview stays open")
        expect(batches == [[8], [7]], "a slow first window does not block a ready card")
        let retina = manager.cachedThumbnail(for: 7, maxSize: 120, scale: 2)
        expect(pixels(retina).map { $0 == (240, 150) } ?? false, "a 2x panel keeps Retina detail")
        expect(manager.cachedThumbnail(for: 7, maxSize: 120, scale: 1) === retina, "reuse a sharp bitmap when moving to 1x")
        expect(manager.cachedThumbnail(for: 7, maxSize: 100, scale: 2) === retina,
               "reuse larger cards when one more window narrows the row")
        expect(manager.cachedThumbnail(for: 7, maxSize: 140, scale: 2) == nil,
               "refresh when the row needs a sharper image")

        // Use separate previews so replacing one request cannot mask a missed
        // cancellation on dismissal.
        var stale = false
        manager.loadThumbnails(for: [5], maxSize: 120, scale: 1, capture: { _ in image }) { _ in stale = true }
        manager.isPreviewVisible = false
        let switching = WindowManager()
        switching.isPreviewVisible = true
        switching.loadThumbnails(for: [6], maxSize: 120, scale: 1, capture: { _ in image }) { _ in stale = true }
        switching.loadThumbnails(for: [], maxSize: 120, scale: 1) { _ in stale = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        expect(!stale, "dismissal and a fully cached switch both cancel pending delivery")
        expect(manager.cachedThumbnail(for: 5, maxSize: 120, scale: 1) == nil &&
               switching.cachedThumbnail(for: 6, maxSize: 120, scale: 1) == nil, "cancelled captures never populate the cache")
    }

    static func checkPreparedThumbnails() {
        let image = makeImage(width: 320, height: 200, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        let manager = WindowManager()
        let release = DispatchSemaphore(value: 0)
        let duplicate = DispatchSemaphore(value: 0)
        var delivered: [CGWindowID] = []
        manager.loadThumbnails(for: [1, 2], maxSize: 120, scale: 1, capture: { id in
            if id == 2 { await awaitCapture(release) }
            return image
        }) { _ in expect(false, "keep unfinished hover results private") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        expect(manager.cachedThumbnail(for: 1, maxSize: 120, scale: 1) == nil,
               "hover preparation does not publish to the cache")
        manager.isPreviewVisible = true
        let ready = manager.loadThumbnails(for: [1, 2], maxSize: 120, scale: 1, capture: { _ in
            duplicate.signal()
            return image
        }) { delivered.append(contentsOf: $0.keys) }
        expect(ready.keys.sorted() == [1], "the first panel frame gets already captured cards")
        release.signal()
        let deadline = Date().addingTimeInterval(1)
        while delivered.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        expect(delivered == [2] && duplicate.wait(timeout: .now()) == .timedOut,
               "finish the original captures without restarting them")
        expect(manager.cachedThumbnail(for: 1, maxSize: 120, scale: 1) != nil,
               "cache prepared images once their preview opens")

        manager.isPreviewVisible = false
        manager.loadThumbnails(for: [3], maxSize: 120, scale: 1, capture: { _ in image }) { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        manager.isPreviewVisible = true
        let wrongScale = manager.loadThumbnails(for: [3], maxSize: 120, scale: 2, capture: { _ in image }) { _ in }
        expect(wrongScale.isEmpty, "discard preparation when the target screen scale changes")

        manager.isPreviewVisible = false
        manager.loadThumbnails(for: [4], maxSize: 120, scale: 1, capture: { _ in image }) { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        manager.discardPreparation()
        manager.isPreviewVisible = true
        let abandoned = manager.loadThumbnails(for: [4], maxSize: 120, scale: 1, capture: { _ in image }) { _ in }
        expect(abandoned.isEmpty && manager.cachedThumbnail(for: 4, maxSize: 120, scale: 1) == nil,
               "leaving the Dock discards even a fully prepared hover")

        manager.isPreviewVisible = false
        manager.loadThumbnails(for: [5, 6], maxSize: 120, scale: 1, capture: { _ in image }) { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        manager.isPreviewVisible = true
        let reordered = manager.loadThumbnails(for: [6, 5], maxSize: 120, scale: 1, capture: { _ in image }) { _ in }
        expect(Set(reordered.keys) == [5, 6], "changing priority does not discard prepared cards")

    }

    // A WindowServer read already in progress cannot be interrupted. Replacing
    // the preview must not start another pair while those reads are blocked.
    static func checkPreviewSwitch() {
        let manager = WindowManager()
        manager.isPreviewVisible = true
        let image = makeImage(width: 160, height: 100, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let extra = DispatchSemaphore(value: 0)
        let obsolete = DispatchSemaphore(value: 0)
        var delivered: [CGWindowID] = []
        func record(_ batch: [CGWindowID: NSImage]) { delivered.append(contentsOf: batch.keys) }
        manager.loadThumbnails(for: [1, 2], maxSize: 120, scale: 1, capture: { _ in
            started.signal()
            await awaitCapture(release)
            if !Task.isCancelled { obsolete.signal() }
            return image
        }, completion: record)
        for _ in 0..<2 {
            expect(started.wait(timeout: .now() + 1) == .success, "capture starts in a free slot")
        }
        manager.loadThumbnails(for: [3, 4], maxSize: 120, scale: 1, capture: { _ in
            extra.signal()
            return image
        }, completion: record)
        expect(extra.wait(timeout: .now() + 0.1) == .timedOut, "rapid switches share the capture limit")
        manager.loadThumbnails(for: [5], maxSize: 120, scale: 1, capture: { _ in image }, completion: record)
        release.signal()
        release.signal()
        let deadline = Date().addingTimeInterval(1)
        while delivered.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        expect(delivered == [5], "only the final preview receives results")
        expect(extra.wait(timeout: .now()) == .timedOut, "skip obsolete queued windows")
        expect(obsolete.wait(timeout: .now()) == .timedOut, "cancel obsolete lookups before requesting pixels")
    }

    static func checkSlowTail() {
        let manager = WindowManager()
        manager.isPreviewVisible = true
        let image = makeImage(width: 160, height: 100, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        let release = DispatchSemaphore(value: 0)
        var delivered = Set<CGWindowID>()
        manager.loadThumbnails(for: [1, 2, 3], maxSize: 120, scale: 1, capture: { id in
            if id == 3 { await awaitCapture(release) }
            return image
        }) { delivered.formUnion($0.keys) }
        let deadline = Date().addingTimeInterval(0.5)
        while delivered.count < 2, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        expect(delivered == [1, 2], "flush ready cards even when the last capture stalls")
        release.signal()
        manager.isPreviewVisible = false
    }

    static func checkOverlayCapture() {
        let manager = WindowManager()
        manager.isPreviewVisible = true
        let image = makeImage(width: 160, height: 100, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        var delivered: [Int] = []
        // Return to the same window before the main queue handles its first image.
        for target in [10, 11, 10] {
            manager.captureFullImage(windowID: CGWindowID(target), capture: { _ in image }) { _ in
                delivered.append(target)
            }
        }
        let deadline = Date().addingTimeInterval(1)
        while delivered.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        expect(delivered == [10], "returning to a card drops earlier captures of that same window")
        manager.captureFullImage(windowID: 12, capture: { _ in image }) { _ in delivered.append(12) }
        manager.cancelFullImage()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        expect(delivered == [10], "a hidden overlay cannot receive a late full-size image")
    }

    /// Occupy both slots, then move selection to the end of the row. Once
    /// one slot opens, the overlay and its card should be next in that order.
    static func checkSelectedCard() {
        let manager = WindowManager()
        manager.isPreviewVisible = true
        let image = makeImage(width: 160, height: 100, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        let releaseFirst = DispatchSemaphore(value: 0)
        let releaseSecond = DispatchSemaphore(value: 0)
        var delivered: [CGWindowID] = []
        manager.loadThumbnails(for: [1, 2, 3, 4, 5], maxSize: 120, scale: 1, capture: { id in
            if id == 1 { await awaitCapture(releaseFirst) }
            if id == 2 { await awaitCapture(releaseSecond) }
            return image
        }) { delivered.append(contentsOf: $0.keys) }
        manager.captureFullImage(windowID: 5, capture: { _ in image }) { _ in delivered.append(0) }
        releaseFirst.signal()
        let deadline = Date().addingTimeInterval(1)
        while delivered.count < 5, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        expect(delivered == [1, 0, 5, 3, 4], "prioritize the new selection while keeping the rest in order")
        releaseSecond.signal()
        manager.isPreviewVisible = false
    }

    // MARK: - Preview layout

    static func checkCaptureOrder() {
        let row = PreviewMetrics(preferred: 200, count: 12, available: 1904, scale: 2)
        let center = row.captureOrder(count: 12, nearX: 952)
        expect(Array(center.prefix(2)) == [5, 6], "fill the two cards over a centered icon first")
        expect(center.sorted() == Array(0..<12), "schedule every card exactly once")
        expect(row.captureOrder(count: 12, nearX: -40).first == 0, "left Dock starts at the first card")
        expect(row.captureOrder(count: 12, nearX: 2000).first == 11, "right Dock starts at the last card")
        let narrow = PreviewMetrics(preferred: 200, count: 60, available: 1008, scale: 1)
        let scroll = narrow.captureOrder(count: 60, nearX: 1008)
        expect(Set(scroll.prefix(9)) == Set(0..<9), "fill visible cards before those past the scroll edge")
        expect(scroll.sorted() == Array(0..<60), "scrolling rows retain every card")
        let slightlyClipped = PreviewMetrics(preferred: 200, count: 12, available: 1264, scale: 1)
        expect(slightlyClipped.captureOrder(count: 12, nearX: 1220).first == 11,
               "a card with its center visible remains reachable at the right edge")
    }

    /// A row of cards must fit the screen: cards past its edge can't be reached.
    static func checkPreviewFit() {
        expect(PreviewMetrics.rowWidth(count: 2, thumbnailSize: 200) == 468, "two 200pt cards make a 468pt row")
        expect(PreviewMetrics.rowWidth(count: 4, thumbnailSize: 200) == 916, "four 200pt cards make a 916pt row")

        let roomy = PreviewMetrics.fittedThumbnailSize(preferred: 200, count: 4, available: 1904)
        expect(roomy == 200, "a row that fits keeps the preferred size", "\(roomy)")

        let crowded = PreviewMetrics.fittedThumbnailSize(preferred: 200, count: 12, available: 1904)
        expect(PreviewMetrics.rowWidth(count: 12, thumbnailSize: crowded) <= 1904, "12 cards are shrunk to fit 1904pt", "size \(crowded)")
        expect(PreviewMetrics.rowWidth(count: 12, thumbnailSize: crowded + 1) > 1904, "and no further than needed", "size \(crowded)")

        let hopeless = PreviewMetrics.fittedThumbnailSize(preferred: 200, count: 60, available: 1904)
        expect(hopeless == PreviewMetrics.minThumbnailSize, "shrinking stops at the minimum size", "\(hopeless)")

        let narrow = PreviewMetrics(preferred: 200, count: 12, available: 1008, scale: 1)
        expect(narrow.scrollWidth(count: 12) == 976, "a 1024pt screen scrolls inside the panel padding")
        expect(narrow.scrollWidth(count: 9) == nil, "stop scrolling once the remaining cards fit")

        for available in [CGFloat(1008), 1264, 1424, 1904, 2032, 2544, 3824, 4080] {
            for count in 1...60 {
                for preferred in [CGFloat(120), 200, 360] {
                    let metrics = PreviewMetrics(preferred: preferred, count: count, available: available, scale: 2)
                    let size = metrics.thumbnailSize
                    let fits = PreviewMetrics.rowWidth(count: count, thumbnailSize: size) <= available
                    if (metrics.scrollWidth(count: count) == nil) != fits {
                        expect(false, "scroll only on overflow for \(count) cards in \(Int(available))pt")
                    }
                    guard size > preferred || (!fits && size > PreviewMetrics.minThumbnailSize) else { continue }
                    expect(false, "fit holds for \(count) cards at \(Int(preferred))pt in \(Int(available))pt", "size \(size)")
                }
            }
        }
    }

    // MARK: - Localization

    /// Every string must exist in both languages. The dictionaries are private, so read the source.
    static func checkL10nParity() {
        let path = "DockPeek/Utilities/L10n.swift"
        guard let source = try? String(contentsOfFile: path, encoding: .utf8) else {
            expect(false, "read \(path)", "run from the repo root")
            return
        }

        func keys(in text: Substring, pattern: String) -> Set<String> {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
            let string = String(text)
            return Set(regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).compactMap {
                Range($0.range(at: 1), in: string).map { String(string[$0]) }
            })
        }

        func table(_ language: String) -> Set<String> {
            guard let start = source.range(of: "private static let \(language): [String: String] = ["),
                  let end = source.range(of: "\n    ]", range: start.upperBound..<source.endIndex) else { return [] }
            return keys(in: source[start.upperBound..<end.lowerBound], pattern: #"^\s*"([A-Za-z0-9_]+)"\s*:"#)
        }

        let en = table("en"), ko = table("ko")
        let used = keys(in: source[...], pattern: #"\bs\("([A-Za-z0-9_]+)"\)"#)

        expect(!en.isEmpty && !ko.isEmpty, "both language tables found", "en \(en.count), ko \(ko.count)")
        expect(en == ko, "en and ko define the same keys", "only en: \(en.subtracting(ko).sorted()), only ko: \(ko.subtracting(en).sorted())")
        expect(used.isSubset(of: en), "every accessor key exists", "missing: \(used.subtracting(en).sorted())")
    }
}
