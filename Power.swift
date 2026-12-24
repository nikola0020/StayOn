import AppKit
import IOKit.ps
import IOKit.pwr_mgt

/// Turns the two switches into what macOS needs, and keeps that right as the lid, battery and displays change.
final class Power {
    /// Called whenever something here may have changed, so the icon and the menu can follow.
    var onChange: () -> Void = {}

    private let defaults = UserDefaults.standard
    private let sleepBlock = SleepBlock()
    private var screenActivity: NSObjectProtocol?
    private var screenWasVisible = true
    private var lidNotification = io_object_t()

    var keepScreenOn: Bool {
        get { defaults.bool(forKey: "keepScreenOn") }
        set { defaults.set(newValue, forKey: "keepScreenOn"); refresh() }
    }

    /// Goes back to false by itself if macOS refuses, which is what happens until permission is granted.
    var stayAwakeWithLidClosed: Bool {
        get { defaults.bool(forKey: "stayAwakeWithLidClosed") }
        set { defaults.set(newValue, forKey: "stayAwakeWithLidClosed"); refresh() }
    }

    /// Straight from the kernel, so the icon is right even if something else changed the setting.
    var isSleepBlocked: Bool { powerFlag("SleepDisabled") }

    var lidIsClosed: Bool { powerFlag("AppleClamshellState") }

    /// Why the lid switch has no effect right now. Blocking sleep also blocks the emergency sleeps macOS uses
    /// to save open work on an empty battery and to protect a hot Mac, so StayOn steps aside for both.
    var pauseReason: String? {
        if ProcessInfo.processInfo.thermalState == .critical { return "Paused until your Mac cools down" }
        if let battery = Battery(), !battery.isPluggedIn, battery.percent <= 5 { return "Paused until you plug in" }
        return nil
    }

    func start() {
        let me = Unmanaged.passUnretained(self).toOpaque()

        // The lid. This also delivers unrelated power messages, which is fine: refresh() is cheap and repeatable.
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, .main)
        IOServiceAddInterestNotification(port, powerRoot, kIOGeneralInterest, { me, _, _, _ in
            Unmanaged<Power>.fromOpaque(me!).takeUnretainedValue().refresh()
        }, me, &lidNotification)

        // The battery and charger.
        let batteryChanges = IOPSNotificationCreateRunLoopSource({ me in
            Unmanaged<Power>.fromOpaque(me!).takeUnretainedValue().refresh()
        }, me).takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), batteryChanges, .commonModes)

        // Displays and heat. macOS only announces heat changes to apps that have read the state once.
        _ = ProcessInfo.processInfo.thermalState
        for name in [NSApplication.didChangeScreenParametersNotification, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [unowned self] _ in refresh() }
        }

        refresh()
    }

    func stop() {
        sleepBlock.release()
    }

    /// Compares what the switches ask for with what is in effect, and fixes any difference.
    func refresh() {
        let screenIsVisible = !lidIsClosed || hasExternalDisplay
        let shouldBlockSleep = stayAwakeWithLidClosed && pauseReason == nil

        if shouldBlockSleep {
            if !sleepBlock.isHeld && !sleepBlock.take() { defaults.set(false, forKey: "stayAwakeWithLidClosed") }
        } else if sleepBlock.release() && !screenIsVisible {
            // macOS only acts on the lid at the moment it closes, so a Mac that is already shut needs a nudge.
            pmset("sleepnow")
        }

        holdScreenOn(keepScreenOn && screenIsVisible)

        // With sleep blocked, macOS can leave the built-in screen lit under the closed lid.
        if sleepBlock.isHeld && screenIsVisible != screenWasVisible {
            if screenIsVisible { wakeScreen() } else { pmset("displaysleepnow") }
        }
        screenWasVisible = screenIsVisible

        onChange()
    }

    private func holdScreenOn(_ on: Bool) {
        if on, screenActivity == nil {
            screenActivity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Keep Screen On")
        } else if !on, let activity = screenActivity {
            ProcessInfo.processInfo.endActivity(activity)
            screenActivity = nil
        }
    }

    private func wakeScreen() {
        var id = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("Lid opened" as CFString, kIOPMUserActiveLocal, &id)
    }

    private func pmset(_ command: String) {
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: [command])
    }

    private var hasExternalDisplay: Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }
}

/// The built-in battery as it is right now.
struct Battery {
    let percent: Int
    let isPluggedIn: Bool
    let isCharging: Bool
    /// Nil when plugged in, and right after unplugging, while macOS is still working it out.
    let timeLeft: Duration?

    /// Nil on a Mac without a battery.
    init?() {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        let battery = sources.lazy
            .compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
        guard let battery, let percent = battery[kIOPSCurrentCapacityKey] as? Int else { return nil }
        self.percent = percent
        isPluggedIn = battery[kIOPSPowerSourceStateKey] as? String != kIOPSBatteryPowerValue
        isCharging = battery[kIOPSIsChargingKey] as? Bool ?? false
        let minutes = battery[kIOPSTimeToEmptyKey] as? Int ?? 0
        timeLeft = !isPluggedIn && minutes > 0 ? .seconds(minutes * 60) : nil
    }
}

/// Stops the Mac from sleeping for any reason, including the lid closing.
///
/// The usual wake locks (what `caffeinate` uses) don't cover the lid. `pmset disablesleep` does, but it is a
/// system-wide setting that outlives the app and even a restart. So a small shell script owns it: it switches the
/// setting on, waits for the pipe from StayOn to close, and switches it back off. The pipe closes however StayOn
/// ends, including a crash or Force Quit, so the Mac isn't left unable to sleep. Only a power cut gets past that:
/// then the setting stays on until StayOn runs again, which is one more reason it opens at login.
final class SleepBlock {
    private static let script = """
        trap '' HUP INT TERM PIPE
        /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 1 </dev/null || exit 1
        echo on
        read -r _
        /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0 </dev/null
        """

    private var owner: Process?
    private var input = Pipe()
    private var output = Pipe()
    private var activity: NSObjectProtocol?

    /// Checks the kernel too, in case something else has switched the setting off in the meantime.
    var isHeld: Bool { owner?.isRunning == true && powerFlag("SleepDisabled") }

    /// Returns false if macOS refused, normally because permission has not been granted yet.
    func take() -> Bool {
        release()
        let process = Process()
        (input, output) = (Pipe(), Pipe())
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.script]
        process.standardInput = input
        process.standardOutput = output
        guard (try? process.run()) != nil else { return false }
        owner = process

        // Blocks until the script prints "on", or exits because it was refused.
        let accepted = !output.fileHandleForReading.availableData.isEmpty
        guard accepted, kernelReports(sleepDisabled: true) else {
            release()
            return false
        }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Stay Awake with Lid Closed")
        return true
    }

    /// Returns whether there was anything to release.
    @discardableResult
    func release() -> Bool {
        guard owner != nil else { return false }
        try? input.fileHandleForWriting.close()
        _ = try? output.fileHandleForReading.readToEnd() // returns once the script has finished
        owner = nil
        _ = kernelReports(sleepDisabled: false)
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        return true
    }

    /// pmset only saves the setting. The kernel gets it a moment later, so wait for it to really apply.
    private func kernelReports(sleepDisabled expected: Bool) -> Bool {
        for _ in 0..<40 {
            if powerFlag("SleepDisabled") == expected { return true }
            usleep(50_000)
        }
        return false
    }

    enum Permission { case granted, cancelled, failed }

    /// `disablesleep` needs root. This asks for an admin password once and then allows exactly these two
    /// commands without one. To undo it: sudo rm /etc/sudoers.d/stayon
    static func askForPermission() -> Permission {
        let rule = "\(NSUserName()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        let install = "f=$(mktemp) && echo '\(rule)' > $f && visudo -cqf $f && install -m 440 -o root -g wheel $f /etc/sudoers.d/stayon"
        let prompt = "StayOn needs your password once, so it can keep your Mac awake with the lid closed."

        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(install)\" with prompt \"\(prompt)\" with administrator privileges")?
            .executeAndReturnError(&error)
        guard let error else { return .granted }
        return error[NSAppleScript.errorNumber] as? Int == userCanceledErr ? .cancelled : .failed
    }
}

private let powerRoot = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))

private func powerFlag(_ name: String) -> Bool {
    let value = IORegistryEntryCreateCFProperty(powerRoot, name as CFString, kCFAllocatorDefault, 0)
    return value?.takeRetainedValue() as? Bool ?? false
}
