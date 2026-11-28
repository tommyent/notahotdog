import AppKit

if CommandLine.arguments.contains("--check") {
    Task { @MainActor in
        runSelfCheck()
        await checkOwnershipSweep()
        await checkFilingHold()
        await checkCaptureDeadline()
        await AssessmentHide.checkLaunchAdmissions()
        exit(0)
    }
    dispatchMain()
}

if let i = CommandLine.arguments.firstIndex(of: "--dump-app"), i + 1 < CommandLine.arguments.count {
    print("accessibility=\(AXIsProcessTrusted())")
    for app in NSRunningApplication.runningApplications(withBundleIdentifier: CommandLine.arguments[i + 1]) {
        print("pid=\(app.processIdentifier) policy=\(app.activationPolicy.rawValue) finishedLaunching=\(app.isFinishedLaunching)")
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var extras: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, "AXExtrasMenuBar" as CFString, &extras)
        print("AXExtrasMenuBar result=\(result.rawValue) value=\(String(describing: extras)) owns=\(ownsMenuBarExtras(app.processIdentifier))")
        dumpAXTree(pid: app.processIdentifier)
    }
    exit(0)
}

if CommandLine.arguments.contains("--dump") {
    print("mode=assessment assessment=\(AssessmentHide.available)")
    print("accessibility=\(AXIsProcessTrusted())")
    for screen in NSScreen.screens {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        print("display=\(id) AppKit=\(screen.frame) CG=\(CGDisplayBounds(id))")
    }
    for agent in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent") {
        let element = AXUIElementCreateApplication(agent.processIdentifier)
        var children: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
        print("MenuBarAgent pid=\(agent.processIdentifier) childrenResult=\(result.rawValue) children=\(String(describing: children))")
    }
    print("ax extras:")
    dumpExtraTree()
    for w in extraItems() {
        print("  \(w.label ?? "-") [\(w.appName)] pid=\(w.pid) bid=\(w.bundleID ?? "-") \(Int(w.frame.minX)),\(Int(w.frame.minY)) \(Int(w.frame.width))x\(Int(w.frame.height))")
    }
    exit(0)
}

// `--snap <dir>`: write the composite crops the drop-down would show, as PNGs. Exits 1 if one can't be written.
if let i = CommandLine.arguments.firstIndex(of: "--snap"), i + 1 < CommandLine.arguments.count {
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
    do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
        FileHandle.standardError.write(Data("snap: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    let extras = extraItems()
    Task {
        let shots = await captureExtrasFromMenuBar(extras, trigger: "snap")
        // Icons listed but none photographed (no Screen Recording, or no answer) is a failure too.
        var failed = !extras.isEmpty && shots.isEmpty
        if failed { FileHandle.standardError.write(Data("snap: \(extras.count) icons listed, none photographed\n".utf8)) }
        for (id, img) in shots {
            let name = extras.first { $0.id == id }?.appName ?? "Extra"
            // The ID keeps two items with one name apart; a label can hold "/" or ":".
            let file = dir.appendingPathComponent("\(id) \(name.prefix(20).replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)).png")
            do {
                guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                try png.write(to: file)
                print(file.lastPathComponent, img.size, cg.width, cg.height)
            } catch {
                FileHandle.standardError.write(Data("snap: \(file.lastPathComponent): \(error.localizedDescription)\n".utf8))
                failed = true
            }
        }
        exit(failed ? 1 : 0)
    }
    dispatchMain()
}

// With debug logging on, NSLog lands here; keeps debugging possible without terminal-launching,
// which would misattribute TCC permissions to the terminal.
if debugLogging {
    freopen(("\(NSHomeDirectory())/Library/Logs/NotAHotDog.log" as NSString).utf8String, "a", stderr)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
