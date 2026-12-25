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
class InfoRow: NSView {
    fileprivate let label = NSTextField(labelWithString: "")
    fileprivate let valueLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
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
}

/// Shows something about the Mac.
final class StatusRow: InfoRow {
    private let text: KeyPath<Status, String?>

    init(_ title: String, _ text: KeyPath<Status, String?>) {
        self.text = text
        super.init()
        label.stringValue = title
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(from status: Status) {
        let value = status[keyPath: text]
        valueLabel.stringValue = value ?? ""
        enclosingMenuItem?.isHidden = value == nil
        frame.size.width = max(frame.width, fittingSize.width)
    }
}

/// Shows an app and how much memory it uses.
final class AppRow: InfoRow {
    private let icon = NSImageView()

    override init() {
        super.init()
        // A long name gets cut off instead of making the menu wider.
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 23.5),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ app: RunningApp?) {
        enclosingMenuItem?.isHidden = app == nil
        guard let app else { return }
        label.stringValue = app.name
        valueLabel.stringValue = app.memory.formatted(.number.precision(.fractionLength(1))) + " GB"
        icon.image = NSWorkspace.shared.icon(forFile: app.path) // every time, because the first one can be a placeholder
    }
}

/// A bar for each core of the processor. The fuller the busier, and the redder the hotter.
final class CoresRow: NSView {
    private var groups: [CoreGroup]
    private let bars: [[CALayer]]
    private let captions: [NSTextField]

    init(_ groups: [CoreGroup]) {
        self.groups = groups
        bars = groups.map { $0.load.map { _ in CALayer() } }
        captions = groups.map { _ in NSTextField(labelWithString: "") }
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: groups.count > 1 ? 61 : 42))
        autoresizingMask = .width
        wantsLayer = true
        for bar in bars.joined() {
            bar.masksToBounds = true
            bar.addSublayer(CALayer()) // the part that is filled
            layer!.addSublayer(bar)
        }
        captions.forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        writeCaptions()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ groups: [CoreGroup]) {
        self.groups = groups
        writeCaptions()
        needsLayout = true // they can change size
        CATransaction.setDisableActions(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        fillBars()
    }

    private func fillBars() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let scale = NSGradient(colors: [.systemBlue, .systemGreen, .systemYellow, .systemOrange, .systemRed])!
            for (group, bars) in zip(groups, bars) {
                let color = scale.interpolatedColor(atLocation: group.heat.level)
                for (load, bar) in zip(group.load, bars) {
                    bar.backgroundColor = color.withAlphaComponent(0.22).cgColor
                    bar.sublayers![0].backgroundColor = color.cgColor
                    bar.sublayers![0].frame = CGRect(x: 0, y: 0, width: bar.bounds.width, height: bar.bounds.height * load)
                }
            }
        }
    }

    private func writeCaptions() {
        for (group, caption) in zip(groups, captions) {
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            let text = NSMutableAttributedString(string: group.name ?? "", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
            if let degrees = group.degrees {
                text.append(NSAttributedString(string: " " + degrees, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
            }
            caption.attributedStringValue = text
        }
        // What VoiceOver says instead of the bars.
        let busy = groups.map { group in
            let average = group.load.reduce(0, +) / Double(max(group.load.count, 1))
            return "\(group.name ?? "All") cores \(Int((average * 100).rounded()))% busy" + (group.degrees.map { ", \($0)" } ?? "")
        }
        setAccessibilityLabel(busy.joined(separator: ". "))
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // The more cores a Mac has, the thinner the bars and the space between them.
        let left = 37.0, right = bounds.width - 14, count = Double(bars.joined().count), gaps = Double(bars.count - 1)
        let space = min(4, (right - left) / count / 4), spaces = space * (count - gaps - 1)
        let width = min(24, (right - left - spaces - 16 * gaps) / count)
        let gap = (right - left - spaces - width * count) / max(gaps, 1)

        var x = left
        for (bars, caption) in zip(bars, captions) {
            let isLast = caption == captions.last && captions.count > 1, size = caption.intrinsicContentSize
            caption.frame = caption.frame(forAlignmentRect: NSRect(origin: NSPoint(x: isLast ? right - size.width : x, y: 6), size: size))
            for bar in bars {
                bar.frame = backingAlignedRect(NSRect(x: x, y: bounds.height - 35, width: width, height: 30), options: .alignAllEdgesNearest)
                bar.cornerRadius = min(4, width / 2)
                x += width + space
            }
            x += gap - space
        }
        fillBars()
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let power = Power()
    private let status: Status
    private let keyboardLock = KeyboardLock()
    private lazy var dashboard = DashboardWindow(status.history)
    private let updates = Updates()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private lazy var screenRow = SwitchRow("Keep Screen On", symbol: "display", target: self, action: #selector(screenSwitched))
    private lazy var lidRow = SwitchRow("Stay Awake with Lid Closed", symbol: "laptopcomputer", target: self, action: #selector(lidSwitched))
    private lazy var loginRow = SwitchRow("Open at Login", symbol: "power", target: self, action: #selector(loginSwitched))
    private let nowRows = [StatusRow("Time On", \.timeOn), StatusRow("Battery", \.battery), StatusRow("CPU Temperature", \.temperature)]
    private lazy var coresRow = CoresRow(status.measureCores())
    private let memoryRow = StatusRow("RAM", \.memory)
    private let appRows = (0..<5).map { _ in AppRow() }
    private let lidCloseRows = [StatusRow("Last Lid Close", \.lastLidClose), StatusRow("Battery", \.batteryChange), StatusRow("Highest Temperature", \.highestTemperature)]
    private let lidCloseSeparator = NSMenuItem.separator()
    private let updateItem = NSMenuItem(title: "", action: #selector(update), keyEquivalent: "")
    /// Keeps the status rows current while the menu is open.
    private var ticker: Timer?

    override init() {
        status = Status(of: power)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let lockItem = NSMenuItem(title: "Lock Keyboard for Cleaning", action: #selector(lockKeyboard), keyEquivalent: "")
        let dashboardItem = NSMenuItem(title: "Open Dashboard", action: #selector(openDashboard), keyEquivalent: "")
        for (item, symbol) in [(lockItem, "keyboard"), (dashboardItem, "chart.xyaxis.line"), (updateItem, "arrow.down.circle")] {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
        }
        menu.items = [item(screenRow), item(lidRow), lockItem, .separator()]
        menu.items += nowRows.map(item) + [item(coresRow), .separator()]
        menu.items += [item(memoryRow)] + appRows.map(item) + [lidCloseSeparator]
        menu.items += lidCloseRows.map(item) + [.separator(), dashboardItem, item(loginRow), updateItem]
        menu.addItem(withTitle: "Quit StayOn", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        menu.delegate = self
        statusItem.menu = menu

        power.onChange = { [unowned self] in
            updateIcon()
            status.update()
            if ticker != nil { updateStatusRows() }
        }
        power.start()
        updates.onChange = { [unowned self] in showUpdate() }
        showUpdate()
        checkForUpdates()

        // It lives in the menu bar, so come back after a restart unless that gets switched off in the menu.
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            try? SMAppService.mainApp.register()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        keyboardLock.unlock()
        power.stop()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        power.refresh()
        screenRow.isOn = power.keepScreenOn
        lidRow.isOn = power.stayAwakeWithLidClosed
        lidRow.note = power.stayAwakeWithLidClosed ? power.pauseReason : nil
        loginRow.isOn = SMAppService.mainApp.status == .enabled
        updateStatusRows()
        coresRow.update(status.measureCores())
    }

    func menuWillOpen(_ menu: NSMenu) {
        // The first time comes sooner, because only then the cores have been measured for a moment.
        ticker = Timer(fire: Date(timeIntervalSinceNow: 0.25), interval: 1, repeats: true) { [unowned self] _ in
            updateStatusRows()
            coresRow.update(status.measureCores())
        }
        RunLoop.main.add(ticker!, forMode: .common) // the default mode is on hold while a menu is open
    }

    func menuDidClose(_ menu: NSMenu) {
        ticker?.invalidate()
        ticker = nil
    }

    private func updateStatusRows() {
        for row in nowRows + [memoryRow] + lidCloseRows { row.update(from: status) }
        let apps = RunningApp.biggest(appRows.count)
        for (i, row) in appRows.enumerated() { row.update(i < apps.count ? apps[i] : nil) }
        lidCloseSeparator.isHidden = status.lastLidClose == nil
    }

    private func checkForUpdates() {
        updates.check()
        Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [unowned self] _ in updates.check() }.tolerance = 60
    }

    private func showUpdate() {
        updateItem.isHidden = updates.newVersion == nil
        updateItem.action = updates.isInstalling ? nil : #selector(update) // without one it is greyed out
        updateItem.title = updates.isInstalling ? "Updating…" : "Update to StayOn \(updates.newVersion ?? "")"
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

    @objc private func lockKeyboard() {
        keyboardLock.lock()
    }

    @objc private func openDashboard() {
        dashboard.open()
    }

    @objc private func update() {
        updates.install()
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

KeyBlock.holdIfAsked()

let delegate = App()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
