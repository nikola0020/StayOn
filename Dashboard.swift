import Charts
import SwiftUI

/// The window with the graphs.
final class DashboardWindow: NSObject, NSWindowDelegate {
    private let history: History
    private var window: NSWindow?
    private var appBefore: NSRunningApplication?

    init(_ history: History) { self.history = history }

    func open() {
        if window == nil {
            let new = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 800), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            new.title = "StayOn Dashboard"
            new.contentMinSize = NSSize(width: 680, height: 400)
            new.isReleasedWhenClosed = false
            new.delegate = self
            new.contentView = NSHostingView(rootView: Dashboard(model: DashboardModel(history)))
            new.center()
            new.setFrameAutosaveName("Dashboard")
            window = new
            // An app that lives in the menu bar has no menus of its own, but Command-W should still work.
            let close = NSMenuItem()
            close.submenu = NSMenu()
            close.submenu!.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
            NSApp.mainMenu = NSMenu()
            NSApp.mainMenu!.addItem(close)
        }
        if !NSApp.isActive { appBefore = NSWorkspace.shared.frontmostApplication }
        NSApp.activate(ignoringOtherApps: true)
        window!.makeKeyAndOrderFront(nil)
    }

    /// Lets go of everything, because nobody is looking anymore.
    func windowWillClose(_ notification: Notification) {
        history.onChange = {}
        window?.contentView = nil
        window = nil
        // Without any window left, go back to the app from before.
        if NSApp.isActive, let appBefore {
            NSApp.yieldActivation(to: appBefore)
            appBefore.activate()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { malloc_zone_pressure_relief(nil, 0) } // gives the memory back to macOS
    }
}

enum Period: Int, CaseIterable {
    case day = 1, week = 7, month = 30, quarter = 90

    var name: String { self == .day ? "24h" : "\(rawValue)d" }

    /// With every up and down of a month, a graph would tell nothing. So then there is one average per day.
    var isDaily: Bool { rawValue > 7 }
}

/// Everything the dashboard shows about one period, worked out from the history.
struct Overview {
    struct Point {
        let time: Date
        let value: Double
        /// Goes up with every interruption, for example when the Mac was asleep. Only points of the same run get connected.
        let run: Int
    }

    /// The time that the lid was closed once.
    struct LidClose {
        let time: DateInterval
        var awake = 0.0
        var highestCelsius: Double?
        let batteryBefore: Double?
        let batteryAfter: Double?
    }

    let period: Period
    let time: ClosedRange<Date>

    private(set) var battery: [Point] = []
    private(set) var celsius: [Point] = []
    private(set) var load: [Point] = []
    private(set) var memory: [Point] = []

    /// How much of the battery was used in each hour, or on each day.
    private(set) var batteryUse: [(time: DateInterval, percent: Double)] = []
    private(set) var pluggedIn: [DateInterval] = []
    private(set) var lidCloses: [LidClose] = []

    private(set) var batteryUsed = 0.0
    /// How long a full battery lasts, going by how fast it went down while the Mac was on.
    private(set) var batteryLasts: Duration?
    private(set) var highest: (celsius: Double, time: Date)?

    init(_ all: [Moment], _ period: Period, now: Date = .now) {
        self.period = period
        let calendar = Calendar.current
        let start = period == .day ? now - 86400 : calendar.date(byAdding: .day, value: 1 - period.rawValue, to: calendar.startOfDay(for: now))!
        time = start...now
        let first = all.partitioningIndex { $0.time >= start }
        var moments = all[first...].filter { $0.time <= now }
        // How it was at the start lies somewhere between the moments before and after it.
        if first > 0, let after = moments.first {
            var edge = all[first - 1]
            if let from = edge.battery, let to = after.battery {
                edge.battery = from + (to - from) * start.timeIntervalSince(edge.time) / after.time.timeIntervalSince(edge.time)
            }
            // Everything else is only known if there wasn't a pause.
            if after.time.timeIntervalSince(edge.time) > Self.longestPause { (edge.celsius, edge.highestCelsius, edge.load, edge.memory) = (nil, nil, nil, nil) }
            edge.time = start
            moments.insert(edge, at: 0)
        }

        battery = curve(moments, \.battery, connected: true)
        celsius = curve(moments, \.celsius).map { Point(time: $0.time, value: degrees($0.value), run: $0.run) }
        load = curve(moments, \.load).map { Point(time: $0.time, value: $0.value * 100, run: $0.run) }
        memory = curve(moments, \.memory)
        pluggedIn = intervals(moments, \.isPluggedIn)

        for moment in moments {
            if let celsius = moment.highestCelsius, celsius > highest?.celsius ?? 0 { highest = (celsius, moment.time) }
        }
        measureBattery(moments, calendar)
        lidCloses = intervals(moments, \.lidIsClosed).map { time in
            // The end is when it was open again, and that moment still tells what happened just before.
            let during = moments.filter { time.start <= $0.time && $0.time <= time.end }
            let awake = zip(during, during.dropFirst()).map { $1.time.timeIntervalSince($0.time) }.filter { $0 <= Self.longestPause }
            return LidClose(time: time, awake: awake.reduce(0, +), highestCelsius: during.dropFirst().compactMap(\.highestCelsius).max(),
                            batteryBefore: during.first?.battery, batteryAfter: during.last?.battery)
        }
    }

    /// There is a moment every minute. After more than this many seconds without one, the Mac was asleep.
    private static let longestPause = 180.0

    private mutating func measureBattery(_ moments: [Moment], _ calendar: Calendar) {
        let unit: Calendar.Component = period == .day ? .hour : .day
        var slot = calendar.dateInterval(of: unit, for: time.lowerBound)!
        while slot.start <= time.upperBound {
            batteryUse.append((slot, 0))
            slot = calendar.dateInterval(of: unit, for: slot.end)!
        }

        var measured = (percent: 0.0, seconds: 0.0), i = 0
        for (before, after) in zip(moments, moments.dropFirst()) {
            // At 100% and plugged in, macOS also lets the level go down a little every now and then. That isn't use.
            guard let from = before.battery, let to = after.battery, !before.isPluggedIn || !after.isPluggedIn else { continue }
            let used = max(from - to, 0), pause = after.time.timeIntervalSince(before.time)
            batteryUsed += used
            // Spread over all the hours or days in between.
            while i < batteryUse.count - 1, batteryUse[i].time.end <= before.time { i += 1 }
            for i in batteryUse[i...].indices.prefix(while: { batteryUse[$0].time.start < after.time }) where pause > 0 {
                let overlap = batteryUse[i].time.intersection(with: DateInterval(start: before.time, end: after.time))?.duration ?? 0
                batteryUse[i].percent += used * overlap / pause
            }
            // What macOS wrote down before StayOn was there has too many pauses to tell how long the Mac was on.
            if before.load != nil, !before.isPluggedIn, !after.isPluggedIn, pause <= Self.longestPause {
                measured.percent += used
                measured.seconds += pause
            }
        }
        if measured.percent >= 5 { batteryLasts = .seconds(measured.seconds / measured.percent * 100) }
    }

    /// Averages, about as many as fit on the screen or one per day.
    private func curve(_ moments: [Moment], _ value: KeyPath<Moment, Double?>, connected: Bool = false) -> [Point] {
        let step = period.isDaily ? 86400 : time.upperBound.timeIntervalSince(time.lowerBound) / 360
        var points: [Point] = [], run = 0, sum = (time: 0.0, value: 0.0, count: 0.0), current = -1
        func finish() {
            guard sum.count > 0 else { return }
            let time = period.isDaily ? min(time.lowerBound + (Double(current) + 0.5) * step, time.upperBound) : time.lowerBound + sum.time / sum.count
            if !connected, let last = points.last, time.timeIntervalSince(last.time) > max(Self.longestPause, step) + step {
                // A single point has no line, so make it a short one.
                if points.dropLast().last?.run != run { points.append(Point(time: last.time + step / 2, value: last.value, run: run)) }
                run += 1
            }
            points.append(Point(time: time, value: sum.value / sum.count, run: run))
            sum = (0, 0, 0)
        }
        for moment in moments {
            guard let value = moment[keyPath: value] else { continue }
            let seconds = moment.time.timeIntervalSince(time.lowerBound), index = Int((seconds / step).rounded(.down))
            if period.isDaily && index < 0 { continue }
            if index != current { finish() }
            current = index
            sum = (sum.time + seconds, sum.value + value, sum.count + 1)
        }
        finish()
        return points
    }

    /// When something was the case, without the parts outside this period.
    private func intervals(_ moments: [Moment], _ isTrue: KeyPath<Moment, Bool>) -> [DateInterval] {
        var intervals: [DateInterval] = [], start: Date?
        for moment in moments {
            if moment[keyPath: isTrue] { start = start ?? max(moment.time, time.lowerBound) } else if let begin = start {
                if moment.time > begin { intervals.append(DateInterval(start: begin, end: moment.time)) }
                start = nil
            }
        }
        if let start, time.upperBound > start { intervals.append(DateInterval(start: start, end: time.upperBound)) }
        return intervals
    }
}

private extension Array {
    /// Where the first element is for which this is true, if it is also true for all that follow.
    func partitioningIndex(_ belongsAfter: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if belongsAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

final class DashboardModel: ObservableObject {
    @Published private(set) var overview: Overview?
    @Published var period = Period(rawValue: UserDefaults.standard.integer(forKey: "dashboardPeriod")) ?? .day {
        didSet {
            UserDefaults.standard.set(period.rawValue, forKey: "dashboardPeriod")
            update()
        }
    }

    private let history: History

    init(_ history: History) {
        self.history = history
        history.onChange = { [weak self] in self?.update() }
        update()
    }

    private func update() {
        let period = period
        history.load { moments in
            let new = Overview(moments, period)
            DispatchQueue.main.async { [weak self] in self?.overview = new }
        }
    }
}

// MARK: The views

private struct Dashboard: View {
    @ObservedObject var model: DashboardModel
    @StateObject private var pointer = Pointer()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    Picker("Period", selection: $model.period) {
                        ForEach(Period.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    if let overview = model.overview, !overview.period.isDaily {
                        if !overview.battery.isEmpty { Key(name: "Plugged in", color: .battery) }
                        if !overview.lidCloses.isEmpty { Key(name: "Lid closed", color: .lidClosed) }
                    }
                }
                .padding(.bottom, 4)
                if let overview = model.overview { content(overview) }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environmentObject(pointer)
    }

    @ViewBuilder private func content(_ overview: Overview) -> some View {
        let hasBattery = !overview.battery.isEmpty
        if hasBattery || !overview.celsius.isEmpty { Tiles(overview: overview, hasBattery: hasBattery) }
        if hasBattery {
            TimeChart(title: "Battery", overview: overview, points: overview.battery, color: .battery, range: 0...100, isWide: true) { "\(Int($0.rounded()))%" }
        }
        LazyVGrid(columns: [GridItem(spacing: 12), GridItem()], spacing: 12) {
            if hasBattery { BatteryUseChart(overview: overview) }
            if !overview.celsius.isEmpty {
                TimeChart(title: "CPU Temperature", overview: overview, points: overview.celsius, color: .heat, range: degrees(20)...degrees(110)) { "\(Int($0.rounded()))°" }
            }
            TimeChart(title: "CPU Use", overview: overview, points: overview.load, color: .processor, range: 0...100) { "\(Int($0.rounded()))%" }
            TimeChart(title: "RAM", overview: overview, points: overview.memory, color: .memory, range: 0...(Memory()?.total ?? 16)) {
                $0.formatted(.number.precision(.fractionLength(0...1))) + " GB"
            }
        }
        LidCloses(overview: overview)
        Text("StayOn \(Updates.version). This history stays on your Mac.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }
}

/// Where the pointer is in time. All graphs follow it, so you can see what the others did at that moment.
private final class Pointer: ObservableObject {
    @Published var time: Date?
}

/// What a color or shade in the graphs means.
private struct Key: View {
    let name: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 12, height: 12)
            Text(name).font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.card, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.07)))
    }
}

/// The most important numbers.
private struct Tiles: View {
    let overview: Overview
    let hasBattery: Bool

    var body: some View {
        HStack(spacing: 12) {
            if hasBattery {
                if overview.period == .day {
                    tile("Battery Used", "\(Int(overview.batteryUsed.rounded()))%", "in the last 24 hours")
                } else {
                    tile("Battery Used", "\(Int((overview.batteryUsed / days).rounded()))%", "a day on average")
                }
                tile("Full Battery Lasts", overview.batteryLasts.map { text($0) }, overview.batteryLasts == nil ? "known after more time on battery" : "while your Mac is on")
            }
            if !overview.celsius.isEmpty, let highest = overview.highest {
                tile("Highest Temperature", text(highest.celsius), overview.period.text(highest.time))
            }
            if hasBattery {
                let total = overview.lidCloses.reduce(0) { $0 + $1.time.duration }, awake = overview.lidCloses.reduce(0) { $0 + $1.awake }
                tile("Lid Closed", total == 0 ? nil : text(.seconds(total)), total == 0 ? "not in this period" : total - awake < 60 ? "stayed on all the time" : "stayed on for \(text(.seconds(awake)))")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Doesn't count the days from before there was a history.
    private var days: Double {
        let first = max(overview.battery.first?.time ?? overview.time.lowerBound, overview.time.lowerBound)
        return max(overview.time.upperBound.timeIntervalSince(first) / 86400, 1)
    }

    private func tile(_ title: String, _ value: String?, _ detail: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.secondary)
                Text(value ?? "–").font(.system(size: 24, weight: .semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The name of a graph, and what it shows right now or where the pointer is.
private struct ChartTitle: View {
    @EnvironmentObject private var pointer: Pointer
    let title: String
    /// The value and the time to show for where the pointer is, or for nil if it's elsewhere.
    let reading: (Date?) -> (value: String, time: String)

    var body: some View {
        let reading = reading(pointer.time)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).fontWeight(.medium)
            Spacer()
            Text(reading.value).fontWeight(.semibold)
            Text(reading.time).foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .lineLimit(1)
    }
}

/// A line over time.
private struct TimeChart: View {
    let title: String
    let overview: Overview
    let points: [Overview.Point]
    let color: Color
    let range: ClosedRange<Double>
    /// The battery graph is the big one, and it also shows when the charger was plugged in.
    var isWide = false
    let format: (Double) -> String

    var body: some View {
        Card {
            ChartTitle(title: overview.period.isDaily ? title + ", Daily Average" : title) { time in
                guard let time else { return (points.last.map { format($0.value) } ?? "–", overview.period.isDaily ? "today" : "now") }
                let point = point(at: time)
                return (point.map { format($0.value) } ?? "–", overview.period.isDaily ? dayText(point?.time ?? time) : overview.period.text(point?.time ?? time))
            }
            Chart {
                if !overview.period.isDaily {
                    ForEach(overview.lidCloses, id: \.time) { shade($0.time, to: range.upperBound, .lidClosed) }
                }
                ForEach(points, id: \.time) { point in
                    AreaMark(x: .value("Time", point.time), yStart: .value(title, range.lowerBound), yEnd: .value(title, point.value), series: .value("Run", point.run))
                        .foregroundStyle(color.opacity(0.12))
                    LineMark(x: .value("Time", point.time), y: .value(title, point.value), series: .value("Run", point.run))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                if isWide && !overview.period.isDaily {
                    ForEach(overview.pluggedIn, id: \.self) { shade($0, to: range.lowerBound + (range.upperBound - range.lowerBound) * 0.035, color) }
                }
            }
            .chartXScale(domain: overview.time)
            .chartYScale(domain: range)
            .modifier(Axes(overview: overview, isWide: isWide, format: format))
            .chartOverlay { chart in
                PointerArea(chart: chart) { time, plot in
                    if let point = point(at: time), let x = chart.position(forX: point.time), let y = chart.position(forY: point.value) {
                        Rectangle().fill(.secondary).frame(width: 1, height: plot.height).position(x: plot.minX + x, y: plot.midY)
                        Circle().fill(color).stroke(Color.card, lineWidth: 2).frame(width: 9, height: 9).position(x: plot.minX + x, y: plot.minY + y)
                    }
                }
            }
            .frame(height: isWide ? 150 : 110)
        }
    }

    private func shade(_ time: DateInterval, to top: Double, _ color: Color) -> some ChartContent {
        RectangleMark(xStart: .value("Start", time.start), xEnd: .value("End", time.end), yStart: .value(title, range.lowerBound), yEnd: .value(title, top))
            .foregroundStyle(color)
    }

    /// The nearest one, unless there is nothing around that time.
    private func point(at time: Date) -> Overview.Point? {
        let next = points.partitioningIndex { $0.time >= time }
        let nearest = [next - 1, next].filter(points.indices.contains).map { points[$0] }.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
        guard let nearest else { return nil }
        // Between two points of the same run there is a line, so there is something to tell.
        let isOnLine = points.indices.contains(next) && next > 0 && points[next].run == points[next - 1].run
        let length = overview.time.upperBound.timeIntervalSince(overview.time.lowerBound)
        return isOnLine || abs(nearest.time.timeIntervalSince(time)) < length / 100 ? nearest : nil
    }
}

/// A bar for every hour or day.
private struct BatteryUseChart: View {
    let overview: Overview

    var body: some View {
        let use = overview.batteryUse, highest = use.map(\.percent).max() ?? 0
        Card {
            ChartTitle(title: overview.period == .day ? "Battery Used per Hour" : "Battery Used per Day") { time in
                let bar = time.map { time in use.last { $0.time.start <= time } ?? use.first } ?? use.last
                guard let bar else { return ("–", "") }
                let name = overview.period == .day ? overview.period.text(bar.time.start) + " to " + overview.period.text(bar.time.end) : dayText(bar.time.start)
                return ("\(Int(bar.percent.rounded()))%", time != nil ? name : overview.period == .day ? "this hour" : "today")
            }
            Chart(use, id: \.time) { bar in
                let edge = bar.time.duration * (use.count < 10 ? 0.25 : 0.14)
                RectangleMark(xStart: .value("Start", bar.time.start + edge), xEnd: .value("End", bar.time.end - edge), yStart: .value("Used", 0), yEnd: .value("Used", bar.percent))
                    .foregroundStyle(Color.battery)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
            }
            .chartXScale(domain: use.first!.time.start...use.last!.time.end)
            .chartYScale(domain: 0...max(highest * 1.1, 10))
            .modifier(Axes(overview: overview) { "\(Int($0.rounded()))%" })
            .chartOverlay { chart in
                PointerArea(chart: chart) { time, plot in
                    if let bar = use.last(where: { $0.time.start <= time }), let start = chart.position(forX: bar.time.start), let end = chart.position(forX: bar.time.end) {
                        RoundedRectangle(cornerRadius: 3).fill(.primary.opacity(0.1)).frame(width: end - start, height: plot.height).position(x: plot.minX + (start + end) / 2, y: plot.midY)
                    }
                }
            }
            .frame(height: 110)
        }
    }
}

/// Follows the pointer over a graph, and draws what belongs to that moment.
private struct PointerArea<Marker: View>: View {
    @EnvironmentObject private var pointer: Pointer
    let chart: ChartProxy
    @ViewBuilder let marker: (Date, CGRect) -> Marker

    var body: some View {
        GeometryReader { geometry in
            let plot = chart.plotFrame.map { geometry[$0] } ?? .zero
            Color.clear.contentShape(.rect).onContinuousHover { phase in
                if case .active(let point) = phase, plot.minX <= point.x, point.x <= plot.maxX {
                    pointer.time = chart.value(atX: point.x - plot.minX)
                } else {
                    pointer.time = nil
                }
            }
            if let time = pointer.time { marker(time, plot).allowsHitTesting(false) }
        }
    }
}

private struct Axes: ViewModifier {
    let overview: Overview
    var isWide = false
    let format: (Double) -> String

    func body(content: Content) -> some View {
        // A label starts at its line, so right at the end there is no room for one.
        let end = overview.time.upperBound, lastLabel = end - end.timeIntervalSince(overview.time.lowerBound) * 0.1
        content
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: isWide || overview.period == .week ? 7 : 4)) { mark in
                    AxisGridLine().foregroundStyle(.primary.opacity(0.1))
                    AxisValueLabel { if let time = mark.as(Date.self), time < lastLabel { Text(overview.period.axisText(time)) } }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { mark in
                    AxisGridLine().foregroundStyle(.primary.opacity(0.1))
                    // Of the same width everywhere, so the graphs line up.
                    AxisValueLabel { if let value = mark.as(Double.self) { Text(format(value)).frame(width: 36, alignment: .trailing) } }
                }
            }
            .chartPlotStyle { $0.clipped() }
    }
}

/// How it went each time the lid was closed.
private struct LidCloses: View {
    let overview: Overview

    var body: some View {
        let closes = overview.lidCloses.filter { $0.time.duration >= 60 }.suffix(8).reversed()
        if !closes.isEmpty {
            Card {
                Text("Lid Closed").fontWeight(.medium)
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                    GridRow {
                        ForEach(["When", "How long", "Battery", "Highest temperature"], id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .foregroundStyle(.secondary)
                    ForEach(closes, id: \.time) { close in
                        Divider()
                        GridRow {
                            Text(overview.period.text(close.time.start))
                            Text("\(text(.seconds(close.time.duration))), " + (close.time.duration - close.awake < 1 ? "stayed on" : "on for \(text(.seconds(close.awake)))"))
                            Text([close.batteryBefore, close.batteryAfter].compactMap { $0.map { "\(Int($0))%" } }.joined(separator: " → "))
                            Text(close.highestCelsius.map { text($0) } ?? "–")
                        }
                    }
                }
                .monospacedDigit()
            }
        }
    }
}

private extension Period {
    /// Like "14:32", or "Thu, Dec 24 at 14:32" for the longer periods.
    func text(_ time: Date) -> String {
        let clock = time.formatted(.dateTime.hour().minute().locale(.english))
        return self == .day ? clock : dayText(time) + " at " + clock
    }

    func axisText(_ time: Date) -> String {
        switch self {
        case .day: time.formatted(.dateTime.hour().minute().locale(.english))
        case .week: time.formatted(.dateTime.weekday().locale(.english))
        default: time.formatted(.dateTime.month().day().locale(.english))
        }
    }
}

/// Like "Thu, Dec 24".
private func dayText(_ time: Date) -> String { time.formatted(.dateTime.weekday().month().day().locale(.english)) }

private extension Locale {
    /// English like the rest of the app, but with the clock as chosen in System Settings.
    static let english: Locale = {
        var parts = Locale.Components(identifier: "en_US")
        parts.hourCycle = Locale.current.hourCycle
        return Locale(components: parts)
    }()
}

private extension Color {
    static let battery = both(light: 0x008A17, dark: 0x0AAC23)
    static let heat = both(light: 0xF47230, dark: 0xE76624)
    static let processor = both(light: 0x257DE0, dark: 0x338CED)
    static let memory = both(light: 0x6A4CE2, dark: 0x9887EF)
    static let lidClosed = Color.primary.opacity(0.1)
    static let card = both(light: 0xFFFFFF, dark: 0x191919)

    private static func both(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        })
    }
}
