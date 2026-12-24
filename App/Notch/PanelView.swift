import NotchedCore
import SwiftUI

extension PanelPage {
    var title: String {
        switch self {
        case .timer: "Timer"
        case .music: "Music"
        case .agents: "Agents"
        case .status: "Status"
        }
    }
}

/// The open notch. The strip beside the camera names what is on screen and holds the tabs, which
/// never move; the page below slides the way the tabs do.
struct ExpandedPanel: View {
    let state: NotchState
    let artwork: ArtworkCache
    let send: (NotchEvent) -> Void
    @State private var travel = Travel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let wing = max((state.activeRect.width - state.geometry.notch.width) / 2, 0)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                title
                    .id(state.page)
                    .transition(.opacity)
                    .padding(.leading, 20)
                    .frame(width: wing, alignment: .leading)
                Color.clear.frame(width: state.geometry.notch.width)
                Group {
                    if state.surface.mode == .editing {
                        HStack(spacing: 6) {
                            Text("minutes, then")
                            GlyphIcon(.enter, size: 11)
                        }
                        .font(.label(11))
                        .foregroundStyle(Palette.tertiary)
                        .transition(.opacity)
                    } else {
                        Tabs(state: state) { page in
                            let order = state.pages
                            travel.forward = (order.firstIndex(of: page) ?? 0) > (order.firstIndex(of: state.page) ?? 0)
                            send(.showPage(page))
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.trailing, 14)
                .frame(width: wing, alignment: .trailing)
            }
            .frame(height: state.geometry.notch.height)
            .modifier(Arrive(order: 0))

            page
                .id(state.page)
                .transition(PageSlide(travel: travel, reduceMotion: reduceMotion))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .modifier(Arrive(order: 1))
        }
        .animation(Motion.swap, value: state.page)
        .animation(Motion.swap, value: state.surface.mode)
        .animation(Motion.swap, value: state.pages)
    }

    @ViewBuilder
    private var title: some View {
        switch state.page {
        case .timer: TimerTitle(state: state)
        case .music:
            if let playing = state.media.nowPlaying {
                HStack(spacing: 10) {
                    PlayerLabel(player: playing.player)
                    if playing.player.savesToPlaylists { SaveButton(saving: state.saving, send: send) }
                }
            }
        case .agents, .status: StripLabel(state.page.title)
        }
    }

    @ViewBuilder
    private var page: some View {
        switch state.page {
        case .timer: TimerPage(state: state, send: send)
        case .music:
            ZStack {
                if state.saving.isPicking {
                    PlaylistPicker(saving: state.saving, send: send).transition(.blurReplace)
                } else if let playing = state.media.nowPlaying {
                    MusicPage(nowPlaying: playing, volume: state.media.volume, artwork: artwork, send: send)
                        .transition(.blurReplace)
                }
            }
            .animation(Motion.swap, value: state.saving.isPicking)
        case .agents: AgentPage(agents: state.agents, send: send)
        case .status: StatusPage(system: state.system, send: send)
        }
    }
}

struct StripLabel: View {
    let text: String
    var color = Palette.secondary

    init(_ text: String, color: Color = Palette.secondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.label(12))
            .foregroundStyle(color)
            .lineLimit(1)
            .contentTransition(.opacity)
    }
}

/// One icon per page, always in the same order, with a pill that glides to the open one.
private struct Tabs: View {
    let state: NotchState
    let open: (PanelPage) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(state.pages, id: \.self) { page in
                let selected = page == state.page
                Button { open(page) } label: {
                    icon(page)
                        .foregroundStyle(selected ? Palette.ink : Palette.tertiary)
                        .frame(width: 25, height: 22)
                        .overlay(alignment: .topTrailing) {
                            if page == .agents, !selected, !state.agents.attention.isEmpty {
                                Circle().fill(Palette.accent).frame(width: 5, height: 5).offset(x: -3, y: 3)
                            }
                        }
                        .selectedInRow(selected)
                        .contentShape(Capsule())
                }
                .buttonStyle(Touch(hoverScale: 1.1))
                .help(page.title)
                .accessibilityLabel(page.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .selectionBackground(Capsule())
    }

    @ViewBuilder
    private func icon(_ page: PanelPage) -> some View {
        switch page {
        case .timer: GlyphIcon(.timer)
        case .music: Bars(playing: state.media.nowPlaying?.isPlaying == true, height: 11)
        case .agents: GlyphIcon(.agents)
        case .status: GlyphIcon(.status)
        }
    }
}
