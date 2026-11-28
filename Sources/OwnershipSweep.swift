import Foundation

struct OwnershipAnswer: Sendable {
    let pid: pid_t
    let owns: Bool?
}

/// The cached UI is presented synchronously; AX work can never hold its show call.
@MainActor
func showThenReconcile(show: () -> Void,
                       candidates: () -> [pid_t],
                       sweep: @escaping @Sendable ([pid_t]) -> [OwnershipAnswer],
                       update: @escaping ([OwnershipAnswer]) async -> Void) -> Task<Void, Never> {
    show()
    let pids = candidates()
    let worker = Task.detached(priority: .utility) { sweep(pids) }
    return Task {
        await withTaskCancellationHandler {
            let answers = await worker.value
            guard !Task.isCancelled else { return }
            await update(answers)
        } onCancel: {
            worker.cancel()
        }
    }
}

/// Every pending app the sweep has no answer for. Capped at the 32 lowest PIDs, the first open after login
/// (Air, 2026-11-23: 77 eligible) left out BlockBlock Helper (43rd) and Superwhisper (50th). Probes answer in
/// milliseconds (32 in 0.1–0.6 s in the Air's debug log) and give up at 0.15 s, and answered apps drop out,
/// so a sweep stays bounded by the apps running.
func ownershipCandidates(running: [(pid: pid_t, bundleID: String?)], pending: Set<pid_t>, answered: Set<pid_t>) -> [pid_t] {
    running.filter { $0.bundleID != nil && $0.bundleID != ownBundleID && pending.contains($0.pid) && !answered.contains($0.pid) }
        .map(\.pid)
}

/// Waits while filing is held by a recapture, a reveal or a Clock or Now Playing bridge. Most end within
/// seconds, but a click-through or the Clock bridge lasts while its menu is open: give up after a minute.
@MainActor func waitWhileFilingHeld(_ held: () -> Bool, interval: UInt64 = 500_000_000) async {
    for _ in 0..<120 {
        guard held(), !Task.isCancelled else { return }
        try? await Task.sleep(nanoseconds: interval)
    }
}

/// The menu-bar observer's looks at a burst of creations. `take` reads and clears "an item appeared"; `file`
/// says whether it filed anything. Creations were dropped while filing was held and during a look; now a look
/// waits out the hold, and creations during a look get another. Our own reveal posts creations too, so
/// another look follows only a look that filed something: an item that never appears can't keep revealing.
@MainActor func fileBarChanges(take: () -> Bool, held: () -> Bool, file: () async -> Bool,
                               interval: UInt64 = 500_000_000) async {
    while true {
        await waitWhileFilingHeld(held, interval: interval)
        // Retired (cancelled) by recovery: creations from now on belong to the replacement look.
        guard !Task.isCancelled, take(), await file() else { return }
    }
}

/// The menu-bar observer's looks and the sweep's wait, with a stand-in hold and filing pass: no menu bar.
@MainActor
func checkFilingHold() async {
    let tick: UInt64 = 1_000_000
    // Superwhisper at login (Air, 2026-11-23): its item appeared while the first recapture still ran.
    var holds = 3, changed = true, files = 0
    await fileBarChanges(take: { defer { changed = false }; return changed }, held: { holds -= 1; return holds >= 0 }, file: {
        check(holds < 0, "the look files only once the recapture is over")
        files += 1
        return true
    }, interval: tick)
    check(files == 1, "an item that appeared during a recapture is filed once it ends: \(files) looks")
    // B registers while the look for A reveals A: B gets a look of its own.
    changed = true; files = 0
    await fileBarChanges(take: { defer { changed = false }; return changed }, held: { false }, file: {
        files += 1
        if files == 1 { changed = true }
        return true
    }, interval: tick)
    check(files == 2, "an item that appeared during a look gets another look: \(files)")
    // Our own reveal posts creations too: a look that files nothing ends the chain (stand-in stops at 5).
    changed = true; files = 0
    await fileBarChanges(take: { defer { changed = false }; return changed }, held: { false }, file: {
        files += 1
        changed = files < 5
        return false
    }, interval: tick)
    check(files == 1, "a look that files nothing is not repeated: \(files)")
    // A hold that won't end (a stranded reveal) is waited out for at most 120 looks, then filing gives up.
    var looks = 0
    changed = true; files = 0
    await fileBarChanges(take: { defer { changed = false }; return changed }, held: { looks += 1; return looks <= 200 }, file: {
        files += 1
        return false
    }, interval: tick)
    check(looks == 120 && files == 1, "a long hold ends the wait after a minute: \(looks) looks, \(files) passes")
    // Recovery retires the observer mid-look (its screenshot may never return): a creation after that belongs
    // to the replacement look, so the retired one must not take it.
    changed = true; files = 0
    let retired = Task { @MainActor in
        await fileBarChanges(take: { defer { changed = false }; return changed }, held: { false }, file: {
            files += 1
            guard files == 1 else { return false }  // a second look here is the bug; stop the stand-in
            withUnsafeCurrentTask { $0?.cancel() }  // restoreItems or a recapture retires it here
            changed = true
            return true
        }, interval: tick)
    }
    await retired.value
    check(files == 1 && changed, "a retired look stops and leaves new creations to its replacement: \(files)")
    print("filing hold self-check OK: recapture, look during a look, no-progress stop, endless hold, retired look")
}

@MainActor
func checkOwnershipSweep() async {
    // The first open after login (Air, 2026-11-23): 77 eligible apps, BlockBlock Helper 43rd and Superwhisper
    // 50th by PID. Plus one with no bundle ID, our own process, one not pending and one already answered.
    let eligible = (1...77).map { (pid: pid_t(1000 + $0), bundleID: Optional("app.\($0)")) }
    let running = eligible + [(pid: 2000, bundleID: nil), (pid: 2001, bundleID: ownBundleID)]
    let picked = ownershipCandidates(running: running, pending: Set(running.map(\.pid)).subtracting([1001]), answered: [1002])
    check(picked.contains(1043) && picked.contains(1050), "every pending app is probed, not the 32 lowest PIDs")
    check(Set(picked) == Set(eligible.map(\.pid)).subtracting([1001, 1002]), "only pending, unanswered apps with a bundle ID")
    let gate = DispatchSemaphore(value: 0)
    var visible = false
    var updated = false
    let task = showThenReconcile(show: { visible = true }, candidates: { [123] }, sweep: { pids in
        // Simulate a responder that cannot finish until the test releases it.
        gate.wait()
        return [OwnershipAnswer(pid: pids[0], owns: true)]
    }, update: { answers in
        check(visible && answers.first?.owns == true, "late ownership updates the shown panel")
        updated = true
    })
    check(visible && !updated, "show does not wait for AX")
    try? await Task.sleep(nanoseconds: 50_000_000)
    check(visible && !updated, "hung responder does not block the main actor")
    gate.signal()
    await task.value
    check(updated, "late result delivered")

    let cancelled = showThenReconcile(show: {}, candidates: { [] }, sweep: { _ in
        gate.wait()
        return []
    }, update: { _ in fail("cancelled result must not reopen a panel") })
    cancelled.cancel()
    gate.signal()
    await cancelled.value
    print("ownership sweep self-check OK")
}
