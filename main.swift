import AppKit
import ServiceManagement

/// A menu row with a label and an on/off switch.
final class SwitchRow: NSView {
    private let toggle = NSSwitch()
    private let noteLabel = NSTextField(labelWithString: "")

    var isOn: Bool {
        get { toggle.state == .on }
        set { toggle.state = newValue ? .on : .off }
    }

    /// A small second line, for when the switch is on but can't have any effect right now.
    var note: String? {
        didSet {
            noteLabel.stringValue = note ?? ""
            noteLabel.isHidden = note == nil
            frame.size.height = fittingSize.height
        }
    }

    init(_ title: String, symbol: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        icon.symbolConfiguration = .preferringMonochrome()
        icon.contentTintColor = .labelColor
        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)
        noteLabel.font = .menuFont(ofSize: NSFont.smallSystemFontSize)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.isHidden = true
        let text = NSStackView(views: [label, noteLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        toggle.controlSize = .small
        toggle.target = target
        toggle.action = action
        toggle.setAccessibilityLabel(title)

        for view in [icon, text, toggle] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // The offsets line the icon and label up with the standard menu item below.
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 37),
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 23.5),
            icon.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            toggle.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 24),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        frame.size = fittingSize
        autoresizingMask = .width
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // A menu never becomes the active window, so without this the switches are drawn grey even when on.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.becomeKey()
    }

    // The whole row is the click target, not just the small switch.
    override func mouseUp(with event: NSEvent) { toggle.performClick(nil) }
}

/// A line of information: what it is on the left, how it is right now on the right.
final class StatusRow: NSView {
    private let valueLabel = NSTextField(labelWithString: "")
    private let text: KeyPath<Status, String?>

    init(_ title: String, _ text: KeyPath<Status, String?>) {
        self.text = text
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)
        label.textColor = .secondaryLabelColor
        // Digits of equal width keep the text still while the numbers change.
        valueLabel.font = .monospacedDigitSystemFont(ofSize: label.font!.pointSize, weight: .regular)

        for view in [label, valueLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 37),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 24),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        ])
        frame.size = fittingSize
        autoresizingMask = .width
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(from status: Status) {
        let value = status[keyPath: text]
        valueLabel.stringValue = value ?? ""
        enclosingMenuItem?.isHidden = value == nil
        frame.size.width = max(frame.width, fittingSize.width)
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let power = Power()
    private let status: Status
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private lazy var screenRow = SwitchRow("Keep Screen On", symbol: "display", target: self, action: #selector(screenSwitched))
    private lazy var lidRow = SwitchRow("Stay Awake with Lid Closed", symbol: "laptopcomputer", target: self, action: #selector(lidSwitched))
    private lazy var loginRow = SwitchRow("Open at Login", symbol: "power", target: self, action: #selector(loginSwitched))
    private let nowRows = [StatusRow("Time On", \.timeOn), StatusRow("CPU Temperature", \.temperature), StatusRow("Battery", \.battery)]
    private let lidCloseRows = [StatusRow("Last Lid Close", \.lastLidClose), StatusRow("Highest Temperature", \.highestTemperature), StatusRow("Battery", \.batteryChange)]
    private let lidCloseSeparator = NSMenuItem.separator()
    /// Keeps the status rows current while the menu is open.
    private var ticker: Timer?

    override init() {
        status = Status(of: power)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.items = [item(screenRow), item(lidRow), .separator()] + nowRows.map(item)
            + [lidCloseSeparator] + lidCloseRows.map(item) + [.separator(), item(loginRow)]
        menu.addItem(withTitle: "Quit StayOn", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        menu.delegate = self
        statusItem.menu = menu

        power.onChange = { [unowned self] in
            updateIcon()
            status.update()
            if ticker != nil { updateStatusRows() }
        }
        power.start()

        // It lives in the menu bar, so come back after a restart unless that gets switched off in the menu.
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            try? SMAppService.mainApp.register()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        power.stop()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        power.refresh()
        screenRow.isOn = power.keepScreenOn
        lidRow.isOn = power.stayAwakeWithLidClosed
        lidRow.note = power.stayAwakeWithLidClosed ? power.pauseReason : nil
        loginRow.isOn = SMAppService.mainApp.status == .enabled
        updateStatusRows()
    }

    func menuWillOpen(_ menu: NSMenu) {
        ticker = Timer(timeInterval: 1, repeats: true) { [unowned self] _ in updateStatusRows() }
        RunLoop.main.add(ticker!, forMode: .common) // the default mode is on hold while a menu is open
    }

    func menuDidClose(_ menu: NSMenu) {
        ticker?.invalidate()
        ticker = nil
    }

    private func updateStatusRows() {
        for row in nowRows + lidCloseRows { row.update(from: status) }
        lidCloseSeparator.isHidden = status.lastLidClose == nil
    }

    private func item(_ row: NSView) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = row
        return item
    }

    private func updateIcon() {
        let symbol = power.isSleepBlocked ? "cup.and.heat.waves.fill"
            : power.keepScreenOn ? "cup.and.saucer.fill"
            : "cup.and.saucer"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "StayOn")
    }

    @objc private func screenSwitched() {
        power.keepScreenOn = screenRow.isOn
    }

    @objc private func lidSwitched() {
        let on = lidRow.isOn
        // Changing the system setting blocks for a moment, so let the switch finish moving first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
            power.stayAwakeWithLidClosed = on
            if on && !power.stayAwakeWithLidClosed { askForPermission() }
        }
    }

    /// First use of the lid switch, or its permission was removed.
    private func askForPermission() {
        menu.cancelTracking()
        // Wait for the menu to be gone, otherwise it stays on screen behind the password prompt.
        RunLoop.main.perform(inModes: [.default]) { [self] in
            let permission = SleepBlock.askForPermission()
            if permission == .cancelled { return }
            power.stayAwakeWithLidClosed = permission == .granted
            if power.stayAwakeWithLidClosed { return }

            let alert = NSAlert()
            alert.messageText = "Your Mac will still sleep when you close the lid"
            alert.informativeText = "macOS didn't accept the change. Flip the switch again and enter the password of an admin account."
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func loginSwitched() {
        let login = SMAppService.mainApp
        if loginRow.isOn { try? login.register() } else { try? login.unregister() }
        // Once it has been turned off in System Settings, macOS only lets it be turned back on there.
        if loginRow.isOn && login.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        loginRow.isOn = login.status == .enabled
    }
}

let delegate = App()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
