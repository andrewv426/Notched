import NotchedCore
import SwiftUI

/// The top strip's save button while yt-rust plays. A check once the song is saved.
struct SaveChip: View {
    let saving: PlaylistSave
    let send: (NotchEvent) -> Void

    var body: some View {
        let saved: PlaylistChoice? = if case .saved(let p) = saving.step { p } else { nil }
        Button { send(.playlist(saving.isPicking ? .close : .open)) } label: {
            Image(systemName: saved == nil ? "text.badge.plus" : "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(saved == nil ? .white.opacity(0.75) : Phase.rest.accent)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Capsule().fill(.white.opacity(saving.isPicking ? 0.2 : 0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(saved.map { "Saved to \($0.title)" } ?? "Save to a yt-rust playlist")
    }
}

/// Covers the music page while choosing: yt-rust's playlists, or why there are none.
struct PlaylistPicker: View {
    let saving: PlaylistSave
    let send: (NotchEvent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(heading)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if case .saving = saving.step {} else {
                    Button { send(.playlist(.close)) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(.white.opacity(0.1)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                }
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 20)
        .padding(.top, 2)
        .padding(.bottom, 10)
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
                ProgressView().controlSize(.small)
                Text("Asking yt-rust…")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.6))
        case .choosing(let library):
            list(library.playlists, saving: nil)
        case .saving(let library, let chosen):
            list(library.playlists, saving: chosen)
        case .failed(let failure):
            Text(failure.explanation)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        case .idle, .saved:
            EmptyView()
        }
    }

    private func list(_ playlists: [PlaylistChoice], saving chosen: PlaylistChoice?) -> some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(playlists) { playlist in
                    Button { send(.playlist(.choose(playlist))) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "music.note.list").foregroundStyle(.white.opacity(0.5))
                            Text(playlist.title).lineLimit(1)
                            Spacer(minLength: 4)
                            if playlist == chosen { ProgressView().controlSize(.mini) }
                        }
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(playlist == chosen ? 0.14 : 0.06)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(chosen != nil)
                }
            }
        }
        .scrollIndicators(.never)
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
