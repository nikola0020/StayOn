import AppKit
import IOKit.hidsystem

/// Locks the keyboard so it can be cleaned, and covers the screen to say so and to offer the way out.
///
/// The cover also does part of the work. Letters, digits and punctuation can only be blocked by an app that is allowed
/// to watch everything you type, and StayOn shouldn't be. So those still arrive, in the cover, which ignores them.
final class KeyboardLock: NSObject, NSWindowDelegate {
    private let keyBlock = KeyBlock()
    private var isLocked = false
    private var covers: [Cover] = []
    private var idleCheck: Timer?

    override init() {
        super.init()
        // Never leave someone at the login window with a keyboard that doesn't work.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(unlock), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(unlock), name: .init("com.apple.screenIsLocked"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func lock() {
        if isLocked { return }
        guard keyBlock.take() else { return NSSound.beep() }
        isLocked = true
        cover()
        // The way out is a click. Someone who can't click, or forgot about it, gets the keyboard back by waiting.
        idleCheck = .scheduledTimer(withTimeInterval: 5, repeats: true) { [unowned self] _ in
            let anyInput = CGEventType(rawValue: ~0)!
            if CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) > 300 { unlock() }
        }
    }

    @objc func unlock() {
        guard isLocked else { return }
        isLocked = false
        idleCheck?.invalidate()
        keyBlock.release()
        uncover()
    }

    private func cover() {
        covers = NSScreen.screens.map { Cover($0, target: self, action: #selector(unlock)) }
        for cover in covers {
            cover.delegate = self
            cover.alphaValue = 0
            cover.orderFrontRegardless()
            cover.animator().alphaValue = 1
        }
        covers.first?.makeKey()
    }

    private func uncover() {
        let old = covers
        covers = []
        NSAnimationContext.runAnimationGroup { _ in
            for cover in old { cover.animator().alphaValue = 0 }
        } completionHandler: {
            for cover in old { cover.orderOut(nil) }
        }
    }

    @objc private func screensChanged() {
        guard isLocked else { return }
        uncover()
        cover()
        if covers.isEmpty { unlock() } // nothing left to click on
    }

    /// Another app came to the front, so take the letters back before they get typed into it.
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            if isLocked, !covers.contains(where: \.isKeyWindow) { covers.first?.makeKeyAndOrderFront(nil) }
        }
    }
}

/// Covers one screen while the keyboard is locked.
private final class Cover: NSPanel {
    init(_ screen: NSScreen, target: AnyObject, action: Selector) {
        // A panel that doesn't activate StayOn can still get the keys, and afterwards the app you were in has them again.
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Keyboard Locked"
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = .black
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        let icon = NSImageView(image: NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 52, weight: .light)
        icon.contentTintColor = .secondaryLabelColor
        let headline = NSTextField(labelWithString: title)
        headline.font = .systemFont(ofSize: 26, weight: .semibold)
        let detail = NSTextField(labelWithString: "You can clean it now. Everything keeps running.")
        detail.font = .systemFont(ofSize: 14)
        detail.textColor = .secondaryLabelColor
        let button = UnlockButton(title: "Unlock", target: target, action: action)

        let stack = NSStackView(views: [icon, headline, detail, button])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(16, after: icon)
        stack.setCustomSpacing(32, after: detail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: contentView!.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView!.centerYAnchor),
        ])
    }

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if ![.keyDown, .keyUp, .flagsChanged].contains(event.type) { super.sendEvent(event) }
    }
}

private final class UnlockButton: NSButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        wantsLayer = true
        layer!.backgroundColor = .white
        layer!.cornerRadius = 10
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var title: String {
        didSet { attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.black]) }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 132, height: 40) }

    // On a second screen the first click would otherwise only select the window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Makes every key do nothing, except the letters, digits and punctuation that macOS wants a permission for.
///
/// This is macOS's own key remapping, the same as in `hidutil`, with nothing as the new key. It is the last step before
/// a key press reaches any app or shortcut, but it also outlives the app that set it. So just like SleepBlock it belongs
/// to a process of its own, which is StayOn started a second time. That one puts everything back once the pipe from the
/// first closes, however that one ends. And at the latest a restart of the Mac does.
final class KeyBlock {
    private static let argument = "--block-keys"
    private static let property = kIOHIDUserKeyUsageMapKey as CFString

    /// All the keys that do something, by the codes keyboards send for them. The first half of a code is its category.
    private static let keys: [UInt64] = [
        0x7_0000_0028...0x7_0000_002C, // Return, Esc, Delete, Tab and Space
        0x7_0000_0039...0x7_0000_0053, // Caps Lock, F1 to F12, Home, End and the arrows
        0x7_0000_0058...0x7_0000_0058, // Enter on the number pad
        0x7_0000_0065...0x7_0000_0066, // the menu key of PC keyboards, and power
        0x7_0000_0068...0x7_0000_00E7, // F13 to F24, language keys, and the likes of Shift and Command
        0x1_0000_0081...0x1_0000_00B7, // sleep, Do Not Disturb
        0xC_0000_0030...0xC_0000_02FF, // power, sound, play, Spotlight, Dictation, the globe
        0xFF_0000_0001...0xFF_0000_0009, // fn, and brightness on Apple keyboards
        0xFF01_0000_0001...0xFF01_0000_0030, // Mission Control, and brightness on other Apple keyboards
    ].flatMap { Array($0) }

    private var owner: Process?
    private var input = Pipe()
    private var output = Pipe()

    /// Returns once the keys are blocked, or false if that didn't work.
    func take() -> Bool {
        release()
        let process = Process()
        (input, output) = (Pipe(), Pipe())
        process.executableURL = Bundle.main.executableURL
        process.arguments = [Self.argument]
        process.standardInput = input
        process.standardOutput = output
        guard (try? process.run()) != nil else { return false }
        owner = process
        return !output.fileHandleForReading.availableData.isEmpty
    }

    func release() {
        guard owner != nil else { return }
        try? input.fileHandleForWriting.close()
        _ = try? output.fileHandleForReading.readToEnd() // returns once the keys are back
        owner = nil
    }

    /// What the second process does, and all it does.
    static func holdIfAsked() {
        guard CommandLine.arguments.contains(argument) else { return }
        for ending in [SIGHUP, SIGINT, SIGTERM, SIGPIPE] { signal(ending, SIG_IGN) }

        let system = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let devices = IOHIDEventSystemClientCopyServices(system) as? [IOHIDServiceClient] ?? []
        let nothing = keys.map { [source: $0, "HIDKeyboardModifierMappingDst": 0] }

        // Some people have remapped keys themselves, so remember what every keyboard had.
        var before: [(keyboard: IOHIDServiceClient, map: [[String: UInt64]])] = []
        for device in devices where IOHIDServiceClientConformsTo(device, 1, 6) != 0 || IOHIDServiceClientConformsTo(device, 12, 1) != 0 {
            let map = IOHIDServiceClientCopyProperty(device, property) as? [[String: UInt64]] ?? []
            // A map with letters in it couldn't be put back without the permission, so leave that keyboard to the cover.
            if map.contains(where: { needsPermission($0[source] ?? 0) }) { continue }
            before.append((device, map == nothing ? [] : map))
            IOHIDServiceClientSetProperty(device, property, nothing as CFArray)
        }

        print("on")
        fflush(stdout)
        _ = readLine() // nothing ever comes, this returns when the pipe closes

        for (keyboard, map) in before { IOHIDServiceClientSetProperty(keyboard, property, map as CFArray) }
        exit(0)
    }

    private static let source = "HIDKeyboardModifierMappingSrc"

    private static func needsPermission(_ key: UInt64) -> Bool { key >> 32 == 7 && key & 0xFFFF_FFFF < 0x68 && !keys.contains(key) }
}
