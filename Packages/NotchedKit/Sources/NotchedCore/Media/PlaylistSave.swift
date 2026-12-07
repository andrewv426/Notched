import Foundation

extension Player {
    /// yt-rust, the YouTube Music client. Now-playing reports carry no video id and Notched holds no
    /// Google credential, so saving goes through yt-rust: it knows the exact song and owns the account.
    public static let ytRustBundleID = "app.ytrust.YtRust"

    /// Whether the music page offers to save the song to a playlist.
    public var savesToPlaylists: Bool { bundleID == Self.ytRustBundleID }
}

/// The song yt-rust says is playing, by its YouTube video id.
public struct SavableSong: Equatable, Sendable {
    public let videoID: String
    public let title: String
    public let artists: [String]

    public init(videoID: String, title: String, artists: [String]) {
        self.videoID = videoID
        self.title = title
        self.artists = artists
    }
}

public struct PlaylistChoice: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// What yt-rust offers: the song it plays and the playlists the account can add to.
public struct YtRustLibrary: Equatable, Sendable {
    public let song: SavableSong
    public let playlists: [PlaylistChoice]

    public init(song: SavableSong, playlists: [PlaylistChoice]) {
        self.song = song
        self.playlists = playlists
    }
}

public enum SaveFailure: Equatable, Sendable {
    /// Nothing answers on the socket: a yt-rust from before the control socket.
    case unreachable
    case signedOut
    case readOnly
    case nothingPlaying
    case noPlaylists
    case authExpired
    case quotaExceeded
    /// YouTube took the request but never confirmed it, so the song may or may not be saved.
    case unconfirmed
    case other(String)
}

/// What the user does in the save picker.
public enum PlaylistAction: Equatable, Sendable {
    case open
    case choose(PlaylistChoice)
    case close
}

public enum LinkCommand: Equatable, Sendable {
    case library
    case add(videoID: String, playlistID: String)
}

/// The last command for yt-rust. `id` is its identity for the shell, which sends each id once and
/// answers with `.playlistReply(id, …)`.
public struct LinkRequest: Equatable, Sendable {
    public let id: Int
    public let command: LinkCommand
}

public enum LinkReply: Equatable, Sendable {
    case library(YtRustLibrary)
    case added
    case failed(SaveFailure)
}

/// Saving the playing song to a yt-rust playlist: open the picker, yt-rust lists the playlists,
/// pick one, yt-rust adds the song. The mutators are internal; only `NotchState.reduce` calls them.
public struct PlaylistSave: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case idle
        case loading
        case choosing(YtRustLibrary)
        case saving(YtRustLibrary, PlaylistChoice)
        /// Stays for the same song, so reopening the notch still shows where it went.
        case saved(PlaylistChoice)
        case failed(SaveFailure)
    }

    public private(set) var step: Step = .idle
    public private(set) var request: LinkRequest?
    /// The song the step is about. Another song, or none, ends the step.
    private var subject: Subject?

    private struct Subject: Equatable, Sendable {
        let player: Player
        let title: String
        let artist: String?

        init(_ n: NowPlaying) {
            player = n.player
            title = n.track.title
            artist = n.track.artist
        }
    }

    init() {}

    /// Whether the picker covers the music page.
    public var isPicking: Bool {
        switch step {
        case .loading, .choosing, .saving, .failed: true
        case .idle, .saved: false
        }
    }

    // MARK: Changes, called only by `NotchState.reduce`

    mutating func perform(_ action: PlaylistAction, playing: NowPlaying?) {
        switch action {
        case .open:
            guard let playing, playing.player.savesToPlaylists else { return }
            switch step {
            case .loading, .saving: return
            case .idle, .choosing, .saved, .failed: break
            }
            subject = Subject(playing)
            step = .loading
            issue(.library)
        case .choose(let playlist):
            guard case .choosing(let library) = step, library.playlists.contains(playlist) else { return }
            step = .saving(library, playlist)
            issue(.add(videoID: library.song.videoID, playlistID: playlist.id))
        case .close:
            switch step {
            case .loading, .choosing, .failed: step = .idle
            case .idle, .saving, .saved: break
            }
        }
    }

    /// Takes a reply to the latest request only: a reply to one the user has moved past changes nothing.
    mutating func receive(_ reply: LinkReply, for id: Int) {
        guard id == request?.id else { return }
        switch (step, reply) {
        case (.loading, .library(let library)):
            step = library.playlists.isEmpty ? .failed(.noPlaylists) : .choosing(library)
        case (.saving(_, let playlist), .added):
            step = .saved(playlist)
        case (.loading, .failed(let failure)), (.saving, .failed(let failure)):
            step = .failed(failure)
        default:
            break
        }
    }

    /// Closing the page closes the picker, and another song ends the step. A save already sent
    /// waits for its reply either way. Idempotent.
    mutating func settle(showingMusic: Bool, playing: NowPlaying?) {
        if case .saving = step { return }
        if step != .idle, playing.map(Subject.init) != subject {
            step = .idle
        }
        if !showingMusic, isPicking { step = .idle }
        if step == .idle { subject = nil }
    }

    private mutating func issue(_ command: LinkCommand) {
        request = LinkRequest(id: (request?.id ?? 0) + 1, command: command)
    }
}

/// yt-rust's control protocol, version 1: one JSON line each way per connection, on a socket in
/// yt-rust's Application Support folder.
public enum YtRustWire {
    public static let version = 1

    public static func requestLine(_ command: LinkCommand) -> Data {
        var body: [String: Any] = ["v": version]
        switch command {
        case .library:
            body["op"] = "library"
        case .add(let videoID, let playlistID):
            body["op"] = "add"
            body["video_id"] = videoID
            body["playlist_id"] = playlistID
        }
        var line = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
        line.append(0x0A)
        return line
    }

    /// Reads yt-rust's reply to `command`. A reply that does not parse is a failure, never a success.
    public static func reply(to command: LinkCommand, line: Data) -> LinkReply {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: line) else {
            return .failed(.other("yt-rust sent a reply Notched does not understand."))
        }
        guard reply.ok else { return .failed(failure(code: reply.error, message: reply.message)) }
        switch command {
        case .add:
            return .added
        case .library:
            guard let song = reply.song, let playlists = reply.playlists else {
                return .failed(.other("yt-rust sent a reply Notched does not understand."))
            }
            return .library(YtRustLibrary(
                song: SavableSong(videoID: song.video_id, title: song.title, artists: song.artists ?? []),
                playlists: playlists.map { PlaylistChoice(id: $0.id, title: $0.title) }))
        }
    }

    private static func failure(code: String?, message: String?) -> SaveFailure {
        switch code {
        case "signed_out": .signedOut
        case "read_only": .readOnly
        case "nothing_playing": .nothingPlaying
        case "auth_expired": .authExpired
        case "quota_exceeded": .quotaExceeded
        case "unconfirmed": .unconfirmed
        default: .other(message ?? "yt-rust could not save the song.")
        }
    }

    private struct Reply: Decodable {
        let ok: Bool
        let error: String?
        let message: String?
        let song: Song?
        let playlists: [Playlist]?

        struct Song: Decodable {
            let video_id: String
            let title: String
            let artists: [String]?
        }

        struct Playlist: Decodable {
            let id: String
            let title: String
        }
    }
}
