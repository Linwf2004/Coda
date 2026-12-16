import AVFoundation
import CryptoKit
import Foundation
import MediaPlayer

/// What the plugin knows about the host's current song. Pure injection:
/// no host source patches, so this comes from the in-process
/// MPNowPlayingInfoCenter singleton the host itself writes (title /
/// artist / album / duration / elapsed / rate — no track id, no
/// platform). Elapsed is extrapolated from the last observed value
/// because the host only refreshes it on playback events.
struct NowPlayingTrack: Equatable {
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    let elapsed: TimeInterval
    let isPlaying: Bool

    var identity: String { "\(title)|\(artist)" }

    /// Stable key for the stem cache, derived from the only identity a
    /// pure-injection plugin has: title + artist + rounded duration.
    var trackKey: String {
        let raw = "\(title)|\(artist)|\(Int(duration.rounded()))"
        let hash = SHA256.hash(data: Data(raw.utf8))
        return "np_" + String(hash.map { String(format: "%02x", $0) }.joined().prefix(24))
    }
}

enum HostBridge {
    // MARK: - Now playing (read)

    private static var lastObservedElapsed: (value: TimeInterval, at: Date, identity: String)?

    static func nowPlaying() -> NowPlayingTrack? {
        guard let info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
              let title = info[MPMediaItemPropertyTitle] as? String, !title.isEmpty else {
            return nil
        }
        let artist = info[MPMediaItemPropertyArtist] as? String ?? ""
        let album = info[MPMediaItemPropertyAlbumTitle] as? String ?? ""
        let duration = (info[MPMediaItemPropertyPlaybackDuration] as? NSNumber)?.doubleValue ?? 0
        let rawElapsed = (info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? NSNumber)?.doubleValue ?? 0
        let rate = (info[MPNowPlayingInfoPropertyPlaybackRate] as? NSNumber)?.doubleValue ?? 0
        let identity = "\(title)|\(artist)"

        var elapsed = rawElapsed
        if let last = lastObservedElapsed, last.identity == identity, last.value == rawElapsed, rate > 0.01 {
            elapsed = rawElapsed + Date().timeIntervalSince(last.at) * rate
        } else {
            lastObservedElapsed = (rawElapsed, Date(), identity)
        }
        if duration > 0 { elapsed = min(elapsed, duration) }

        return NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            elapsed: max(0, elapsed),
            isPlaying: rate > 0.01
        )
    }

    // MARK: - Playback control (MediaRemote private framework, dlopen)

    private typealias SendCommandFn = @convention(c) (Int32, CFDictionary?) -> UInt8
    private typealias SetCanBeNowPlayingFn = @convention(c) (UInt8) -> Void

    private static let mediaRemoteHandle: UnsafeMutableRawPointer? = {
        for path in [
            "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
            "/usr/lib/libMediaRemote.dylib",
        ] {
            if let handle = dlopen(path, RTLD_NOW) { return handle }
        }
        return nil
    }()

    private static let sendCommand: SendCommandFn? = {
        guard let handle = mediaRemoteHandle,
              let sym = dlsym(handle, "MRMediaRemoteSendCommand") else { return nil }
        return unsafeBitCast(sym, to: SendCommandFn.self)
    }()

    private static let setCanBeNowPlaying: SetCanBeNowPlayingFn? = {
        guard let handle = mediaRemoteHandle,
              let sym = dlsym(handle, "MRMediaRemoteSetCanBeNowPlayingApplication") else { return nil }
        return unsafeBitCast(sym, to: SetCanBeNowPlayingFn.self)
    }()

    private static func send(_ command: Int32, options: CFDictionary? = nil) {
        // Keep Coda as the now-playing app so commands reach it instead of
        // another player (same as the lanrenwanji plugins).
        setCanBeNowPlaying?(1)
        _ = sendCommand?(command, options)
    }

    /// Command numbers follow the lanrenwanji plugins' usage:
    /// 0 = play, 1 = pause, 2 = toggle, 4 = next, 5 = previous.
    static func playHost() { send(0) }
    static func pauseHost() { send(1) }

    /// Best-effort seek. The host registers changePlaybackPositionCommand,
    /// but there is no precedent in the lanrenwanji collection for sending
    /// a position through MediaRemote; command 13 with a playback-position
    /// option is the documented-by-reversing shape. If the host ignores
    /// it, playback simply resumes from where it paused — the dual-track
    /// page says so instead of pretending the seek landed.
    static func seekHost(to seconds: TimeInterval) {
        let options: [String: Any] = ["kMRMediaRemoteOptionPlaybackPosition": seconds]
        send(13, options: options as CFDictionary)
    }

    // MARK: - Local audio file matching

    /// Host storage namespace (bundle-id scoped folder name).
    private static var namespace: String {
        Bundle.main.bundleIdentifier == "wow.caicai.coda.dev"
            ? "wow.caicai.coda.dev" : "wow.caicai.coda"
    }

    private static func libraryURL(_ directory: FileManager.SearchPathDirectory) -> URL {
        FileManager.default.urls(for: directory, in: .userDomainMask)[0]
    }

    /// Finds a complete local audio file for the current song inside the
    /// host sandbox. Strategies, in order (see README for limits):
    /// 1. Offline metadata index (track-<id>.json has name/artist/duration)
    ///    → trackID → stream-cache file or download record file name.
    /// 2. Readable download file name `歌手 - 歌名.<ext>` in Documents/下载.
    /// 3. Unique duration match among private offline audio files.
    /// Returns nil when nothing matches — the caller must prompt the user
    /// to download the song or play it through once so it caches whole.
    /// A partially streamed song has no complete file yet; that is the
    /// common case on first play and is reported, not papered over.
    static func localAudioURL(for track: NowPlayingTrack) -> URL? {
        if let trackID = trackIDFromMetadataIndex(for: track) {
            if let url = streamCacheURL(trackID: trackID), isReadableAudioFile(url) {
                return url
            }
            if let url = downloadURL(trackID: trackID, track: track), isReadableAudioFile(url) {
                return url
            }
        }
        if let url = readableDownloadURL(for: track), isReadableAudioFile(url) {
            return url
        }
        if let url = uniqueDurationMatch(for: track), isReadableAudioFile(url) {
            return url
        }
        return nil
    }

    static func isReadableAudioFile(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64, size > 4096,
              let file = try? AVAudioFile(forReading: url),
              file.length > 0, file.processingFormat.sampleRate > 0 else {
            return false
        }
        return true
    }

    // Strategy 1a: Offline/metadata/<sha256(scope)>/track-<id>.json
    private static func trackIDFromMetadataIndex(for track: NowPlayingTrack) -> Int? {
        let metadataRoot = libraryURL(.applicationSupportDirectory)
            .appendingPathComponent("\(namespace)/Offline/metadata", isDirectory: true)
        guard let scopes = try? FileManager.default.contentsOfDirectory(
            at: metadataRoot, includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return nil }

        var matches: [Int] = []
        for scope in scopes {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: scope, includingPropertiesForKeys: nil
            ) else { continue }
            for file in files where file.lastPathComponent.hasPrefix("track-")
                && file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let id = (json["id"] as? NSNumber)?.intValue,
                      let name = json["name"] as? String,
                      normalize(name) == normalize(track.title) else { continue }
                let artists = (json["ar"] as? [[String: Any]] ?? [])
                    .compactMap { $0["name"] as? String }
                    .joined(separator: " / ")
                guard artists.isEmpty || normalizeArtists(artists) == normalizeArtists(track.artist)
                else { continue }
                if let dt = (json["dt"] as? NSNumber)?.doubleValue, track.duration > 0 {
                    guard abs(dt / 1000 - track.duration) <= 2.0 else { continue }
                }
                matches.append(id)
            }
        }
        // Ambiguous (same title/artist, different versions): do not guess.
        return matches.count == 1 ? matches[0] : nil
    }

    // Strategy 1b: Library/Caches/<ns>/audio/<trackID>.json → fileName.
    // Formal cache files are always complete (partial writes stay in
    // audio/partial/*.part and are never matched here).
    private static func streamCacheURL(trackID: Int) -> URL? {
        let audioDir = libraryURL(.cachesDirectory)
            .appendingPathComponent("\(namespace)/audio", isDirectory: true)
        let metadataURL = audioDir.appendingPathComponent("\(trackID).json")
        guard let data = try? Data(contentsOf: metadataURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fileName = json["fileName"] as? String,
              fileName == URL(fileURLWithPath: fileName).lastPathComponent,
              !fileName.isEmpty else { return nil }
        let fileURL = audioDir.appendingPathComponent(fileName)
        if let byteCount = (json["byteCount"] as? NSNumber)?.int64Value,
           let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? Int64, size != byteCount {
            return nil
        }
        return fileURL
    }

    // Strategy 1c/2: Documents/下载 (or Downloads) readable names.
    private static func downloadsDirectory() -> URL? {
        let documents = PluginDirs.documents
        for name in ["下载", "Downloads"] {
            let url = documents.appendingPathComponent(name, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    private static func downloadURL(trackID: Int, track: NowPlayingTrack) -> URL? {
        // The SQLite index maps trackID → fileName, but reading the host's
        // live database from an injected dylib risks locking contention;
        // the readable-name match below covers the same files safely.
        _ = trackID
        return readableDownloadURL(for: track)
    }

    private static func readableDownloadURL(for track: NowPlayingTrack) -> URL? {
        guard let dir = downloadsDirectory(),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: dir, includingPropertiesForKeys: nil
              ) else { return nil }
        let audioExtensions: Set<String> = ["mp3", "m4a", "flac", "wav", "aac", "ogg", "caf", "opus"]
        let wantedTitle = normalize(track.title)
        let wantedArtist = normalizeArtists(track.artist)
        var matches: [URL] = []
        for file in files where audioExtensions.contains(file.pathExtension.lowercased()) {
            var base = file.deletingPathExtension().lastPathComponent
            // Strip the host's duplicate suffix " (2)" … " (999)".
            if let range = base.range(of: #" \(\d+\)$"#, options: .regularExpression) {
                base.removeSubrange(range)
            }
            // Host format: `歌手 - 歌名` (artists joined with ", ").
            let parts = base.components(separatedBy: " - ")
            guard parts.count >= 2 else { continue }
            let fileTitle = normalize(parts.dropFirst().joined(separator: " - "))
            let fileArtist = normalizeArtists(parts[0])
            if fileTitle == wantedTitle, wantedArtist.isEmpty || fileArtist == wantedArtist {
                matches.append(file)
            }
        }
        return matches.count == 1 ? matches[0] : nil
    }

    // Strategy 3: private offline store, unique duration match only.
    private static func uniqueDurationMatch(for track: NowPlayingTrack) -> URL? {
        guard track.duration > 0 else { return nil }
        let offlineRoot = libraryURL(.applicationSupportDirectory)
            .appendingPathComponent("\(namespace)/Offline", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: offlineRoot, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        let audioExtensions: Set<String> = ["mp3", "m4a", "flac", "wav", "aac", "ogg", "caf", "opus"]
        var candidates: [URL] = []
        for case let file as URL in enumerator {
            guard file.pathComponents.contains("audio"),
                  audioExtensions.contains(file.pathExtension.lowercased()),
                  let audioFile = try? AVAudioFile(forReading: file),
                  audioFile.processingFormat.sampleRate > 0 else { continue }
            let fileDuration = Double(audioFile.length) / audioFile.processingFormat.sampleRate
            if abs(fileDuration - track.duration) <= 1.0 {
                candidates.append(file)
                if candidates.count > 1 { return nil }
            }
        }
        return candidates.first
    }

    // MARK: - Normalization

    private static func normalize(_ string: String) -> String {
        string.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// NowPlaying joins artists with " / ", download file names with ", ".
    private static func normalizeArtists(_ string: String) -> String {
        let unified = string
            .replacingOccurrences(of: " / ", with: ",")
            .replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "&", with: ",")
        return unified.split(separator: ",")
            .map { normalize(String($0)) }
            .filter { !$0.isEmpty }
            .sorted()
            .joined(separator: ",")
    }
}
