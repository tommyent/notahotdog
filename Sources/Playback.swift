import AppKit
import CoreAudio
import NAHDTrap

/// Which app is playing audio, from CoreAudio's public process objects. macOS 27.3 draws Now Playing as a
/// Live Activity, and no menu bar hide lets one through, whatever it allows (MacBook Air, 2026-11-12).
/// MediaRemote tells an ordinary app nothing either, so "an app is sending audio out" is what we can know.
enum Playback {
    /// The outermost app bundle of what plays now; nil when nothing does.
    private(set) static var app: String?
    /// Called on the main queue once the answer has held for a moment.
    static var onChange: (() -> Void)?

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static var watched: Set<AudioObjectID> = []
    private static var settle: Task<Void, Never>?

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T {
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        var property = address(selector)
        _ = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0) }
        return value
    }

    /// nil when CoreAudio doesn't answer, which is not an empty list.
    private static func processes() -> [AudioObjectID]? {
        var list = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &objects) == noErr else { return nil }
        return objects
    }

    /// Listens instead of polling: the process list, and each process's own changes.
    static func start() {
        var list = address(kAudioHardwarePropertyProcessObjectList)
        guard AudioObjectAddPropertyListenerBlock(system, &list, .main, { _, _ in watch() }) == noErr else {
            debugLog("nahd: CoreAudio's process list can't be watched; trying again in 10 s")
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { start() }
            return
        }
        watch()
    }

    private static var watchRetry = false

    private static func watch() {
        guard let current = processes() else {
            // A failed read left running apps unheard until the list next changed (the second review): try again soon.
            if !watchRetry {
                watchRetry = true
                DispatchQueue.main.asyncAfter(deadline: .now() + busyLook) { watchRetry = false; watch() }
            }
            return
        }
        // IsRunningOutput never notifies on 27.3, IsRunning does (probe, 2026-11-25): hear them all, re-read.
        // NAHDAudioListen keeps one block, so a removal removes it.
        for object in Set(current).subtracting(watched) {
            // Only a listener that took counts: a failed one is tried again at the next change of the list.
            if NAHDAudioListen(object, true, { changed() }) == noErr { watched.insert(object) }
        }
        for gone in watched.subtracting(current) { _ = NAHDAudioListen(gone, false, { changed() }) }
        watched.formIntersection(current)
        changed()
    }

    /// A short sound keeps its app's output running about 3 seconds (Sukusho's 0.7 s shutter: 3.0 s; Pulse:
    /// 3.7 s), so only output that has run this long is playback.
    static let lasting: TimeInterval = 5
    /// When each executable playing now started. Kept per player, so other apps' sounds don't postpone it.
    private static var since: [String: Date] = [:]

    private static func changed() {
        let now = Date()
        settle?.cancel()
        // A failed read is not silence: look again soon, not at CoreAudio's next notice (the review, 2026-11-25).
        guard let all = processes() else { return look(at: now.addingTimeInterval(busyLook), from: now) }
        let playing = Set(all.filter { value($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0 }
            .map { executablePath(value($0, kAudioProcessPropertyPID, pid_t(0))) })
        let busy = all.contains { value($0, kAudioProcessPropertyIsRunning, UInt32(0)) != 0 }
        since = track(playing, since: since, now: now)
        let current = owner(of: since.filter { now.timeIntervalSince($0.value) >= lasting }.map(\.key), own: Bundle.main.bundlePath)
        if current != app {
            app = current
            debugLog("nahd: playback %@", current ?? "stopped")
            onChange?()
        }
        guard let next = nextLook(since: since, busy: busy, now: now) else { return }
        look(at: next, from: now)
    }

    private static func look(at next: Date, from now: Date) {
        settle = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(next.timeIntervalSince(now), 0) * 1_000_000_000))
            if !Task.isCancelled { changed() }
        }
    }

    /// Start times for what plays now: a player keeps its own, a new one starts now, a stopped one is dropped.
    static func track(_ playing: Set<String>, since: [String: Date], now: Date) -> [String: Date] {
        playing.reduce(into: [:]) { $0[$1] = since[$1] ?? now }
    }

    /// While any app's audio runs, how often to look anyway: a call app's output can stop or start while its
    /// microphone keeps its I/O running, and input can start under playback; CoreAudio then sends nothing (the audit
    /// and its review, 2026-11-25; inferred from the SDK). At rest nothing runs, so nothing is polled.
    static let busyLook: TimeInterval = 2

    /// When to look again: once the next player has run long enough, however many events come in between, and
    /// every `busyLook` while any audio runs. nil: wait for CoreAudio.
    static func nextLook(since: [String: Date], busy: Bool, now: Date) -> Date? {
        let due = since.values.map { $0.addingTimeInterval(lasting) }.filter { $0 > now }
        return (due + (busy ? [now.addingTimeInterval(busyLook)] : [])).min()
    }

    private static func executablePath(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    }

    /// The bundle to name for these executables: the outermost .app around one (Chrome's audio comes from a
    /// helper deep inside Google Chrome.app), else an XPC service (Safari's comes from WebKit's GPU service,
    /// which sits in no app). Bare daemons, such as the system's sound server, and our own process don't count.
    static func owner(of executables: [String], own: String) -> String? {
        executables.compactMap { path -> String? in
            let parts = (path as NSString).pathComponents
            guard let outer = parts.firstIndex(where: { $0.hasSuffix(".app") }) ?? parts.firstIndex(where: { $0.hasSuffix(".xpc") })
            else { return nil }
            return NSString.path(withComponents: Array(parts[...outer]))
        }.filter { $0 != own }.sorted().first
    }

    /// What to call it in the tooltip: the app's name, or just "Audio" for a service that belongs to no app.
    static func name(of bundle: String) -> String {
        bundle.hasSuffix(".app") ? ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension : "Audio"
    }
}
