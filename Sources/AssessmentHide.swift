import AppKit
import Darwin
import NAHDTrap

/// macOS 27 replaced per-item status windows with a composite menubar.
/// Expanding an NSStatusItem no longer pushes siblings off-screen.
/// MenuBarClientCore's assessment assertion is the same allowlist hide
/// Bartender / BTT use: extras whose bundle is not allowed disappear.
enum AssessmentHide {
    private static var assertion: AnyObject?
    private static var pendingAssertion: AnyObject?
    private static var launching: Set<String> = []
    private static var loaded = false

    static var available: Bool {
        load()
        return NSClassFromString("MBAssessmentModeAssertion") != nil
    }

    @discardableResult
    private static func load() -> Bool {
        if loaded { return true }
        loaded = true
        dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_NOW)
        return NSClassFromString("MBAssessmentModeAssertion") != nil
    }

    /// Called on the main queue whenever the hide in force may have changed, answered or failed, once the
    /// bookkeeping is done: called before it, the first hide's success read as no hide (the review, 2026-11-25).
    static var onChange: (() -> Void)?
    /// What the bar shows hidden now, for what the person sees (the waveform). `activeBase` also counts a request
    /// macOS hasn't answered, which overlapping operations need.
    static var confirmedBase: Set<String>? { assertion == nil ? nil : base }
    /// Retries left for the request macOS hasn't answered yet: a re-submission takes them over.
    private static var pendingRetries = 0
    /// `--check` stands in for Accessibility, which a self-check run doesn't have.
    static var trusted: () -> Bool = { AXIsProcessTrusted() }

    /// `temporary`: a reveal on top of the normal hide; `base` keeps the normal allowlist to restore.
    /// `superseding: false` re-submits what is in force (a launch admission, a Focus change): the reveal or
    /// restore that owns the bar keeps its turn, so it still re-hides when it ends (the audit, 2026-11-25).
    static func allow(bundles: Set<String>, retries: Int = 0, temporary: Bool = false, superseding: Bool = true) {
        load()
        // Without Accessibility hidden icons can't be reached: apply no hide, and drop the one in force.
        guard trusted() else { return invalidate() }
        let targetBase = temporary ? activeBase : bundles
        // An admission replacing a bridge restore dropped its retries, and a failure then left icons shown (the review).
        let budget = superseding || pendingAssertion == nil ? retries : pendingRetries
        if superseding { supersede() }
        release(pendingAssertion)
        pendingAssertion = nil
        let effectiveBundles = bundles.union(launching)
        let generation = generation
        guard let made = activation(effectiveBundles) else { return }
        let inst = made.assertion
        let completion: @convention(block) (NSError?) -> Void = { err in
            DispatchQueue.main.async {
                guard generation == self.generation, pendingAssertion === inst else { return }
                finishActivation(inst, succeeded: err == nil)
                if let err {
                    debugLog("nahd: assessment activate failed: \(err)")
                    if budget > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            guard generation == self.generation else { return }
                            debugLog("nahd: Clock bridge restore retry; \(budget) remaining")
                            restoreBridge(bundles, retries: budget - 1)
                        }
                    } else {
                        bridgeRestore = nil
                    }
                } else {
                    bridgeRestore = nil
                    lastBundles = bundles
                    base = targetBase
                    debugLog("nahd: assessment hide %@", allowlistChange(from: appliedBundles, to: effectiveBundles))
                    appliedBundles = effectiveBundles
                }
                onChange?()
            }
        }
        pendingAssertion = inst
        pendingRetries = budget
        // Launch admissions stay in `launching` only; folded in here they outlived their app and kept `isRevealing` true.
        requestedBundles = bundles
        requestedBase = targetBase
        if let ex = NAHDTrap({ made.activate(completion) }) {
            debugLog("nahd: assessment threw \(ex.name.rawValue): \(ex.reason ?? "")")
            finishActivation(inst, succeeded: false)
            onChange?()
            return
        }
        lastApplied = Date()
        // --check drives this with stand-in assertions; a live Clock monitor would act on real clicks meanwhile.
        if CommandLine.arguments.contains("--check") { return }
        if observer == nil {
            // Focus/DND changes can silently tear the assertion down (same subsystem).
            // Our own activation posts this too, hence the 1.5s self-change window (Thaw's value).
            observer = DistributedNotificationCenter.default().addObserver(
                forName: .init("com.apple.donotdisturb.stateChanged"), object: nil, queue: .main
            ) { _ in reapplyAfterFocusChange() }
        }
        if clockMonitor == nil {
            clockMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { event in
                guard assertion != nil, clockBridge == nil,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      let point = event.cgEvent?.location,
                      point.y <= NSStatusBar.system.thickness + 8,
                      extraItems().contains(where: { $0.isClock && $0.bundleID == "com.apple.MenuBarAgent" && $0.frame.contains(point) }),
                      let bundles = base else { return }
                bridgeClock(at: point, clickedAt: event.timestamp, bundles: bundles)
            }
        }
    }

    /// Focus and Do Not Disturb changes can silently tear the assertion down (same subsystem), so the hide is submitted
    /// again: what is requested, a pending re-hide included. The last confirmed list was the reveal that re-hide was
    /// replacing, and it stayed (the review, 2026-11-25). Our own activation posts the change too, hence the 1.5 s
    /// self-change window (Thaw's value).
    static func reapplyAfterFocusChange(now: Date = Date()) {
        guard clockBridge == nil, assertion != nil, now.timeIntervalSince(lastApplied) > 1.5,
              let current = pendingAssertion != nil ? requestedBundles : lastBundles else { return }
        debugLog("nahd: DND state changed; re-applying assessment hide")
        allow(bundles: current, temporary: true, superseding: false)
    }

    /// Ends an assertion inside the exception boundary: a changed macOS must not crash the app in cleanup either.
    private static func release(_ object: AnyObject?) {
        guard let object else { return }
        if let ex = NAHDTrap({ _ = object.perform(NSSelectorFromString("invalidate")) }) {
            debugLog("nahd: assessment invalidate threw \(ex.name.rawValue): \(ex.reason ?? "")")
        }
    }

    typealias Completion = @convention(block) (NSError?) -> Void
    /// Builds the assertion for `bundles` and its activate call. `--check` swaps in a stand-in
    /// so self-tests run the real bookkeeping without ever reaching MenuBarAgent.
    static var activation: (Set<String>) -> (assertion: AnyObject, activate: (@escaping Completion) -> Void)? = menuBarActivation

    private static func menuBarActivation(_ bundles: Set<String>) -> (assertion: AnyObject, activate: (@escaping Completion) -> Void)? {
        // Built in NAHDTrap.m, where ARC owns them; MenuBarClientCore treats both lists as Swift Arrays (objectAtIndex:).
        guard let made = NAHDAssessment((0...8).map { NSNumber(value: $0) }, Array(bundles)), made.count == 2 else {
            debugLog("nahd: MenuBarClientCore assessment API missing or changed")
            return nil
        }
        let config = made[0] as AnyObject, inst = made[1] as AnyObject
        return (inst, { completion in NAHDActivate(inst, config) { completion($0 as NSError?) } })
    }

    private static var lastBundles: Set<String>?
    private static var requestedBundles: Set<String>?
    private static var requestedBase: Set<String>?
    private static var base: Set<String>?
    private static var lastApplied = Date.distantPast
    private static var observer: Any?
    private static var clockMonitor: Any?
    private static var clockBridge: Timer?
    /// Clock bridge holds the assertion released and will restore `base` itself.
    static var bridging: Bool { clockBridge != nil }
    /// The generation of a bridge's restore, from submission until macOS answers it or its last retry fails.
    private static var bridgeRestore: Int?
    /// Filing waits through it too: a reveal submitted first would replace the restore and its retries.
    static var restoringBridge: Bool { bridgeRestore == generation }

    /// How long an unanswered restore holds filing; MenuBarAgent normally answers in well under a second.
    private static var restoreDeadline: TimeInterval = 5

    private static func restoreBridge(_ bundles: Set<String>, retries: Int) {
        allow(bundles: bundles, retries: retries)
        guard pendingAssertion != nil else { return }
        let restore = generation
        bridgeRestore = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDeadline) {
            guard bridgeRestore == restore, generation == restore else { return }
            debugLog("nahd: bridge restore unanswered after %.0f s; filing resumes", restoreDeadline)
            bridgeRestore = nil
            // Unanswered counts as failed: icons stay shown, and no hide counts as in force (the waveform went).
            if let pending = pendingAssertion { finishActivation(pending, succeeded: false) }
            onChange?()
        }
    }
    /// The normal allowlist while hiding is in force; nil while everything is shown.
    static var activeBase: Set<String>? { pendingAssertion != nil ? requestedBase : (assertion == nil ? nil : base) }
    static var isRevealing: Bool {
        guard let current = pendingAssertion != nil ? requestedBundles : lastBundles, let base = activeBase else { return false }
        return !current.subtracting(base).subtracting(launching).isEmpty
    }
    /// Bumped on every assertion change; async callers compare it to detect being superseded.
    private(set) static var generation = 0

    /// `clickedAt`: the click's own time, on the system-uptime clock.
    private static func bridgeClock(at point: CGPoint, clickedAt: TimeInterval, bundles: Set<String>) {
        invalidate(keepingAdmissions: true)  // the bridge restores the same hide
        debugLog("nahd: Clock bridge released assessment")
        var ticks = 0
        var opened = false
        // Notification Center is below status-window level, unlike item menus.
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            ticks += 1
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first?.processIdentifier
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            let visible = pid != nil && windows.contains {
                ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 21
            }
            if visible {
                if !opened { debugLog("nahd: Clock bridge Notification Center opened") }
                opened = true
            } else if shouldRestoreClock(visible: visible, opened: opened, ticks: ticks) {
                debugLog("nahd: Clock bridge restoring assessment (\(opened ? "closed" : "open timed out"))")
                // Direct activation bypasses the DND observer's anti-flap window.
                restoreBridge(bundles, retries: 2)
            } else if ticks == 4 {
                // Global monitors cannot consume the original click; replay once only if it was lost. Lifting the hide
                // moves the Clock, so click where it is now, and not after the person clicked again (the audit, 2026-11-25).
                let clock = extraItems().first { $0.isClock && $0.bundleID == "com.apple.MenuBarAgent" }
                let center = clock.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
                let reaches = clock.map { routes(extrasHit(at: CGPoint(x: $0.frame.midX, y: $0.frame.midY)), to: $0) } ?? false
                // Read last, after the slow accessibility reads above, just before the click (the second review).
                let clickedSince = clickedAgain(sinceLast: [CGEventType.leftMouseDown, .rightMouseDown].map {
                    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
                }, elapsed: ProcessInfo.processInfo.systemUptime - clickedAt)
                if let center, reaches, !clickedSince {
                    debugLog("nahd: Clock bridge replaying click")
                    ClickForwarder.click(at: center)
                } else {
                    debugLog("nahd: Clock bridge skipped its replay (clock found: %d, clicked since: %d)", clock == nil ? 0 : 1, clickedSince ? 1 : 0)
                }
            }
        }
        clockBridge = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Lifts the hide so macOS draws its own Now Playing, as a Clock click does, and restores it once the
    /// pointer has left the top of the screen. Every hidden icon shows meanwhile.
    /// shortcut: "the top 200 pt" stands for the bar and the activity's open panel, whose size on 27.3 is
    /// unmeasured; switch to the panel's window once it has been observed.
    static func bridgeNowPlaying(done: @escaping () -> Void) {
        guard assertion != nil, clockBridge == nil, let bundles = base else { return }
        invalidate(keepingAdmissions: true)
        debugLog("nahd: Now Playing bridge released assessment")
        var ticks = 0, away = 0
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            ticks += 1
            let pointer = NSEvent.mouseLocation
            let near = NSScreen.screens.contains { $0.frame.contains(pointer) && pointer.y > $0.frame.maxY - 200 }
            away = near ? 0 : away + 1
            guard shouldRestoreNowPlaying(away: away, ticks: ticks) else { return }
            debugLog("nahd: Now Playing bridge restoring assessment after %d ticks", ticks)
            restoreBridge(bundles, retries: 2)
            done()
        }
        clockBridge = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Half-second ticks: at least 3 s, then until the pointer has been away for 3 s, and never past a minute.
    static func shouldRestoreNowPlaying(away: Int, ticks: Int) -> Bool {
        ticks >= 6 && (away >= 6 || ticks >= 120)
    }

    /// Whether a click came after the one `elapsed` seconds ago, from each button's time since its last press. A fixed
    /// 0.9 s look-back missed a second click 50 ms after the first (the review, 2026-11-25).
    static func clickedAgain(sinceLast: [TimeInterval], elapsed: TimeInterval) -> Bool {
        sinceLast.contains { $0 < elapsed - 0.02 }  // both read the same event clock; 20 ms covers rounding
    }

    static func shouldRestoreClock(visible: Bool, opened: Bool, ticks: Int) -> Bool {
        !visible && (opened || ticks >= 12)
    }

    /// Un-hide just these apps on top of what's already visible. Un-hiding everything
    /// overflows a narrow bar and macOS collapses the target behind its « chevron.
    static func reveal(_ bundles: Set<String>) {
        guard let current = pendingAssertion != nil ? requestedBundles : lastBundles,
              assertion != nil || pendingAssertion != nil, !bundles.isEmpty else { return }
        allow(bundles: current.union(bundles), temporary: true)
    }

    /// Allowed (via `launching`) before its item registers, or macOS drops the item; not a reveal.
    static func admitLaunchingBundle(_ bundle: String) {
        launching.insert(bundle)
        guard activeBase != nil, !bridging,
              let current = pendingAssertion != nil ? requestedBundles : lastBundles else { return }
        allow(bundles: current, temporary: true, superseding: false)
    }

    static func finishLaunchingBundles(_ bundles: Set<String>) {
        launching.subtract(bundles)
    }

    static func pruneLaunchingBundles(_ bundles: Set<String>) {
        launching.formIntersection(bundles)
    }

    static func shutdown() {
        invalidate()
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        if let clockMonitor { NSEvent.removeMonitor(clockMonitor) }
        observer = nil
        clockMonitor = nil
    }

    /// End a `reveal`: back to the normal allowlist in one re-layout.
    static func restoreBase() {
        guard !bridging, let base else { return }
        allow(bundles: base)
    }

    /// `keepingAdmissions`: the same hide comes back (Clock bridge), so apps admitted before must stay allowed.
    static func invalidate(keepingAdmissions: Bool = false) {
        supersede()
        release(pendingAssertion)
        pendingAssertion = nil
        release(assertion)
        assertion = nil
        if !keepingAdmissions { launching.removeAll() }
        appliedBundles = nil
        onChange?()
    }

    /// The allowlist in force, for logging only what each change adds or removes.
    private static var appliedBundles: Set<String>?

    /// "allowing 26 (+[a] -[b])"; the full list only when hiding starts from nothing.
    static func allowlistChange(from old: Set<String>?, to new: Set<String>) -> String {
        guard let old else { return "allowing \(new.count): \(new.sorted())" }
        let added = new.subtracting(old).sorted(), removed = old.subtracting(new).sorted()
        if added.isEmpty && removed.isEmpty { return "allowing \(new.count) (unchanged)" }
        return "allowing \(new.count) (" + [added.isEmpty ? nil : "+\(added)", removed.isEmpty ? nil : "-\(removed)"]
            .compactMap { $0 }.joined(separator: " ") + ")"
    }

    private static func supersede() {
        generation += 1
        clockBridge?.invalidate()
        clockBridge = nil
    }

    private static func finishActivation(_ instance: AnyObject, succeeded: Bool) {
        guard pendingAssertion === instance else { return }
        pendingAssertion = nil
        if succeeded {
            let previous = assertion
            assertion = instance
            release(previous)
        } else {
            release(instance)
        }
    }

    /// Hand-off bookkeeping with stand-ins; never reaches MenuBarAgent.
    static func checkHandOff() {
        let a = FakeAssertion(), b = FakeAssertion(), c = FakeAssertion()
        assertion = a
        pendingAssertion = b
        finishActivation(b, succeeded: false)
        check(assertion === a && a.released == 0 && b.released == 1, "failure keeps active hide")
        pendingAssertion = c
        finishActivation(b, succeeded: true)
        check(assertion === a && pendingAssertion === c, "stale completion cannot replace state")
        finishActivation(c, succeeded: true)
        check(assertion === c && a.released == 1 && c.released == 0, "success replaces active hide")
        let d = FakeAssertion(); pendingAssertion = d
        let g = generation
        invalidate()
        check(c.released == 1 && d.released == 1 && assertion == nil && pendingAssertion == nil && generation == g + 1,
                     "invalidate releases everything")
        finishActivation(d, succeeded: true)
        check(c.released == 1, "answer after invalidate is a no-op")
    }

    /// Relaunch path (Air log 2026-11-05: Rex stayed visible 07:13 to 09:06) with a stand-in activation.
    @MainActor static func checkLaunchAdmissions() async {
        let real = activation, realTrust = trusted
        trusted = { true }
        var changes = 0
        var seen: [Set<String>?] = []
        onChange = { changes += 1; seen.append(confirmedBase) }
        var applied: [Set<String>] = []
        activation = { bundles in
            applied.append(bundles)
            return (FakeAssertion(), { completion in completion(nil) })
        }
        func settle() async { try? await Task.sleep(nanoseconds: 20_000_000) }  // completions hop through the main queue
        allow(bundles: ["base"]); await settle()
        check(activeBase == ["base"] && !isRevealing, "plain hide")
        // What the waveform reads inside the notice (the review, 2026-11-25): the first hide read as none.
        check(seen.last == ["base"], "the change notice comes after the hide is recorded: \(seen)")
        check(observer == nil && clockMonitor == nil, "--check installs no live Clock or Focus monitor")
        admitLaunchingBundle("quits.early"); await settle()
        check(applied.last == ["base", "quits.early"], "a launching app is allowed before its item registers")
        check(!isRevealing, "an admission is not a reveal")
        pruneLaunchingBundles([])  // it quit before its item was filed
        check(!isRevealing, "a quit admission must not block re-hiding later launches")
        admitLaunchingBundle("relaunched"); await settle()
        check(applied.last == ["base", "relaunched"], "the quit admission is dropped at the next change")
        reveal(["clicked"]); await settle()
        check(isRevealing && applied.last == ["base", "relaunched", "clicked"], "a click-through reveal still counts")
        finishLaunchingBundles(["relaunched"]); restoreBase(); await settle()
        check(!isRevealing && applied.last == ["base"], "re-hide returns to the base allowlist")
        // An app launched while a reveal photographs an icon (the audit, 2026-11-25): the admission took the
        // reveal over, its owner gave up its re-hide, and the icon stayed shown with filing held.
        reveal(["shot"]); await settle()
        let owner = generation
        admitLaunchingBundle("late"); await settle()
        check(generation == owner && isRevealing && applied.last == ["base", "shot", "late"], "an admission leaves a reveal to its owner")
        restoreBase(); await settle()
        check(!isRevealing && applied.last == ["base", "late"], "the owner's re-hide keeps the admission")
        finishLaunchingBundles(["late"])
        // Accessibility turned off while icons are hidden: any later hide request drops the hide instead.
        trusted = { false }
        let submitted = applied.count
        reveal(["clicked"])
        check(activeBase == nil && applied.count == submitted, "without Accessibility a hide request drops the hide")
        trusted = { true }
        allow(bundles: ["base"]); await settle()
        // The Clock bridge drops the hide and restores it; an app admitted before (unlisted, or still launching)
        // was hidden by the restore and gone from both the bar and the drop-down.
        admitLaunchingBundle("unlisted"); await settle()
        invalidate(keepingAdmissions: true)
        allow(bundles: ["base"]); await settle()
        check(applied.last == ["base", "unlisted"], "admissions survive a Clock bridge: \(applied.last ?? [])")
        invalidate()
        allow(bundles: ["base"]); await settle()
        check(applied.last == ["base"], "a full recapture starts from no admissions")
        // A Clock or Now Playing bridge's restore holds filing until macOS answers it, retries included.
        var answer: Completion?
        activation = { bundles in
            applied.append(bundles)
            return (FakeAssertion(), { answer = $0 })
        }
        let failure = NSError(domain: "check", code: 1)
        // Focus changed while a re-hide waited for macOS (the review, 2026-11-25): re-applying the last confirmed list
        // put the reveal back, and the icon stayed shown with filing held.
        invalidate(); allow(bundles: ["base"]); answer?(nil); await settle()
        reveal(["shot"]); answer?(nil); await settle()
        restoreBase()
        reapplyAfterFocusChange(now: Date().addingTimeInterval(2))
        check(applied.last == ["base"], "Focus re-applies the pending re-hide, not the reveal: \(applied.last ?? [])")
        answer?(nil); await settle()
        check(!isRevealing && confirmedBase == ["base"], "the bar ends hidden as the re-hide asked")
        invalidate(keepingAdmissions: true)
        let attempts = applied.count
        restoreBridge(["base"], retries: 1)
        check(restoringBridge && !bridging, "a submitted restore still holds filing")
        answer?(failure); await settle()
        check(restoringBridge, "a failed attempt with a retry left still holds")
        try? await Task.sleep(nanoseconds: 350_000_000)  // the retry comes 0.3 s later
        check(restoringBridge && applied.count == attempts + 2, "the retry holds too")
        answer?(nil); await settle()
        check(!restoringBridge && activeBase == ["base"], "an answered restore releases filing")
        restoreBridge(["base"], retries: 0)
        answer?(failure); await settle()
        check(!restoringBridge, "a failed last attempt releases filing")
        restoreBridge(["base"], retries: 2)
        allow(bundles: ["base", "newer"])
        check(!restoringBridge, "a newer hide replaces the restore and releases filing")
        // An app launched while a bridge restore waited (the review): its re-submission dropped the restore's retries,
        // and a failure then left every icon shown.
        invalidate(keepingAdmissions: true)
        restoreBridge(["base"], retries: 2)
        admitLaunchingBundle("arriving")
        let carried = applied.count
        answer?(failure); await settle()
        try? await Task.sleep(nanoseconds: 350_000_000)
        check(applied.count == carried + 1 && restoringBridge, "an admission keeps the restore's retries")
        answer?(nil); await settle()
        check(!restoringBridge && confirmedBase == ["base"], "the retried restore hides again")
        finishLaunchingBundles(["arriving"])
        // One macOS never answers holds filing only until its deadline (5 s; 50 ms here).
        restoreDeadline = 0.05
        invalidate(keepingAdmissions: true)  // as the bridge did
        restoreBridge(["base"], retries: 2)
        try? await Task.sleep(nanoseconds: 30_000_000)
        check(restoringBridge && activeBase == ["base"], "an unanswered restore holds filing until its deadline")
        let before = changes
        try? await Task.sleep(nanoseconds: 200_000_000)
        // The waveform showed while no hide was in force, and clicking it did nothing.
        check(!restoringBridge && activeBase == nil && changes > before,
              "an unanswered restore releases filing at its deadline and counts as failed")
        restoreDeadline = 5
        shutdown()
        activation = real
        trusted = realTrust
        onChange = nil
        check(allowlistChange(from: nil, to: ["b", "a"]) == "allowing 2: [\"a\", \"b\"]", "first hide lists everything")
        check(allowlistChange(from: ["a", "b"], to: ["a", "c"]) == "allowing 2 (+[\"c\"] -[\"b\"])", "later changes list only the difference")
        check(allowlistChange(from: ["a"], to: ["a"]) == "allowing 1 (unchanged)", "re-apply")
        print("launch admission self-check OK: admit, quit, relaunch, reveal, re-hide, admission mid-reveal, lost trust, log diff, bridge restore hold")
    }
}

private final class FakeAssertion: NSObject {
    var released = 0
    @objc func invalidate() { released += 1 }
}
