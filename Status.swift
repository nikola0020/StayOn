import Foundation
import IOKit

/// Keeps track of how things are going, and puts that into the short texts under the switches.
/// A text is nil when there is nothing to tell, which hides its row.
final class Status {
    private let power: Power
    private let thermometer = Thermometer()
    private let cores = Cores()
    private var heat: Heat { heat(of: nil) }

    /// Runs while at least one of the two switches is on.
    private var onTime: Stopwatch?

    /// The last time the lid was closed, if its switch was on.
    private var lidClose: LidClose?
    private var lidWasClosed = false

    /// What the dashboard shows.
    let history = History()

    init(of power: Power) {
        self.power = power
        let timer = Timer(timeInterval: 10, repeats: true) { [unowned self] _ in update() }
        timer.tolerance = 2 // lets macOS do this together with other things, which saves energy
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Follows the switches, the lid and the heat. Runs every 10 seconds by itself, but also needs to on every change.
    func update() {
        if !power.keepScreenOn && !power.stayAwakeWithLidClosed { onTime = nil } else if onTime == nil { onTime = Stopwatch() }

        let lidIsClosed = power.lidIsClosed
        if lidIsClosed && !lidWasClosed {
            lidClose = power.stayAwakeWithLidClosed ? LidClose(heat: heat) : nil
        } else if lidWasClosed {
            lidClose?.update(heat)
            if !lidIsClosed { lidClose?.time.stop() }
        }
        lidWasClosed = lidIsClosed
        history.note(heat.celsius, lidIsClosed: lidIsClosed)
    }

    // MARK: Right now

    var timeOn: String? { onTime.map { text($0.awake) } }

    var temperature: String? { heat.description }

    var battery: String? {
        guard let battery = Battery() else { return nil }
        let detail = battery.isCharging ? "charging" : battery.isPluggedIn ? "plugged in" : battery.timeLeft.map { "\(text($0)) left" }
        return ["\(battery.percent)%", detail].compactMap { $0 }.joined(separator: ", ")
    }

    var memory: String? {
        guard let memory = Memory() else { return nil }
        let used = memory.used.formatted(.number.precision(.fractionLength(1)))
        let total = memory.total.formatted(.number.precision(.fractionLength(0...1)))
        let word: String? = switch memory.pressure {
        case 1: "normal"
        case 2: "high"
        case 4: "too high"
        default: nil
        }
        return ["\(used) of \(total) GB", word].compactMap { $0 }.joined(separator: ", ")
    }

    /// The processor's cores, from fast to slow. How busy they are is measured from one call to the next.
    func measureCores() -> [CoreGroup] {
        let load = cores.load()
        return cores.kinds.map { kind in
            let heat = heat(of: kind.sensors)
            return CoreGroup(name: kind.name, degrees: kind.sensors == nil ? nil : heat.celsius.map { text($0) },
                             heat: heat, load: kind.cores.map { load[$0] })
        }
    }

    private func heat(of sensors: Thermometer.Sensors?) -> Heat {
        Heat(celsius: thermometer.celsius(of: sensors), verdict: ProcessInfo.processInfo.thermalState)
    }

    // MARK: While the lid was closed

    var lastLidClose: String? {
        guard let time = lidClose?.time else { return power.stayAwakeWithLidClosed ? "None yet" : nil }
        let stayedOn = time.total - time.awake < .seconds(1)
        return "\(text(time.total)), \(stayedOn ? "stayed on" : "on for \(text(time.awake))")"
    }

    var highestTemperature: String? { lidClose?.highest.description }

    var batteryChange: String? {
        guard let lidClose, let before = lidClose.batteryBefore, let after = lidClose.batteryAfter else { return nil }
        return before == after ? "\(after)%" : "\(before)% → \(after)%"
    }
}

/// Like "42s", "12m", "3h 40m" or "2d 4h", and in English like the rest of the app.
func text(_ time: Duration) -> String {
    let units: Set<Duration.UnitsFormatStyle.Unit> = time < .seconds(60) ? [.seconds] : [.days, .hours, .minutes]
    let style = Duration.UnitsFormatStyle(allowedUnits: units, width: .narrow, maximumUnitCount: 2, fractionalPart: .hide(rounded: .down))
    return time.formatted(style.locale(Locale(identifier: "en_US")))
}

/// Like "64°C" or "147°F", as chosen in System Settings.
func text(_ celsius: Double) -> String { "\(Int(degrees(celsius).rounded()))\(degreesUnit.symbol)" }

func degrees(_ celsius: Double) -> Double { Measurement(value: celsius, unit: UnitTemperature.celsius).converted(to: degreesUnit).value }

private let degreesUnit = UnitTemperature(forLocale: .current, usage: .weather)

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

    /// From 0 at 40°C to 1 at 105°C, which is about as hot as a processor gets. Without degrees, the verdict decides.
    var level: Double {
        guard let celsius else { return Double(verdict.rawValue + 1) / 4 }
        return min(max((celsius - 40) / 65, 0), 1)
    }

    /// Like "64°C, warm", or just "Warm" if this Mac doesn't give degrees.
    var description: String {
        let word = switch verdict {
        case .nominal: "normal"
        case .fair: "warm"
        case .serious: "hot"
        default: "too hot"
        }
        guard let celsius else { return word.prefix(1).uppercased() + word.dropFirst() }
        return "\(text(celsius)), \(word)"
    }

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

/// How much memory (RAM) is in use.
struct Memory {
    /// In gigabytes, and counted like Activity Monitor does: everything that isn't free or just holding copies of files.
    let used: Double
    let total: Double
    /// macOS's own verdict, the memory pressure in Activity Monitor: 1 is green, 2 is yellow, 4 is red.
    private(set) var pressure: Int32 = 0

    init?() {
        var pages = vm_statistics64(), count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / 4)
        let result = withUnsafeMutablePointer(to: &pages) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let unused = Double(pages.free_count) - Double(pages.speculative_count) + Double(pages.external_page_count)
        total = Double(ProcessInfo.processInfo.physicalMemory) / 0x4000_0000
        used = total - unused * Double(vm_kernel_page_size) / 0x4000_0000

        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)
    }
}

/// For asking macOS about the whole Mac.
private let host = mach_host_self()

/// An app and the memory it uses, together with everything it started: its helpers, or what runs in a terminal inside it.
struct RunningApp {
    let name: String
    /// Where it is on the disk, which is also where its icon comes from.
    let path: String
    /// In gigabytes, and counted like Activity Monitor does. That includes what macOS has compressed or moved to the disk.
    let memory: Double

    /// The ones that use the most memory. What belongs to macOS itself is not among them, because it doesn't tell.
    static func biggest(_ count: Int) -> [RunningApp] {
        var ids = [pid_t](repeating: 0, count: 10_000)
        ids.removeLast(ids.count - Int(max(proc_listallpids(&ids, Int32(ids.count * 4)), 0)))

        var bytes: [pid_t: UInt64] = [:]
        for id in ids {
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(id, RUSAGE_INFO_V4, $0) }
            }
            if result == 0 { bytes[responsible?(id) ?? id, default: 0] += usage.ri_phys_footprint }
        }

        // An app can be running more than once.
        var apps: [String: (path: String, bytes: UInt64)] = [:]
        for (id, bytes) in bytes {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let length = Int(proc_pidpath(id, &buffer, 4096))
            let path = String(decoding: buffer.prefix(length), as: UTF8.self)
            // Up to the first ".app", so a helper inside an app counts as the app. Not everything is one, like Docker or node.
            let app = path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" } ?? path
            if !app.isEmpty { apps[app, default: (app, 0)].bytes += bytes }
        }
        return apps.values.sorted { $0.bytes > $1.bytes }.prefix(count).map { app in
            let name = FileManager.default.displayName(atPath: app.path)
            return RunningApp(name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, path: app.path, memory: Double(app.bytes) / 0x4000_0000)
        }
    }

    /// macOS keeps track of which app is behind each process, for its privacy settings. There is no official way to ask,
    /// so if this ever goes away, every process just counts as its own.
    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        let anywhere = UnsafeMutableRawPointer(bitPattern: -2)
        guard let function = dlsym(anywhere, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(function, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
}

/// Cores of the same kind, the way the menu shows them.
struct CoreGroup {
    /// Like "Performance". Nil if this Mac has only one kind.
    let name: String?
    /// Nil if these cores don't have sensors of their own.
    let degrees: String?
    let heat: Heat
    /// How busy each core is, from 0 to 1.
    let load: [Double]
}

/// The processor's cores, and how busy they are.
final class Cores {
    struct Kind {
        let name: String?
        let cores: [Int]
        let sensors: Thermometer.Sensors?
    }

    /// From fast to slow. An M4 has "Performance" and "Efficiency" cores, an M6 also has "Super" ones.
    private(set) var kinds: [Kind] = []

    private var ticks: [(busy: UInt32, idle: UInt32)] = []

    init() {
        ticks = readTicks()
        kinds = findKinds() ?? [Kind(name: nil, cores: Array(ticks.indices), sensors: nil)]
    }

    /// How busy each core was since the previous call, from 0 to 1.
    func load() -> [Double] {
        let before = ticks
        ticks = readTicks()
        return zip(before, ticks).map { before, now in
            let busy = Double(now.busy &- before.busy), idle = Double(now.idle &- before.idle) // the counters can wrap around
            return busy + idle == 0 ? 0 : busy / (busy + idle)
        }
    }

    /// macOS counts how long each core has been busy and idle.
    private func readTicks() -> [(busy: UInt32, idle: UInt32)] {
        var count = natural_t(), numbers: processor_info_array_t?, size = mach_msg_type_number_t()
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &numbers, &size) == KERN_SUCCESS, let numbers else { return ticks }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: numbers), vm_size_t(size) * 4) }
        return (0..<Int(count)).map { core in
            func ticks(_ state: Int32) -> UInt32 { UInt32(bitPattern: numbers[core * Int(CPU_STATE_MAX) + Int(state)]) }
            return (ticks(CPU_STATE_USER) &+ ticks(CPU_STATE_SYSTEM) &+ ticks(CPU_STATE_NICE), ticks(CPU_STATE_IDLE))
        }
    }

    /// Nil if all cores are the same, like on Intel Macs.
    private func findKinds() -> [Kind]? {
        // Every chip numbers its cores in its own order, so go by the letter that macOS gives each core.
        var letters: [Int: String] = [:]
        let all = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        var children = io_iterator_t()
        IORegistryEntryGetChildIterator(all, "IODeviceTree", &children)
        while case let core = IOIteratorNext(children), core != 0 {
            func property(_ name: String) -> Any? { IORegistryEntryCreateCFProperty(core, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            if let number = property("logical-cpu-id") as? Int, let letter = property("cluster-type") as? Data {
                letters[number] = String(decoding: letter.prefix(1), as: UTF8.self)
            }
            IOObjectRelease(core)
        }
        IOObjectRelease(children)
        IOObjectRelease(all)

        // Both of these go from fast to slow.
        let kinds = ["P", "M", "E"].filter(letters.values.contains)
        let names = kinds.indices.compactMap { hardware("hw.perflevel\($0).name") }
        guard kinds.count > 1, names.count == kinds.count, ticks.indices.allSatisfy({ letters[$0] != nil }) else { return nil }

        // Which sensors are in which cores isn't documented, but it shows when only one kind of core is busy. On these
        // chips the efficiency cores have their own. On the others they don't, or it isn't clear which ones they are.
        let chip = hardware("machdep.cpu.brand_string") ?? ""
        let isKnown = names.count == 2 && names[1] == "Efficiency" && ["M2", "M3", "M4", "M5"].contains { chip.hasPrefix("Apple \($0)") }

        return zip(kinds, names).map { kind, name in
            Kind(name: name, cores: ticks.indices.filter { letters[$0] == kind },
                 sensors: !isKnown ? nil : name == "Efficiency" ? .efficiencyCores : .fastCores)
        }
    }

    /// What macOS knows about the hardware, like "Apple M4" for the chip.
    private func hardware(_ name: String) -> String? {
        var text = [UInt8](repeating: 0, count: 64), size = 64
        return sysctlbyname(name, &text, &size, nil, 0) == 0 ? String(decoding: text.prefix { $0 != 0 }, as: UTF8.self) : nil
    }
}

/// Reads the sensors inside the processor.
///
/// macOS has no official way to get degrees. The chip that manages power and heat (the SMC) does tell them to anyone
/// who asks, which is how other monitoring apps get them too. On Intel Macs, or if Apple ever closes this off, there
/// is just no number.
final class Thermometer {
    /// The first two letters of a sensor's name: "Tp" and "Te".
    enum Sensors: UInt32 { case fastCores = 0x5470, efficiencyCores = 0x5465 }

    private var smc = io_connect_t()
    private var sensors: [UInt32] = []
    private var readings: [(sensor: UInt32, celsius: Float)] = []
    private var readTime = ContinuousClock.now

    init() {
        #if arch(arm64)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard IOServiceOpen(service, mach_task_self_, 0, &smc) == KERN_SUCCESS else { return }
        // The names differ per chip, so go through all of them once. There are about 2000, so not on the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let count: UInt32 = ask(5, name: 0x234B4559, size: 4, answerAt: 48) ?? 0 // "#KEY"
            let names: [UInt32] = (0..<count.byteSwapped).compactMap { ask(8, index: $0, answerAt: 0) }
            let cores = names.filter { Sensors(rawValue: $0 >> 16) != nil }
            DispatchQueue.main.async { [self] in sensors = cores }
        }
        #endif
    }

    /// The average of these sensors, or of all the processor's sensors.
    func celsius(of some: Sensors?) -> Double? {
        // Asking them all takes a few milliseconds, and they only change once a second.
        if readings.isEmpty || .now - readTime > .milliseconds(500) { readAll() }
        let values = readings.filter { some == nil || $0.sensor >> 16 == some?.rawValue }.map(\.celsius)
        return values.isEmpty ? nil : Double(values.reduce(0, +)) / Double(values.count)
    }

    private func readAll() {
        readTime = .now
        readings = sensors.compactMap { sensor in
            guard let celsius: Float = ask(5, name: sensor, size: 4, answerAt: 48) else { return nil }
            return (10...130).contains(celsius) ? (sensor, celsius) : nil // unused sensors read about 0
        }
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
