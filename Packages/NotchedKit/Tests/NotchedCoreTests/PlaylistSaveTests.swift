import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import NotchedCore

private let t0 = ContinuousClock.now
private let geometry = NotchGeometry(
    screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    hardwareNotch: CGRect(x: 662, y: 950, width: 188, height: 32)
)
private let onNotch = CGPoint(x: 756, y: 970)
private let farAway = CGPoint(x: 100, y: 100)

private let ytRust = Player(bundleID: Player.ytRustBundleID, name: "yt-rust")
private let spotify = Player(bundleID: "com.spotify.client", name: "Spotify")

private func song(_ title: String = "Can I Call You Rose?", on player: Player = ytRust) -> NowPlaying {
    NowPlaying(player: player, track: Track(title: title, artist: "Thee Sacred Souls", duration: .seconds(190)),
               playback: .playing(elapsed: .seconds(10), instant: t0, rate: 1))
}

private let chill = PlaylistChoice(id: "PLchill", title: "Chill")
private let gym = PlaylistChoice(id: "PLgym", title: "Gym")
private let library = YtRustLibrary(
    song: SavableSong(videoID: "dQw4w9WgXcQ", title: "Can I Call You Rose?", artists: ["Thee Sacred Souls"]),
    playlists: [chill, gym])

/// The music page open on `n`.
private func musicPage(_ n: NowPlaying = song()) -> NotchState {
    var s = NotchState(geometry: geometry, now: t0)
    s.reduce(.nowPlaying(n), at: t0)
    s.reduce(.pointerDown(onNotch), at: t0)
    return s
}

/// Sends `reply` to the request in flight.
private func answer(_ s: inout NotchState, _ reply: LinkReply) {
    s.reduce(.playlistReply(s.saving.request!.id, reply), at: t0)
}

@Suite struct SavingToAPlaylist {
    @Test func offeredOnlyWhileYtRustPlays() {
        #expect(ytRust.savesToPlaylists)
        #expect(!spotify.savesToPlaylists)

        var s = musicPage(song(on: spotify))
        #expect(s.page == .music)
        s.reduce(.playlist(.open), at: t0)
        #expect(s.saving.step == .idle && s.saving.request == nil, "Spotify cannot save to a yt-rust playlist")
    }

    @Test func pickingAPlaylistSavesTheSongYtRustNamed() {
        var s = musicPage()
        s.reduce(.playlist(.open), at: t0)
        #expect(s.saving.step == .loading && s.saving.isPicking)
        #expect(s.saving.request?.command == .library)

        answer(&s, .library(library))
        #expect(s.saving.step == .choosing(library))

        s.reduce(.playlist(.choose(gym)), at: t0)
        #expect(s.saving.step == .saving(library, gym))
        #expect(s.saving.request?.command == .add(videoID: "dQw4w9WgXcQ", playlistID: "PLgym"))

        answer(&s, .added)
        #expect(s.saving.step == .saved(gym) && !s.saving.isPicking)
    }

    @Test func savedStaysForTheSongAndEndsWithTheNextOne() {
        var s = musicPage()
        s.reduce(.playlist(.open), at: t0)
        answer(&s, .library(library))
        s.reduce(.playlist(.choose(chill)), at: t0)
        answer(&s, .added)

        s.reduce(.pointerDown(farAway), at: t0)
        s.reduce(.pointerDown(onNotch), at: t0)
        #expect(s.saving.step == .saved(chill), "reopening the notch still shows where the song went")

        s.reduce(.nowPlaying(song("Next Song")), at: t0)
        #expect(s.saving.step == .idle)
    }

    @Test func aReplyToAnOlderRequestChangesNothing() {
        var s = musicPage()
        s.reduce(.playlist(.open), at: t0)
        let first = s.saving.request!.id
        s.reduce(.playlist(.close), at: t0)
        s.reduce(.playlist(.open), at: t0)
        s.reduce(.playlistReply(first, .failed(.signedOut)), at: t0)
        #expect(s.saving.step == .loading)

        answer(&s, .library(library))
        s.reduce(.playlist(.choose(chill)), at: t0)
        s.reduce(.playlistReply(first, .added), at: t0)
        #expect(s.saving.step == .saving(library, chill), "a stale success does not confirm the save")
    }

    @Test func failuresStayOnThePickerUntilClosed() {
        var s = musicPage()
        s.reduce(.playlist(.open), at: t0)
        answer(&s, .failed(.signedOut))
        #expect(s.saving.step == .failed(.signedOut) && s.saving.isPicking)
        s.reduce(.playlist(.close), at: t0)
        #expect(s.saving.step == .idle)

        s.reduce(.playlist(.open), at: t0)
        answer(&s, .library(YtRustLibrary(song: library.song, playlists: [])))
        #expect(s.saving.step == .failed(.noPlaylists))

        s.reduce(.playlist(.open), at: t0)
        answer(&s, .library(library))
        s.reduce(.playlist(.choose(gym)), at: t0)
        answer(&s, .failed(.quotaExceeded))
        #expect(s.saving.step == .failed(.quotaExceeded))
    }

    @Test func choosingAPlaylistNotOfferedDoesNothing() {
        var s = musicPage()
        s.reduce(.playlist(.choose(chill)), at: t0)
        #expect(s.saving.step == .idle, "nothing to choose from before yt-rust answers")
        s.reduce(.playlist(.open), at: t0)
        answer(&s, .library(library))
        let request = s.saving.request
        s.reduce(.playlist(.choose(PlaylistChoice(id: "PLother", title: "Other"))), at: t0)
        #expect(s.saving.step == .choosing(library) && s.saving.request == request)
    }

    @Test func closingTheNotchClosesThePickerButNotASaveInFlight() {
        var s = musicPage()
        s.reduce(.playlist(.open), at: t0)
        answer(&s, .library(library))
        s.reduce(.pointerDown(farAway), at: t0)
        #expect(s.saving.step == .idle)

        s.reduce(.pointerDown(onNotch), at: t0)
        s.reduce(.playlist(.open), at: t0)
        answer(&s, .library(library))
        s.reduce(.playlist(.choose(chill)), at: t0)
        s.reduce(.pointerDown(farAway), at: t0)
        s.reduce(.playlist(.close), at: t0)
        answer(&s, .added)
        #expect(s.saving.step == .saved(chill))
    }

    @Test func thePickerOpensOnlyOnTheMusicPage() {
        var s = musicPage()
        s.reduce(.showPage(.timer), at: t0)
        s.reduce(.playlist(.open), at: t0)
        #expect(s.saving.step == .idle)

        s.reduce(.showPage(.music), at: t0)
        s.reduce(.playlist(.open), at: t0)
        s.reduce(.showPage(.timer), at: t0)
        #expect(s.saving.step == .idle, "leaving the music page closes the picker")
    }
}

@Suite struct YtRustProtocol {
    @Test func requestsAreOneJSONLine() {
        let library = String(decoding: YtRustWire.requestLine(.library), as: UTF8.self)
        #expect(library == #"{"op":"library","v":1}"# + "\n")
        let add = String(decoding: YtRustWire.requestLine(.add(videoID: "dQw4w9WgXcQ", playlistID: "PLgym")), as: UTF8.self)
        #expect(add == #"{"op":"add","playlist_id":"PLgym","v":1,"video_id":"dQw4w9WgXcQ"}"# + "\n")
    }

    /// The reply lines are the ones yt-rust's `control` tests expect it to send.
    @Test func repliesBecomeLinkReplies() {
        let listing = #"{"ok":true,"song":{"video_id":"dQw4w9WgXcQ","title":"Can I Call You Rose?","artists":["Thee Sacred Souls"]},"playlists":[{"id":"PLchill","title":"Chill"},{"id":"PLgym","title":"Gym"}]}"#
        #expect(YtRustWire.reply(to: .library, line: Data(listing.utf8)) == .library(library))
        #expect(YtRustWire.reply(to: .add(videoID: "a", playlistID: "b"), line: Data(#"{"ok":true}"#.utf8)) == .added)

        let failures: [(String, SaveFailure)] = [
            ("signed_out", .signedOut), ("read_only", .readOnly), ("nothing_playing", .nothingPlaying),
            ("auth_expired", .authExpired), ("quota_exceeded", .quotaExceeded), ("unconfirmed", .unconfirmed),
            ("failed", .other("HTTP 500")),
        ]
        for (code, failure) in failures {
            let line = #"{"ok":false,"error":"\#(code)","message":"HTTP 500"}"#
            #expect(YtRustWire.reply(to: .library, line: Data(line.utf8)) == .failed(failure))
        }
    }

    @Test func aReplyThatDoesNotParseIsNeverASuccess() {
        for line in ["", "not json", #"{"ok":true}"#, #"{"ok":true,"song":{"title":"x"},"playlists":[]}"#] {
            guard case .failed(.other) = YtRustWire.reply(to: .library, line: Data(line.utf8)) else {
                Issue.record("\(line) parsed as a library")
                continue
            }
        }
    }
}

@Suite(.serialized) struct YtRustSocketClient {
    private func temporaryPath() -> String {
        "/tmp/notched-test-\(getpid())-\(UInt32.random(in: 0...UInt32.max)).sock"
    }

    @Test func sendsOneLineAndReadsOneLine() throws {
        let path = temporaryPath()
        let server = try FakeYtRust(path: path, reply: #"{"ok":true}"# + "\n")
        defer { server.stop() }
        let reply = try YtRustSocket.exchange(YtRustWire.requestLine(.library), path: path, timeout: .seconds(2))
        #expect(String(decoding: reply, as: UTF8.self) == #"{"ok":true}"#)
        #expect(server.received() == #"{"op":"library","v":1}"#)
    }

    @Test func nothingListeningIsUnreachable() {
        #expect(throws: YtRustSocket.Failure.unreachable) {
            try YtRustSocket.exchange(Data("x\n".utf8), path: temporaryPath(), timeout: .seconds(1))
        }
    }

    @Test func aServerThatHangsUpWithoutAReplyLineIsNoReply() throws {
        let path = temporaryPath()
        let server = try FakeYtRust(path: path, reply: #"{"ok":tr"#)
        defer { server.stop() }
        #expect(throws: YtRustSocket.Failure.noReply) {
            try YtRustSocket.exchange(Data("x\n".utf8), path: path, timeout: .seconds(2))
        }
    }
}

/// Accepts one connection on a Unix socket, reads one line, writes `reply`, and hangs up.
private final class FakeYtRust: @unchecked Sendable {
    private let path: String
    private let listener: Int32
    private let lock = NSLock()
    private var line: String?
    private let done = DispatchSemaphore(value: 0)

    struct SetupFailed: Error {}

    init(path: String, reply: String) throws {
        self.path = path
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            let bytes = Array(path.utf8)
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard listener >= 0, bound == 0, listen(listener, 1) == 0 else { throw SetupFailed() }
        let fd = listener
        Thread.detachNewThread { [self] in
            let client = accept(fd, nil, nil)
            var received = Data()
            var byte: UInt8 = 0
            while read(client, &byte, 1) == 1, byte != 0x0A { received.append(byte) }
            lock.withLock { line = String(decoding: received, as: UTF8.self) }
            _ = reply.utf8CString.withUnsafeBufferPointer { write(client, $0.baseAddress!, $0.count - 1) }
            close(client)
            done.signal()
        }
    }

    func received() -> String? {
        done.wait()
        return lock.withLock { line }
    }

    func stop() {
        close(listener)
        unlink(path)
    }
}
