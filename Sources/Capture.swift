import AppKit
import ScreenCaptureKit

private typealias WindowImageFn = @convention(c) (CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption) -> Unmanaged<CGImage>?
private let legacyFn: WindowImageFn? = {
    guard let sym = dlsym(dlopen(nil, RTLD_LAZY), "CGWindowListCreateImage") else { return nil }
    return unsafeBitCast(sym, to: WindowImageFn.self)
}()

private func legacyWindowImage(_ id: CGWindowID) -> CGImage? {
    legacyFn?(.null, [.optionIncludingWindow], id, [.boundsIgnoreFraming, .bestResolution])?.takeRetainedValue()
}

/// One composite window per display's menu bar.
private func menuBarComposites() -> [(id: CGWindowID, frame: CGRect)] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
    let mainMenu = Int(CGWindowLevelForKey(.mainMenuWindow))
    return list.compactMap { info in
        let name = info[kCGWindowName as String] as? String ?? ""
        let owner = info[kCGWindowOwnerName as String] as? String ?? ""
        let layer = info[kCGWindowLayer as String] as? Int ?? -1
        guard name == "Menubar" || (layer == mainMenu && owner.contains("Window Server")),
              let id = info[kCGWindowNumber as String] as? CGWindowID,
              let b = info[kCGWindowBounds as String] as? [String: CGFloat]
        else { return nil }
        let frame = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        guard frame.height <= 60, frame.width > 100 else { return nil }
        return (id, frame)
    }
}

/// How long a capture may take. Every caller keeps icons shown until it returns, and ScreenCaptureKit can fail to
/// answer (the audit, 2026-11-25), or wait for the person to answer its permission prompt.
let captureDeadline: TimeInterval = 3

/// Crop each extra out of its display's composite menubar window (macOS 27). One log line per capture,
/// so a stale Shelf glyph can be traced to when it was last photographed.
func captureExtrasFromMenuBar(_ extras: [StatusWindow], trigger: String) async -> [CGWindowID: NSImage] {
    guard !extras.isEmpty else { return [:] }
    // One that never answers must not pile up more behind it (the review, 2026-11-25): until it does, app icons.
    guard capturing.claim() else {
        debugLog("nahd: an earlier capture is still unanswered (%@); no glyphs", trigger)
        return [:]
    }
    guard let out = await within(captureDeadline, { defer { capturing.free() }; return await cropExtrasFromMenuBar(extras) }) else {
        debugLog("nahd: capture unanswered after %.0f s (%@); going on without glyphs", captureDeadline, trigger)
        return [:]
    }
    debugLog("nahd: captured %d of %d glyphs (%@)", out.count, extras.count, trigger)
    return out
}

/// `work`'s result, or nil once `seconds` pass first; a late result is dropped. Unlike a timed-out child task,
/// this never waits for `work` to finish.
func within<T>(_ seconds: TimeInterval, _ work: @escaping () async -> T) async -> T? {
    let once = Once()
    return await withCheckedContinuation { (answer: CheckedContinuation<T?, Never>) in
        let worker = Task { let value = await work(); if once.claim() { answer.resume(returning: value) } }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            // Asked to stop; ScreenCaptureKit may not listen, which `capturing` allows for.
            if once.claim() { worker.cancel(); answer.resume(returning: nil) }
        }
    }
}

/// The first of `within`'s two tasks to claim it answers. Also one capture at a time: claim, then free.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
    func free() { lock.withLock { done = false } }
}

/// Held from a capture's start until ScreenCaptureKit answers it, however late.
private let capturing = Once()

private func cropExtrasFromMenuBar(_ extras: [StatusWindow]) async -> [CGWindowID: NSImage] {
    guard CGPreflightScreenCaptureAccess() else { return [:] }
    let bars = menuBarComposites()
    guard !bars.isEmpty else {
        debugLog("nahd: no composite menubar window")
        return [:]
    }
    let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    var out: [CGWindowID: NSImage] = [:]
    var unshot = extras
    for bar in bars {
        // The first window listed on a bar is the one photographed before there were several displays.
        let onBar = { (extra: StatusWindow) in bar.frame.contains(CGPoint(x: extra.frame.midX, y: extra.frame.midY)) }
        let theirs = unshot.filter(onBar)
        unshot.removeAll(where: onBar)
        guard !theirs.isEmpty else { continue }
        // Restore the window capture used by the last Air build with visible glyphs.
        var barImage: CGImage?
        if let scw = content?.windows.first(where: { $0.windowID == bar.id }) {
            let cfg = SCStreamConfiguration()
            cfg.width = max(Int(bar.frame.width) * 2, 2)
            cfg.height = max(Int(bar.frame.height) * 2, 2)
            cfg.showsCursor = false
            barImage = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: scw), configuration: cfg)
        }
        if barImage == nil { barImage = legacyWindowImage(bar.id) }
        guard let full = barImage else {
            debugLog("nahd: composite menubar capture failed")
            continue
        }
        let scaleX = CGFloat(full.width) / max(bar.frame.width, 1)
        let scaleY = CGFloat(full.height) / max(bar.frame.height, 1)
        for extra in theirs { autoreleasepool {
            let r = extra.frame.offsetBy(dx: -bar.frame.minX, dy: -bar.frame.minY)
            let crop = CGRect(
                x: r.minX * scaleX,
                y: r.minY * scaleY,
                width: max(r.width * scaleX, 1),
                height: max(r.height * scaleY, 1)
            ).integral
            guard let piece = full.cropping(to: crop), let glyph = removingBackdrop(piece) else { return }
            out[extra.id] = NSImage(cgImage: glyph, size: extra.frame.size)
        } }
    }
    return out
}

/// A capture that never answers gives its caller nothing after the deadline, and a quick one its result.
func checkCaptureDeadline() async {
    let start = Date()
    let stuck: Int? = await within(0.05) { try? await Task.sleep(nanoseconds: 10_000_000_000); return 1 }
    check(stuck == nil && Date().timeIntervalSince(start) < 1, "an unanswered capture is given up at its deadline")
    let quick: Int? = await within(1) { 7 }
    check(quick == 7, "a capture that answers in time is kept")
    // The timed-out worker is asked to stop, not left running (the review, 2026-11-25).
    let stopped = Once()
    _ = await within(0.05) { () async -> Int in
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        if Task.isCancelled { _ = stopped.claim() }
        return 1
    }
    try? await Task.sleep(nanoseconds: 100_000_000)
    check(!stopped.claim(), "a timed-out capture is cancelled")
    print("capture deadline self-check OK")
}

/// Composite crops include the wallpaper behind the bar, which boxed each icon in the drop-down.
/// "Color to alpha": make the backdrop color transparent,
/// keeping anti-aliased edges and colored glyphs.
/// shortcut: one backdrop color per crop; revisit if interior texture exceeds measured border noise.
func removingBackdrop(_ image: CGImage) -> CGImage? {
    let w = image.width, h = image.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let data = ctx.data
    else { return image }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
    // Backdrop = per-channel median of the crop's border (item padding). A single corner pixel
    // can sit on an edge highlight and leave the whole tile tinted.
    var border: [Int] = []  // byte offsets
    for x in 0..<w { border += [x * 4, ((h - 1) * w + x) * 4] }
    for y in 0..<h { border += [y * w * 4, (y * w + w - 1) * 4] }
    let bg: [Float] = (0..<3).map { c in
        let values = border.map { px[$0 + c] }.sorted()
        return Float(values[values.count / 2]) / 255
    }
    // Smallest alpha that explains the pixel as some color over the backdrop.
    func alpha(_ i: Int) -> Float {
        var a: Float = 0
        for c in 0..<3 {
            let p = Float(px[i + c]) / 255
            // Floored denominators: on a near-black bar, a pixel one shade darker is noise, not an opaque glyph.
            if p > bg[c] { a = max(a, (p - bg[c]) / max(1 - bg[c], 0.25)) } else if p < bg[c] { a = max(a, (bg[c] - p) / max(bg[c], 0.25)) }
        }
        return a
    }
    let noise = border.map(alpha).sorted()
    let cutoff = max(Float(2) / 255, noise[min(noise.count - 1, noise.count * 95 / 100)] + Float(2) / 255)
    var hasGlyph = false
    for i in stride(from: 0, to: w * h * 4, by: 4) {
        let a = alpha(i)
        // Preserve faint glyph alpha once it clears the crop's measured noise floor.
        let keep = min(1, max(0, (a - cutoff) / max(cutoff, 0.01)))
        for c in 0..<3 {
            let p = Float(px[i + c]) / 255
            px[i + c] = UInt8((min(max(p - bg[c] + a * bg[c], 0), a) * keep * 255).rounded())  // premultiplied
        }
        px[i + 3] = UInt8((a * keep * 255).rounded())
        hasGlyph = hasGlyph || px[i + 3] > 0
    }
    // An empty crop must use the panel's app-icon fallback, not an invisible tile.
    guard hasGlyph else { return nil }
    return ctx.makeImage() ?? image
}
