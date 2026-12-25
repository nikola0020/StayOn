import Foundation

/// How the Mac was doing at one moment. What isn't known is nil, like the degrees on an Intel Mac.
struct Moment {
    var time: Date
    /// In percent.
    var battery: Double?
    var isPluggedIn = false
    var lidIsClosed = false
    /// The average and the highest since the moment before.
    var celsius: Double?
    var highestCelsius: Double?
    /// How busy the processor was since the moment before, from 0 to 1.
    var load: Double?
    /// In gigabytes.
    var memory: Double?
}

/// Writes down how the Mac is doing, once a minute, for the graphs in the dashboard. It never leaves this Mac.
final class History {
    /// Called when there is more to show, so an open dashboard can follow.
    var onChange: () -> Void = {}

    private let file: URL
    private let queue = DispatchQueue(label: "history", qos: .utility)
    private let cores = Cores()
    private var celsius: [Double] = []
    private var last: Moment?
    private var lastCleanup = Date.distantPast

    init() {
        let folder = URL.applicationSupportDirectory.appending(path: "StayOn")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: "history.csv")
        importBatteryLog()
    }

    /// Takes note of the current state. Can be called at any time, and only writes when a minute has passed or
    /// when the lid or the charger changed.
    func note(_ celsius: Double?, lidIsClosed: Bool) {
        if let celsius { self.celsius.append(celsius) }
        let battery = Battery(), isPluggedIn = battery?.isPluggedIn ?? true
        if let last, last.lidIsClosed == lidIsClosed, last.isPluggedIn == isPluggedIn, (0..<59).contains(-last.time.timeIntervalSinceNow) { return }

        let load = cores.load(), readings = self.celsius
        self.celsius = []
        let moment = Moment(time: .now, battery: battery.map { Double($0.percent) }, isPluggedIn: isPluggedIn, lidIsClosed: lidIsClosed,
                            celsius: readings.isEmpty ? nil : readings.reduce(0, +) / Double(readings.count), highestCelsius: readings.max(),
                            load: last == nil ? nil : load.reduce(0, +) / Double(max(load.count, 1)), memory: Memory()?.used)
        last = moment
        queue.async { [self] in
            append(moment)
            removeOldMoments()
            DispatchQueue.main.async { [self] in onChange() }
        }
    }

    /// Gives everything that is known, from old to new. Not on the main thread, because there can be a lot to work out.
    func load(_ use: @escaping ([Moment]) -> Void) {
        queue.async { [self] in use(read()) }
    }

    // MARK: The file has a line per moment, with the values in the order of the struct. An unknown value is empty.

    private func read() -> [Moment] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        var moments: [Moment] = [], values: [Double?] = []
        // Three months are about 130,000 lines, and this is much faster than splitting them into strings.
        (data + [0]).withUnsafeBytes { bytes in
            var position = bytes.bindMemory(to: CChar.self).baseAddress!
            while position.pointee != 0 {
                var end: UnsafeMutablePointer<CChar>?
                let isEmpty = [44, 10].contains(position.pointee) // a comma or the end of the line
                let value = isEmpty ? nil : strtod(position, &end)
                values.append(value)
                if let end { position = UnsafePointer(end) }
                while position.pointee != 0, position.pointee != 44, position.pointee != 10 { position += 1 }
                guard position.pointee != 0 else { return }
                if position.pointee == 10 {
                    // A line that was cut off by a power cut has a different number of values, so it is left out.
                    if values.count == 8, let time = values[0] {
                        moments.append(Moment(time: Date(timeIntervalSince1970: time), battery: values[1], isPluggedIn: values[2] == 1, lidIsClosed: values[3] == 1,
                                              celsius: values[4], highestCelsius: values[5], load: values[6], memory: values[7]))
                    }
                    values.removeAll(keepingCapacity: true)
                }
                position += 1
            }
        }
        return moments
    }

    private func line(_ moment: Moment) -> String {
        let values = [moment.battery, moment.isPluggedIn ? 1 : 0, moment.lidIsClosed ? 1 : 0, moment.celsius, moment.highestCelsius, moment.load, moment.memory]
        return "\(Int(moment.time.timeIntervalSince1970))," + values.map { $0.map { String(format: "%.4g", $0) } ?? "" }.joined(separator: ",") + "\n"
    }

    private func append(_ moment: Moment) {
        let data = Data(line(moment).utf8)
        guard let handle = try? FileHandle(forWritingTo: file) else { return try! data.write(to: file) }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        try? handle.close()
    }

    private func write(_ moments: [Moment]) {
        try? Data(moments.map(line).joined().utf8).write(to: file, options: .atomic)
    }

    /// The dashboard goes back 90 days. Looks once a day, and lets some pile up so the file is rarely written anew.
    private func removeOldMoments() {
        guard lastCleanup.timeIntervalSinceNow < -86400 else { return }
        lastCleanup = .now
        let moments = read()
        guard let oldest = moments.first, oldest.time.timeIntervalSinceNow < -100 * 86400 else { return }
        write(moments.filter { $0.time.timeIntervalSinceNow > -91 * 86400 })
    }

    // MARK: Before StayOn was there

    /// macOS writes down the battery level every now and then, and keeps that for about a week. Taking it over once
    /// gives a new dashboard something to show. It takes macOS half a minute to put this together.
    private func importBatteryLog() {
        guard !UserDefaults.standard.bool(forKey: "hasBatteryLog") else { return }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "/usr/bin/pmset -g log | /usr/bin/grep 'Using.*(Charge'"]
        process.standardOutput = output
        process.qualityOfService = .background
        DispatchQueue.global(qos: .utility).async { [self] in
            guard (try? process.run()) != nil, let data = try? output.fileHandleForReading.readToEnd() else { return }
            let clock = DateFormatter()
            clock.locale = Locale(identifier: "en_US_POSIX")
            clock.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
            let old = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { moment($0, clock) }
            queue.async { [self] in
                let new = read()
                write(old.filter { $0.time < new.first?.time ?? .now } + new)
                UserDefaults.standard.set(true, forKey: "hasBatteryLog")
                DispatchQueue.main.async { [self] in onChange() }
            }
        }
    }

    /// From a line like "2026-12-25 15:46:36 +0100 Assertions  Summary- [System: PrevIdle] Using AC(Charge: 12)".
    /// macOS cuts off long lines, which can turn 98 into 9. So only the ones that have their closing bracket count.
    private func moment(_ line: Substring, _ clock: DateFormatter) -> Moment? {
        guard let time = clock.date(from: String(line.prefix(25))),
              let match = line.firstMatch(of: #/Using (\w+) ?\(Charge: ?(\d+)%?\)/#), let battery = Double(match.2), (1...100).contains(battery) else { return nil }
        return Moment(time: time, battery: battery, isPluggedIn: match.1 == "AC")
    }
}
