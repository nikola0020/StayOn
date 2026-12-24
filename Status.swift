import Foundation
import IOKit

/// Keeps track of how things are going, and puts that into the short texts under the switches.
/// A text is nil when there is nothing to tell, which hides its row.
final class Status {
    private let power: Power
    private let thermometer = Thermometer()
    private var heat: Heat { Heat(celsius: thermometer.celsius, verdict: ProcessInfo.processInfo.thermalState) }

    /// Runs while at least one of the two switches is on.
    private var onTime: Stopwatch?

    /// The last time the lid was closed, if its switch was on.
    private var lidClose: LidClose?
    private var lidWasClosed = false
    private var lidTimer: Timer?

    init(of power: Power) { self.power = power }

    /// Follows the switches and the lid. Needs to run on every change, and does so by itself while the lid is closed.
    func update() {
        if !power.keepScreenOn && !power.stayAwakeWithLidClosed { onTime = nil } else if onTime == nil { onTime = Stopwatch() }

        let lidIsClosed = power.lidIsClosed
        if lidIsClosed && !lidWasClosed {
            lidClose = power.stayAwakeWithLidClosed ? LidClose(heat: heat) : nil
            lidTimer = .scheduledTimer(withTimeInterval: 10, repeats: true) { [unowned self] _ in update() }
        } else if lidWasClosed {
            lidClose?.update(heat)
            if !lidIsClosed {
                lidClose?.time.stop()
                lidTimer?.invalidate()
            }
        }
        lidWasClosed = lidIsClosed
    }

    // MARK: Right now

    var timeOn: String? { onTime.map { text($0.awake) } }

    var temperature: String? { text(heat) }

    var battery: String? {
        guard let battery = Battery() else { return nil }
        let detail = battery.isCharging ? "charging" : battery.isPluggedIn ? "plugged in" : battery.timeLeft.map { "\(text($0)) left" }
        return ["\(battery.percent)%", detail].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: While the lid was closed

    var lastLidClose: String? {
        guard let time = lidClose?.time else { return power.stayAwakeWithLidClosed ? "None yet" : nil }
        let stayedOn = time.total - time.awake < .seconds(1)
        return "\(text(time.total)), \(stayedOn ? "stayed on" : "on for \(text(time.awake))")"
    }

    var highestTemperature: String? { lidClose.map { text($0.highest) } }

    var batteryChange: String? {
        guard let lidClose, let before = lidClose.batteryBefore, let after = lidClose.batteryAfter else { return nil }
        return before == after ? "\(after)%" : "\(before)% → \(after)%"
    }

    // MARK: Texts

    /// Like "42s", "12m", "3h 40m" or "2d 4h", and in English like the rest of the menu.
    private func text(_ time: Duration) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = time < .seconds(60) ? [.seconds] : [.days, .hours, .minutes]
        let style = Duration.UnitsFormatStyle(allowedUnits: units, width: .narrow, maximumUnitCount: 2, fractionalPart: .hide(rounded: .down))
        return time.formatted(style.locale(Locale(identifier: "en_US")))
    }

    /// Like "64°C, warm", or just "Warm" if this Mac doesn't give degrees.
    private func text(_ heat: Heat) -> String {
        let word = switch heat.verdict {
        case .nominal: "normal"
        case .fair: "warm"
        case .serious: "hot"
        default: "too hot"
        }
        guard let celsius = heat.celsius else { return word.prefix(1).uppercased() + word.dropFirst() }
        let unit = UnitTemperature(forLocale: .current, usage: .weather) // °C or °F, as chosen in System Settings
        let degrees = Measurement(value: celsius, unit: UnitTemperature.celsius).converted(to: unit).value
        return "\(Int(degrees.rounded()))\(unit.symbol), \(word)"
    }
}

/// What went on while the lid was closed.
struct LidClose {
    var time = Stopwatch()
    private(set) var highest: Heat
    let batteryBefore = Battery()?.percent
    private(set) var batteryAfter = Battery()?.percent

    init(heat: Heat) { highest = heat }

    mutating func update(_ heat: Heat) {
        highest = highest.combined(with: heat)
        batteryAfter = Battery()?.percent
    }
}

/// How hot the Mac is: the processor in degrees, and macOS's own verdict on the whole Mac.
struct Heat {
    let celsius: Double?
    let verdict: ProcessInfo.ThermalState

    /// The highest of both.
    func combined(with other: Heat) -> Heat {
        Heat(celsius: [celsius, other.celsius].compactMap { $0 }.max(),
             verdict: verdict.rawValue > other.verdict.rawValue ? verdict : other.verdict)
    }
}

/// Measures how long something lasts, and for how much of that time the Mac is really on.
struct Stopwatch {
    private let start = (total: ContinuousClock.now, awake: SuspendingClock.now)
    private var end: (total: ContinuousClock.Instant, awake: SuspendingClock.Instant)?

    var total: Duration { (end?.total ?? .now) - start.total }

    /// Leaves out the time that the Mac was asleep.
    var awake: Duration { (end?.awake ?? .now) - start.awake }

    mutating func stop() { end = (.now, .now) }
}

/// Reads the sensors inside the processor.
///
/// macOS has no official way to get degrees. The chip that manages power and heat (the SMC) does tell them to anyone
/// who asks, which is how other monitoring apps get them too. On Intel Macs, or if Apple ever closes this off, there
/// is just no number.
final class Thermometer {
    private var smc = io_connect_t()
    private var sensors: [UInt32] = []

    init() {
        #if arch(arm64)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard IOServiceOpen(service, mach_task_self_, 0, &smc) == KERN_SUCCESS else { return }
        // The names differ per chip, so go through all of them once. There are about 2000, so not on the main thread.
        DispatchQueue.global(qos: .utility).async { [self] in
            let count: UInt32 = ask(5, name: 0x234B4559, size: 4, answerAt: 48) ?? 0 // "#KEY"
            let names: [UInt32] = (0..<count.byteSwapped).compactMap { ask(8, index: $0, answerAt: 0) }
            let cores = names.filter { [0x5470, 0x5465].contains($0 >> 16) } // "Tp.." and "Te..", the two kinds of cores
            DispatchQueue.main.async { [self] in sensors = cores }
        }
        #endif
    }

    /// The average of all the processor's sensors.
    var celsius: Double? {
        let readings: [Float] = sensors.compactMap { ask(5, name: $0, size: 4, answerAt: 48) }
        let sensible = readings.filter { (10...130).contains($0) } // unused sensors read about 0
        return sensible.isEmpty ? nil : Double(sensible.reduce(0, +)) / Double(sensible.count)
    }

    /// Asks the SMC one thing: 8 is "which sensor has this index", 5 is "what does this sensor read".
    /// Question and answer are the same 80-byte struct, and the offsets are where its driver expects each field.
    private func ask<Answer>(_ command: UInt8, name: UInt32 = 0, size: UInt32 = 0, index: UInt32 = 0, answerAt offset: Int) -> Answer? {
        var question = [UInt8](repeating: 0, count: 80), answer = question, length = 80
        question.withUnsafeMutableBytes {
            $0.storeBytes(of: name, as: UInt32.self)
            $0.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
            $0.storeBytes(of: command, toByteOffset: 42, as: UInt8.self)
            $0.storeBytes(of: index, toByteOffset: 44, as: UInt32.self)
        }
        guard IOConnectCallStructMethod(smc, 2, question, 80, &answer, &length) == KERN_SUCCESS, answer[40] == 0 else { return nil }
        return answer.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Answer.self) }
    }
}
