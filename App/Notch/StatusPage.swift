import NotchedCore
import SwiftUI

private extension StatusMetric {
    var name: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .power: "Power"
        case .storage: "Storage"
        case .network: "Network"
        }
    }
}

private struct Fact: Identifiable {
    let name: String
    let value: String
    var isWarning = false

    var id: String { name }
}

private extension SystemStatus {
    /// The metric's one figure. Nil until it has been read.
    func figure(_ metric: StatusMetric) -> Quantity? {
        switch metric {
        case .cpu: cpu.map { quantity($0, for: metric) }
        case .memory: (memory?.usedShare).map { quantity($0, for: metric) }
        case .power: (powerUsesWatts ? watts : battery?.charge).map { quantity($0, for: metric) }
        case .storage: (details.disk?.usedShare).map { quantity($0, for: metric) }
        case .network: traffic.map { quantity($0, for: metric) }
        }
    }

    /// One line on what the figure is made of or where it is heading.
    var summary: String {
        switch metric {
        case .cpu: "All cores"
        case .memory:
            memory.map { "\(Quantity.memory($0.used).text) of \(Quantity.memory($0.total).text) · \($0.pressure.name)" } ?? ""
        case .power:
            switch (battery, battery?.minutesLeft.map(Quantity.duration)) {
            case (nil, _): "From the wall"
            case (let battery?, let time?) where battery.isCharging: "Charging, full in \(time)"
            case (let battery?, nil) where battery.isCharging: "Charging"
            case (let battery?, let time?) where battery.source == .battery: "On battery, \(time) left"
            case (let battery?, _): battery.source == .battery ? "On battery" : "Plugged in"
            }
        case .storage: "Startup disk"
        case .network: "Wi-Fi and Ethernet"
        }
    }

    var facts: [Fact] {
        let warns = needsAttention(metric)
        switch metric {
        case .cpu:
            return coreKinds.map { Fact(name: $0.kind, value: Quantity.percent($0.load).text) }
                + [details.gpu.map { Fact(name: "GPU", value: Quantity.percent($0).text) }].compactMap { $0 }
                + [Fact(name: "Thermals", value: details.heat.name, isWarning: warns)]
        case .memory:
            guard let memory else { return [] }
            return [Fact(name: "Apps", value: Quantity.memory(memory.app).text),
                    Fact(name: "Wired", value: Quantity.memory(memory.wired).text),
                    Fact(name: "Compressed", value: Quantity.memory(memory.compressed).text),
                    Fact(name: "Swap", value: Quantity.memory(memory.swap).text)]
        case .power:
            guard let battery else { return [] }
            var facts = [Fact(name: "Battery", value: Quantity.percent(battery.charge).text, isWarning: warns)]
            if case .adapter(let watts?) = battery.source { facts.append(Fact(name: "Adapter", value: "\(watts) W")) }
            if let health = battery.health { facts.append(Fact(name: "Health", value: Quantity.percent(health).text)) }
            if let cycles = battery.cycles { facts.append(Fact(name: "Cycles", value: "\(cycles)")) }
            return facts
        case .storage:
            guard let disk = details.disk else { return [] }
            return [Fact(name: "Used", value: Quantity.storage(disk.used).text),
                    Fact(name: "Available", value: Quantity.storage(disk.available).text, isWarning: warns),
                    Fact(name: "Total", value: Quantity.storage(disk.total).text)]
        case .network:
            guard let download, let upload else { return [] }
            return [Fact(name: "Down", value: Quantity.rate(download).text), Fact(name: "Up", value: Quantity.rate(upload).text)]
        }
    }
}

private extension MemoryUse.Pressure {
    var name: String {
        switch self {
        case .normal: "Normal"
        case .high: "High pressure"
        case .critical: "Critical pressure"
        }
    }
}

private extension SystemDetails.Heat {
    var name: String {
        switch self {
        case .normal: "Normal"
        case .warm: "Warm"
        case .hot: "Hot"
        case .critical: "Critical"
        }
    }
}

/// How the Mac is doing: one figure for each metric, and the last five minutes and the details of the
/// one that is picked, or the apps using it.
struct StatusPage: View {
    let system: SystemStatus
    let send: (NotchEvent) -> Void
    /// The slot under the pointer.
    @State private var pointed: Int?

    var body: some View {
        ZStack {
            if let board = system.usage {
                AppUsageView(board: board, disk: system.details.disk, send: send).transition(.blurReplace)
            } else {
                overview.transition(.blurReplace)
            }
        }
        .animation(Motion.swap, value: system.usage?.metric)
    }

    private var overview: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(system.metrics, id: \.self) { metric in
                    // a second click on the picked figure goes into it
                    Button { send(metric == system.metric ? .showUsage(true) : .showMetric(metric)) } label: { tile(metric) }
                        .buttonStyle(Touch(hoverScale: 1.03))
                        .accessibilityAddTraits(metric == system.metric ? .isSelected : [])
                }
            }
            .selectionBackground(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12)

            VStack(spacing: 6) {
                HStack {
                    Text(system.summary).foregroundStyle(Palette.secondary)
                    Spacer()
                    if system.metric != .storage { Text(caption).foregroundStyle(Palette.tertiary) }
                    Button { send(.showUsage(true)) } label: {
                        HStack(spacing: 3) {
                            Text("By app")
                            GlyphIcon(.forward, size: 9, pen: 2)
                        }
                        .padding(.leading, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(Touch(hoverScale: 1.05))
                    .foregroundStyle(Palette.ink)
                }
                .font(.label(11).monospacedDigit())
                .contentTransition(.opacity)
                .lineLimit(1)
                chart.frame(height: 40)
            }
            .padding(.top, 12)
            .padding(.horizontal, 20)

            HStack(spacing: 0) {
                ForEach(system.facts) { fact in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fact.name).font(.label(10)).foregroundStyle(Palette.tertiary)
                        Text(fact.value)
                            .font(.label(12).monospacedDigit())
                            .foregroundStyle(fact.isWarning ? Palette.accent : Palette.ink)
                            .contentTransition(.opacity)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                // always four columns, so the facts line up from one metric to the next
                ForEach(min(system.facts.count, 4)..<4, id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
            .id(system.metric)
            .transition(.blurReplace)
            .padding(.top, 10)
            .padding(.horizontal, 20)
        }
        .padding(.top, 4)
        .onChange(of: system.metric) { pointed = nil }
        .animation(Motion.swap, value: system)
    }

    private func tile(_ metric: StatusMetric) -> some View {
        let selected = metric == system.metric, warns = system.needsAttention(metric)
        let figure = system.figure(metric)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                if warns { GlyphIcon(.alert, size: 9, pen: 2) }
                Text(metric.name)
            }
            .font(.label(11))
            .foregroundStyle(warns ? Palette.accent : selected ? Palette.ink : Palette.tertiary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(figure?.value ?? "–")
                    .font(.figure(20))
                    .foregroundStyle(selected ? Palette.ink : Palette.secondary)
                    .contentTransition(.opacity)
                Text(figure?.unit ?? "").font(.label(10)).foregroundStyle(Palette.tertiary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            // a figure shrunk to fit keeps its name level with the others
            .frame(height: 25)
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 48)
        .selectedInRow(selected)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var chart: some View {
        if system.metric == .storage {
            // a mark at each end, so 0 and 100% both have one
            let reached = (system.details.disk?.usedShare).map { Int(($0 * 60).rounded()) }
            Notches(count: 61, lit: reached ?? 0, head: reached, majorEvery: 6, height: 34)
                .transition(.opacity)
        } else {
            HistoryBars(history: system.history(of: system.metric), top: system.chartTop(of: system.metric), pointed: $pointed)
                .transition(.opacity)
        }
    }

    /// The highest of the five minutes, or the bar under the pointer.
    private var caption: String {
        let history = system.history(of: system.metric)
        if let pointed, history.slots.indices.contains(pointed) {
            let seconds = (history.slots.count - 1 - pointed) * 5
            let when = switch (seconds / 60, seconds % 60) {
            case (0, 0): "Now"
            case (0, let seconds): "\(seconds)s ago"
            case (let minutes, 0): "\(minutes)m ago"
            case (let minutes, let seconds): "\(minutes)m \(seconds)s ago"
            }
            return "\(when), \(history.slots[pointed].map { system.quantity($0, for: system.metric).text } ?? "not measured")"
        }
        // a full battery is no peak
        let highest = system.metric == .power && !system.powerUsesWatts ? "high" : "peak"
        return history.peak.map { "5 min \(highest) \(system.quantity($0, for: system.metric).text)" } ?? ""
    }
}

/// Five minutes as a row of bars, the newest in the accent. Each bar keeps its slot, so the row moves
/// left as time passes, and picking another metric changes only the heights.
private struct HistoryBars: View {
    let history: SystemHistory
    let top: Double
    /// The place in the row under the pointer.
    @Binding var pointed: Int?
    @State private var risen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Bar: Identifiable {
        let id: Int
        let place: Int
        let value: Double?
    }

    private var newest: Int { history.slots.count - 1 }

    private var bars: [Bar] {
        history.slots.enumerated().map { Bar(id: history.first + $0, place: $0, value: $1) }
    }

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(bars) { bar in
                    let height = risen || reduceMotion ? max((bar.value ?? 0) / top * proxy.size.height, 2) : 2
                    UnevenRoundedRectangle(topLeadingRadius: 1.5, topTrailingRadius: 1.5)
                        .fill(color(bar))
                        .frame(width: 4, height: height)
                        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.72).delay(0.18 * Double(bar.place) / 60),
                                   value: height)
                        // every bar but the last carries the gap to its right, so both ends sit flush
                        .frame(maxWidth: bar.place == newest ? 4 : .infinity, alignment: .leading)
                        .transition(.identity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let at) = phase, proxy.size.width > 0 {
                    pointed = min(max(Int(at.x / proxy.size.width * Double(history.slots.count)), 0), newest)
                } else {
                    pointed = nil
                }
            }
        }
        .onAppear { risen = true }
        .accessibilityHidden(true)
    }

    private func color(_ bar: Bar) -> Color {
        if bar.value == nil { return Palette.unlit }
        if bar.place == pointed { return Palette.ink }
        return bar.place == newest ? Palette.accent : Palette.secondary
    }
}
