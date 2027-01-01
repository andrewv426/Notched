import NotchedCore
import SwiftUI

private extension StatusMetric {
    var usageTitle: String {
        switch self {
        case .cpu: "CPU by app"
        case .memory: "Memory by app"
        case .disk: "Disk by app"
        case .network: "Network by app"
        case .power: "Processor power by app"
        }
    }

    func amount(_ value: Double) -> Quantity {
        switch self {
        case .cpu: .share(value)
        case .memory: .memory(value)
        case .disk, .network: .rate(value)
        case .power: .draw(value)
        }
    }
}

/// The apps using one metric, largest first, each with its helpers counted in.
struct AppUsageView: View {
    let board: AppUsageBoard
    let send: (NotchEvent) -> Void

    private struct Row: Identifiable {
        let id: String
        let name: String
        let note: String
        let value: Quantity
        /// Against the largest row.
        let share: Double
    }

    private var rows: [Row] {
        let listed = (board.rows ?? []).map { app in
            (app, board.metric.amount(app.value))
        }.filter { $0.1.value != "0" }
        let top = listed.first?.0.value ?? 1
        return listed.map { app, value in
            let note = if board.metric == .network, app.upload >= 1000 {
                "↑ \(Quantity.rate(app.upload).text)"
            } else if board.metric == .disk, app.write >= 1000 {
                "↑ \(Quantity.rate(app.write).text)"
            } else if app.processes > 1 {
                "\(app.processes) processes"
            } else {
                ""
            }
            return Row(id: app.id, name: app.name, note: note, value: value,
                       share: app.value / top)
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Button { send(.showUsage(false)) } label: {
                    HStack(spacing: 5) {
                        GlyphIcon(.back, size: 10, pen: 2)
                        Text(board.metric.usageTitle)
                    }
                    .frame(height: 18)
                    .contentShape(Rectangle())
                }
                .buttonStyle(Touch(hoverScale: 1.03))
                .foregroundStyle(Palette.ink)
                .accessibilityLabel("\(board.metric.usageTitle), back to Status")
                Spacer()
            }
            .font(.label(11).monospacedDigit())
            .padding(.horizontal, 20)

            list.frame(maxHeight: .infinity)
        }
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var list: some View {
        let rows = rows
        if rows.isEmpty {
            let nothing = board.metric == .power ? "No energy by app from this Mac" : "Nothing right now"
            Text(board.rows == nil ? "Measuring…" : nothing)
                .font(.label(12))
                .foregroundStyle(Palette.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(rows) { row($0).transition(.blurReplace) }
                }
                .padding(.horizontal, 20)
                .animation(Motion.swap, value: board.rows)
            }
            .scrollIndicators(.never)
        }
    }

    private func row(_ row: Row) -> some View {
        HStack(spacing: 8) {
            Text(row.name).foregroundStyle(Palette.ink).truncationMode(.middle)
            Text(row.note).font(.label(10)).foregroundStyle(Palette.tertiary).layoutPriority(1)
            Spacer(minLength: 0)
            Capsule()
                .fill(Palette.secondary)
                .frame(width: row.share > 0 ? max(60 * row.share, 2) : 0, height: 3)
                .frame(width: 60, alignment: .leading)
            Text(row.value.text)
                .foregroundStyle(Palette.secondary)
                .contentTransition(.opacity)
                .frame(width: 62, alignment: .trailing)
        }
        .font(.label(11).monospacedDigit())
        .lineLimit(1)
        .frame(height: 19)
        .accessibilityElement(children: .combine)
    }
}
