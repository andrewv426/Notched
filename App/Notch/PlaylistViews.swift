import NotchedCore
import SwiftUI

/// Beside the player's name while yt-rust plays. A check once the song is saved.
struct SaveButton: View {
    let saving: PlaylistSave
    let send: (NotchEvent) -> Void

    var body: some View {
        let saved: PlaylistChoice? = if case .saved(let p) = saving.step { p } else { nil }
        let help = saved.map { "Saved to \($0.title)" } ?? "Save to a yt-rust playlist"
        Button { send(.playlist(saving.isPicking ? .close : .open)) } label: {
            ZStack {
                if saved == nil {
                    GlyphIcon(.save).transition(.blurReplace)
                } else {
                    GlyphIcon(.check).foregroundStyle(Palette.accent).transition(.blurReplace)
                }
            }
            .foregroundStyle(saving.isPicking ? Palette.ink : Palette.secondary)
            .frame(width: 24, height: 22)
            .contentShape(Rectangle())
            .animation(Motion.swap, value: saved)
        }
        .buttonStyle(Touch(hoverScale: 1.12))
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Covers the music page while choosing: yt-rust's playlists, or why there are none.
struct PlaylistPicker: View {
    let saving: PlaylistSave
    let send: (NotchEvent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(heading)
                    .font(.label(11))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if case .saving = saving.step {} else {
                    Button { send(.playlist(.close)) } label: {
                        GlyphIcon(.close, size: 11, pen: 1.8)
                            .foregroundStyle(Palette.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(Touch(hoverScale: 1.15))
                    .help("Close")
                    .accessibilityLabel("Close")
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .frame(height: 24)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var heading: String {
        switch saving.step {
        case .choosing(let library), .saving(let library, _): "Save “\(library.song.title)” to"
        default: "Save to a playlist"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch saving.step {
        case .loading:
            HStack(spacing: 8) {
                WorkingDial(size: 13)
                Text("Asking yt-rust")
            }
            .font(.label(12))
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 20)
            .padding(.top, 6)
        case .choosing(let library):
            list(library.playlists, saving: nil)
        case .saving(let library, let chosen):
            list(library.playlists, saving: chosen)
        case .failed(let failure):
            Text(failure.explanation)
                .font(.label(12))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 6)
        case .idle, .saved:
            EmptyView()
        }
    }

    private func list(_ playlists: [PlaylistChoice], saving chosen: PlaylistChoice?) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(playlists) { playlist in
                    PlaylistRow(playlist: playlist, isSaving: playlist == chosen) { send(.playlist(.choose(playlist))) }
                        .disabled(chosen != nil)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
        .scrollIndicators(.never)
        // when the list scrolls, let it fade off the rounded bottom edge instead of stopping short
        .mask(LinearGradient(stops: [.init(color: .black, location: playlists.count > 3 ? 0.7 : 1), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }
}

private struct PlaylistRow: View {
    let playlist: PlaylistChoice
    let isSaving: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                Text(playlist.title).lineLimit(1)
                Spacer(minLength: 4)
                if isSaving { WorkingDial(size: 12) }
            }
            .font(.label(13))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.fill.opacity(hovering || isSaving ? 1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension SaveFailure {
    var explanation: String {
        switch self {
        case .unreachable: "yt-rust is not answering. Update it to a version that can save from the notch."
        case .signedOut: "Connect your Google account in yt-rust to save songs."
        case .readOnly: "This yt-rust cannot edit playlists."
        case .nothingPlaying: "yt-rust is not playing anything."
        case .noPlaylists: "You have no playlists to add to. Create one in yt-rust."
        case .authExpired: "Reconnect your Google account in yt-rust."
        case .quotaExceeded: "YouTube's daily API quota is used up. Try again tomorrow."
        case .unconfirmed: "YouTube did not confirm the save. Check the playlist in yt-rust."
        case .other(let message): message
        }
    }
}
