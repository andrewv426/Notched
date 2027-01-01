import AppKit
import NotchedCore
import SwiftUI

/// The music page: artwork, title and transport on top; the scrubber and the Mac's volume below.
/// Stop is in the right-click menu.
struct MusicPage: View {
    let nowPlaying: NowPlaying
    let volume: OutputVolume?
    let artwork: ArtworkCache
    let send: (NotchEvent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                song
                    .id([nowPlaying.track.title, nowPlaying.track.artist])
                    .transition(.blurReplace)
                Spacer(minLength: 6)
                HStack(spacing: 6) {
                    skip(.previous, "Previous", .previous)
                    RoundButton(help: nowPlaying.isPlaying ? "Pause" : "Play", prominent: true) {
                        send(.media(.togglePlayPause))
                    } icon: {
                        PlayPause(isPlaying: nowPlaying.isPlaying)
                    }
                    skip(.next, "Next", .next)
                }
            }
            .frame(maxHeight: .infinity)
            .animation(Motion.swap, value: nowPlaying.track)

            HStack(spacing: 20) {
                if nowPlaying.canSeek {
                    Scrubber(nowPlaying: nowPlaying) { send(.media(.seek(to: $0))) }
                } else {
                    Text("Live").font(.label(11)).foregroundStyle(Palette.accent)
                    Spacer(minLength: 0)
                }
                if let volume {
                    VolumeSlider(volume: volume) { send(.media(.setVolume($0))) }
                }
            }
            .frame(height: 24)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 20)
    }

    private var song: some View {
        HStack(spacing: 13) {
            Artwork(image: artwork.image(for: nowPlaying.track.artwork), player: nowPlaying.player, size: 50, corner: 11)
            VStack(alignment: .leading, spacing: 3) {
                Text(nowPlaying.track.title)
                    .font(.label(14, .semibold))
                    .foregroundStyle(Palette.ink)
                HStack(spacing: 10) {
                    if let artist = nowPlaying.track.artist {
                        Text(artist).layoutPriority(1)
                    }
                    if let album = nowPlaying.track.album {
                        Text(album).foregroundStyle(Palette.tertiary)
                    }
                }
                .font(.label(12))
                .foregroundStyle(Palette.secondary)
            }
            .lineLimit(1)
        }
    }

    private func skip(_ glyph: Glyph, _ help: String, _ action: MediaAction) -> some View {
        Button { send(.media(action)) } label: {
            GlyphIcon(glyph, size: 16)
                .foregroundStyle(Palette.ink)
                .frame(width: 32, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1.12))
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The player's icon and name, for the music page's top strip.
struct PlayerLabel: View {
    let player: Player

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: AppIcons.icon(for: player.bundleID)).resizable().frame(width: 14, height: 14)
            StripLabel(player.name)
        }
    }
}

/// The track's artwork, or the player's icon when the player sends none.
struct Artwork: View {
    let image: NSImage?
    let player: Player
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        } else {
            Image(nsImage: AppIcons.icon(for: player.bundleID)).resizable().frame(width: size, height: size)
        }
    }
}

/// A row of notches to click or drag along. `value` is where the finger is, 0 to 1, while it is down.
private struct NotchSlider: View {
    let count: Int
    let fraction: Double
    var showsHead = false
    let label: String
    let changed: (Double) -> Void
    let ended: () -> Void
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        let reached = Int((fraction * Double(count - 1)).rounded())
        GeometryReader { proxy in
            Notches(count: count, lit: showsHead ? reached : fraction > 0 ? reached + 1 : 0, head: showsHead ? reached : nil,
                    height: hovering || dragging ? 13 : 10, ripples: !dragging)
                .animation(Motion.touch, value: hovering || dragging)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged {
                        guard proxy.size.width > 0 else { return }
                        dragging = true
                        changed(min(max($0.location.x / proxy.size.width, 0), 1))
                    }
                    .onEnded { _ in
                        dragging = false
                        ended()
                    })
        }
        .frame(height: 24)
        .onHover { hovering = $0 }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

/// Elapsed time, a bar to click or drag, and time left. A drag is shown locally and seeks once,
/// on release, so one drag starts one adapter process.
private struct Scrubber: View {
    let nowPlaying: NowPlaying
    let seek: (Duration) -> Void
    @State private var dragged: Double?

    var body: some View {
        if nowPlaying.isPlaying, dragged == nil {
            TimelineView(.periodic(from: .now, by: 1)) { _ in bar(at: .now) }
        } else {
            bar(at: .now)
        }
    }

    private func bar(at now: Instant) -> some View {
        let duration = nowPlaying.track.duration ?? .zero
        let fraction = dragged ?? nowPlaying.fractionPlayed(at: now) ?? 0
        let elapsed = Int((duration * fraction).components.seconds)
        return HStack(spacing: 10) {
            Text(Readout(wholeSeconds: elapsed).text)
            NotchSlider(count: 41, fraction: fraction, showsHead: true, label: "Position") { dragged = $0 } ended: {
                if let dragged { seek(duration * dragged) }
                dragged = nil
            }
            Text("-" + Readout(wholeSeconds: Int(duration.components.seconds) - elapsed).text)
        }
        .font(.label(11).monospacedDigit())
        .foregroundStyle(Palette.secondary)
    }
}

/// The Mac's output volume. It follows a drag continuously, as the system slider does.
private struct VolumeSlider: View {
    let volume: OutputVolume
    let set: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        let level = dragged ?? (volume.isMuted ? 0 : volume.level)
        HStack(spacing: 8) {
            GlyphIcon(level == 0 ? .speakerOff : level < 0.5 ? .speakerLow : .speaker, size: 14)
                .foregroundStyle(Palette.secondary)
            NotchSlider(count: 11, fraction: level, label: "Mac volume") {
                dragged = $0
                set($0)
            } ended: {
                dragged = nil
            }
            .frame(width: 62)
        }
        .help("Mac volume")
    }
}

/// App icons by bundle id, looked up once.
@MainActor
enum AppIcons {
    private static var icons: [String: NSImage] = [:]

    static func icon(for bundleID: String) -> NSImage {
        if let icon = icons[bundleID] { return icon }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .application)
        icons[bundleID] = icon
        return icon
    }
}
