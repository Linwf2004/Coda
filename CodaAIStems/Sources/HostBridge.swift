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

    /// Stable key for the stem cache. NowPlaying fields are unstable
    /// across plays (custom sources swap title/artist/album around,
    /// duration jitters by a second), so the key is built from the
    /// sorted set of normalized identity tokens across all three
    /// fields plus a coarse 3-second duration bucket. Fuzzy lookup by
    /// stored metadata (HostBridge.cachedStems) covers the rest.
    var trackKey: String {
        let tokens = HostBridge.identityTokens(title: title, artist: artist,
                                               album: album).sorted()
        let bucket = Int((duration / 3).rounded()) * 3
        let raw = tokens.joined(separator: "|") + "|\(bucket)"
        let hash = SHA256.hash(data: Data(raw.utf8))
        return "np2_" + String(hash.map { String(format: "%02x", $0) }.joined().prefix(24))
    }

    /// Pre-1.0.2 cache keys (exact title|artist|rounded duration), with
    /// ±1s duration variants, so old cache directories still hit.
    var legacyTrackKeys: [String] {
        [-1, 0, 1].map { delta in
            let raw = "\(title)|\(artist)|\(Int(duration.rounded()) + delta)"
            let hash = SHA256.hash(data: Data(raw.utf8))
            return "np_" + String(hash.map { String(format: "%02x", $0) }.joined().prefix(24))
        }
    }
}


/// One complete local audio file that could be the current song, found by
/// scanning the host sandbox (stream cache / offline store / downloads).
struct LocalAudioCandidate: Identifiable, Equatable {
    let url: URL
    let duration: TimeInterval
    let byteCount: Int64
    let cachedAt: Date?
    let sourceLabel: String
    let tagTitle: String?
    let tagArtist: String?
    let tagAlbum: String?

    var id: String { url.path }
    var formatLabel: String {
        let ext = url.pathExtension
        return ext.isEmpty ? "未知格式" : ext.uppercased()
    }
}

/// Scan counts shown on the dual-track page when matching fails, so a
/// screenshot tells us exactly what the sandbox actually contains.
struct LocalMatchDiagnostics: Equatable {
    var streamCacheCount = 0
    var offlineCount = 0
    var downloadCount = 0
    var nearCount = 0
    var encryptedCount = 0
    var indexMatched = false

    var summaryLines: [String] {
        [
            "流缓存完整文件：\(streamCacheCount) 个",
            "离线目录完整文件：\(offlineCount) 个",
            "下载目录音频：\(downloadCount) 个",
            "时长接近（±1.5 秒）候选：\(nearCount) 个",
            "加密格式文件（无法分轨）：\(encryptedCount) 个",
            "离线索引命中：\(indexMatched ? "是" : "否")",
        ]
    }
}

struct LocalMatchResult: Equatable {
    var resolvedURL: URL?
    /// Duration-close candidates the user must pick from (never guessed).
    var candidates: [LocalAudioCandidate] = []
    var diagnostics = LocalMatchDiagnostics()
    /// Set when the only plausible local copy is an encrypted format
    /// (mflac/qmc/…) that AVAudioFile cannot open.
    var encryptedHint: String?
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

    /// Host storage namespaces (bundle-id scoped folder names). The host
    /// uses wow.caicai.coda.dev only for the dev bundle id, but scanning
    /// both is harmless and covers re-signed / renamed builds.
    private static var namespaces: [String] {
        Bundle.main.bundleIdentifier == "wow.caicai.coda.dev"
            ? ["wow.caicai.coda.dev", "wow.caicai.coda"]
            : ["wow.caicai.coda", "wow.caicai.coda.dev"]
    }

    private static func libraryURL(_ directory: FileManager.SearchPathDirectory) -> URL {
        FileManager.default.urls(for: directory, in: .userDomainMask)[0]
    }

    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "flac", "wav", "aac", "ogg", "caf", "opus", "aiff", "aif", "mp4",
    ]

    /// Encrypted platform formats AVAudioFile cannot open; a cache in one
    /// of these can never be separated directly.
    static let encryptedExtensions: Set<String> = [
        "mflac", "mflac0", "mgg", "mgg1", "mggl", "qmc", "qmc0", "qmc2", "qmc3",
        "qmcflac", "qmcogg", "qmcmp3", "ncm", "kgm", "kgma", "vpr", "kwm", "tkm",
    ]

    /// Finds a complete local audio file for the current song inside the
    /// host sandbox. Pure injection has no track id, and the host only
    /// writes its Offline/metadata index on download — a song that merely
    /// streamed to a complete cache has no index entry, which is why
    /// 1.0.1 reported cached songs as missing. Strategies, in order:
    /// 0. A file the user previously picked for this exact song.
    /// 1. Offline metadata index (relaxed title/artist/duration) →
    ///    stream-cache file or readable download.
    /// 2. Readable download file name `歌手 - 歌名.<ext>`.
    /// 3. Scan the stream cache + offline store + downloads for complete
    ///    files whose duration is within ±1.5s; a unique candidate, or one
    ///    singled out by embedded tags, resolves automatically, otherwise
    ///    the candidates are returned for the user to pick — never guessed.
    static func matchLocalAudio(for track: NowPlayingTrack) -> LocalMatchResult {
        var result = LocalMatchResult()

        if let remembered = rememberedURL(for: track) {
            result.resolvedURL = remembered
            return result
        }

        // Strong matches: index + readable download names.
        var strong: [(url: URL, source: String)] = []
        var strongEncrypted: URL?
        let trackIDs = trackIDsFromMetadataIndex(for: track)
        result.diagnostics.indexMatched = !trackIDs.isEmpty
        for trackID in trackIDs {
            if let url = streamCacheURL(trackID: trackID) {
                if isReadableAudioFile(url) {
                    strong.append((url, "流缓存"))
                } else if encryptedExtensions.contains(url.pathExtension.lowercased()) {
                    strongEncrypted = url
                }
            }
        }
        for url in readableDownloadURLs(for: track) where isReadableAudioFile(url) {
            strong.append((url, "下载目录"))
        }
        var seenPaths = Set<String>()
        strong = strong.filter { seenPaths.insert($0.url.standardizedFileURL.path).inserted }

        // Scan the whole pool anyway: diagnostics must reflect the sandbox
        // even when a strong match resolves, and ambiguous strong matches
        // merge with duration candidates instead of being dropped.
        let pool = scanCandidatePool(for: track)
        result.diagnostics.streamCacheCount = pool.streamCacheCount
        result.diagnostics.offlineCount = pool.offlineCount
        result.diagnostics.downloadCount = pool.downloadCount
        result.diagnostics.encryptedCount = pool.encryptedCount
        result.diagnostics.nearCount = pool.near.count

        if strong.count == 1 {
            result.resolvedURL = strong[0].url
            return result
        }

        var candidates = pool.near
        if strong.count > 1 {
            let strongCandidates = strong.compactMap {
                makeCandidate(url: $0.url, sourceLabel: $0.source, cachedAt: nil, withTags: true)
            }
            let known = Set(candidates.map(\.id))
            candidates = strongCandidates + candidates.filter { !known.contains($0.id) }
            result.diagnostics.nearCount = candidates.count
        }

        if candidates.count == 1 {
            result.resolvedURL = candidates[0].url
            return result
        }
        if candidates.count > 1 {
            // Embedded-tag disambiguation: only auto-pick when one file's
            // tags clearly name this song and no other candidate ties.
            let scored = candidates
                .map { (candidate: $0, score: tagScore($0, for: track)) }
                .sorted { $0.score > $1.score }
            if let top = scored.first, top.score >= 3,
               scored.count == 1 || scored[1].score < top.score {
                result.resolvedURL = top.candidate.url
                return result
            }
            // Exact-duration standout: one candidate within 0.5s and
            // every other at least 1s off resolves without a pick, as
            // does a tag-supported (artist/album) top candidate whose
            // duration is essentially exact. Anything closer is listed.
            let byDiff = candidates.sorted {
                abs($0.duration - track.duration) < abs($1.duration - track.duration)
            }
            if let closest = byDiff.first,
               abs(closest.duration - track.duration) <= 0.5,
               byDiff.dropFirst().allSatisfy({ abs($0.duration - track.duration) > 1.0 }) {
                result.resolvedURL = closest.url
                return result
            }
            if let top = scored.first, top.score >= 2,
               abs(top.candidate.duration - track.duration) <= 0.5,
               scored.count == 1 || scored[1].score < top.score {
                result.resolvedURL = top.candidate.url
                return result
            }
            result.candidates = Array(candidates.prefix(20))
            return result
        }

        if let encrypted = strongEncrypted {
            result.encryptedHint = "这首歌的本地缓存是加密格式（.\(encrypted.pathExtension.lowercased())），无法直接分轨。建议在 Coda 里下载无损/普通格式（如 FLAC/MP3/M4A）后再试，或手动选择一个普通音频文件。"
        } else if pool.encryptedCount > 0 {
            result.encryptedHint = "本地缓存里有 \(pool.encryptedCount) 个加密格式文件（mflac/qmc 等），这类文件无法直接分轨；如果当前歌曲缓存的是加密格式，建议下载无损/普通格式，或手动选择音频文件。"
        }
        return result
    }

    static func localAudioURL(for track: NowPlayingTrack) -> URL? {
        matchLocalAudio(for: track).resolvedURL
    }

    static func isReadableAudioFile(_ url: URL) -> Bool {
        audioDuration(of: url) != nil
    }

    /// Duration via AVAudioFile — the same reader the separation engine
    /// uses, so "readable here" means "separable". nil for encrypted or
    /// corrupt files.
    static func audioDuration(of url: URL) -> TimeInterval? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64, size > 4096,
              let file = try? AVAudioFile(forReading: url),
              file.length > 0, file.processingFormat.sampleRate > 0 else {
            return nil
        }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    // MARK: Remembered user picks

    private static var manualMatchesURL: URL {
        PluginDirs.root.appendingPathComponent("manual-matches.json")
    }

    private static func matchKey(for track: NowPlayingTrack) -> String {
        track.trackKey
    }

    private static func rememberedURL(for track: NowPlayingTrack) -> URL? {
        guard let data = try? Data(contentsOf: manualMatchesURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data),
              let path = dict[matchKey(for: track)] else { return nil }
        let url = URL(fileURLWithPath: path)
        guard isReadableAudioFile(url) else {
            // Stale pick (cache cleared / file moved): forget and re-match.
            var updated = dict
            updated.removeValue(forKey: matchKey(for: track))
            saveManualMatches(updated)
            return nil
        }
        return url
    }

    /// Remembers a candidate/manual file for this song so the next visit
    /// resolves automatically.
    static func rememberChoice(_ url: URL, for track: NowPlayingTrack) {
        var dict: [String: String] = [:]
        if let data = try? Data(contentsOf: manualMatchesURL),
           let existing = try? JSONDecoder().decode([String: String].self, from: data) {
            dict = existing
        }
        dict[matchKey(for: track)] = url.path
        saveManualMatches(dict)
    }

    private static func saveManualMatches(_ dict: [String: String]) {
        try? FileManager.default.createDirectory(
            at: PluginDirs.root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(dict) {
            try? data.write(to: manualMatchesURL, options: .atomic)
        }
    }

    // MARK: Strategy 1: Offline/metadata index (downloads only)

    private static func trackIDsFromMetadataIndex(for track: NowPlayingTrack) -> [Int] {
        var matches: [Int] = []
        for namespace in namespaces {
            let metadataRoot = libraryURL(.applicationSupportDirectory)
                .appendingPathComponent("\(namespace)/Offline/metadata", isDirectory: true)
            guard let scopes = try? FileManager.default.contentsOfDirectory(
                at: metadataRoot, includingPropertiesForKeys: [.isDirectoryKey]
            ) else { continue }
            for scope in scopes {
                guard let files = try? FileManager.default.contentsOfDirectory(
                    at: scope, includingPropertiesForKeys: nil
                ) else { continue }
                for file in files where file.lastPathComponent.hasPrefix("track-")
                    && file.pathExtension == "json" {
                    guard let data = try? Data(contentsOf: file),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let id = (json["id"] as? NSNumber)?.intValue else { continue }
                    // Title: name, plus alias/alia/transNames/tns spellings.
                    var names: [String] = []
                    if let name = json["name"] as? String { names.append(name) }
                    for key in ["alias", "alia", "transNames", "tns"] {
                        if let list = json[key] as? [String] { names += list }
                    }
                    guard names.contains(where: { titleCandidates(for: track).contains(normalize($0)) })
                    else { continue }
                    // Artists: tolerate first-artist-only / reordered credits.
                    let artists = (json["ar"] as? [[String: Any]]
                        ?? json["artists"] as? [[String: Any]] ?? [])
                        .compactMap { $0["name"] as? String }
                    guard artists.isEmpty || track.artist.isEmpty
                        || artistsOverlap(artists, splitArtists(track.artist))
                    else { continue }
                    if let dt = (json["dt"] as? NSNumber)?.doubleValue
                        ?? (json["duration"] as? NSNumber)?.doubleValue,
                       track.duration > 0 {
                        // dt is milliseconds in the v3 shape; a small value
                        // is already seconds in the legacy shape.
                        let seconds = dt > 10000 ? dt / 1000 : dt
                        guard abs(seconds - track.duration) <= 3.0 else { continue }
                    }
                    if !matches.contains(id) { matches.append(id) }
                }
            }
        }
        return matches
    }

    // Library/Caches/<ns>/audio/<trackID>.json → fileName. Formal cache
    // files are always complete (partial writes stay in audio/partial/).
    private static func streamCacheURL(trackID: Int) -> URL? {
        for namespace in namespaces {
            let audioDir = libraryURL(.cachesDirectory)
                .appendingPathComponent("\(namespace)/audio", isDirectory: true)
            let metadataURL = audioDir.appendingPathComponent("\(trackID).json")
            guard let data = try? Data(contentsOf: metadataURL),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let fileName = json["fileName"] as? String,
                  fileName == URL(fileURLWithPath: fileName).lastPathComponent,
                  !fileName.isEmpty else { continue }
            let fileURL = audioDir.appendingPathComponent(fileName)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            if let byteCount = (json["byteCount"] as? NSNumber)?.int64Value,
               let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? Int64, size != byteCount {
                continue
            }
            return fileURL
        }
        return nil
    }

    // MARK: Strategy 2: readable download names

    private static func downloadsDirectories() -> [URL] {
        ["下载", "Downloads"].compactMap { name in
            let url = PluginDirs.documents.appendingPathComponent(name, isDirectory: true)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    private static func readableDownloadURLs(for track: NowPlayingTrack) -> [URL] {
        var matches: [URL] = []
        let wantedTitles = titleCandidates(for: track)
        for dir in downloadsDirectories() {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil
            ) else { continue }
            for file in files where audioExtensions.contains(file.pathExtension.lowercased()) {
                var base = file.deletingPathExtension().lastPathComponent
                if let range = base.range(of: #" \(\d+\)$"#, options: .regularExpression) {
                    base.removeSubrange(range)
                }
                // Host format: `歌手 - 歌名` (artists joined with ", ").
                let parts = base.components(separatedBy: " - ")
                guard parts.count >= 2 else { continue }
                let fileTitle = normalize(parts.dropFirst().joined(separator: " - "))
                guard wantedTitles.contains(fileTitle) else { continue }
                guard track.artist.isEmpty
                    || artistsOverlap(splitArtists(parts[0]), splitArtists(track.artist))
                else { continue }
                matches.append(file)
            }
        }
        return matches
    }

    // MARK: Strategy 3: scan stream cache + offline + downloads by duration

    private struct CandidatePool {
        var near: [LocalAudioCandidate] = []
        var streamCacheCount = 0
        var offlineCount = 0
        var downloadCount = 0
        var encryptedCount = 0
    }

    private static func scanCandidatePool(for track: NowPlayingTrack) -> CandidatePool {
        var pool = CandidatePool()
        var seen = Set<String>()

        enum PoolKind { case streamCache, offline, download }
        func bump(_ kind: PoolKind) {
            switch kind {
            case .streamCache: pool.streamCacheCount += 1
            case .offline: pool.offlineCount += 1
            case .download: pool.downloadCount += 1
            }
        }
        func consider(_ url: URL, source: String, cachedAt: Date?,
                      kind: PoolKind) {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { return }
            let ext = url.pathExtension.lowercased()
            guard ext != "json", ext != "part" else { return }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? Int64, size > 4096 else { return }
            if encryptedExtensions.contains(ext) {
                bump(kind)
                pool.encryptedCount += 1
                return
            }
            guard audioExtensions.contains(ext) || ext.isEmpty else { return }
            guard let duration = audioDuration(of: url) else {
                // Normal-looking extension AVAudioFile cannot open:
                // encrypted payload or corrupt — count it, never offer it.
                bump(kind)
                pool.encryptedCount += 1
                return
            }
            bump(kind)
            guard track.duration > 0, abs(duration - track.duration) <= 1.5 else { return }
            let modified = attrs[.modificationDate] as? Date
            if let candidate = makeCandidate(
                url: url, sourceLabel: source,
                cachedAt: cachedAt ?? modified, duration: duration, withTags: true
            ) {
                pool.near.append(candidate)
            }
        }

        // Stream cache: Library/Caches/<ns>/audio/* (partial/ excluded by
        // only listing the top level). <trackID>.json sidecars carry
        // completedAt/byteCount for ordering and completeness checks.
        for namespace in namespaces {
            let audioDir = libraryURL(.cachesDirectory)
                .appendingPathComponent("\(namespace)/audio", isDirectory: true)
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: audioDir, includingPropertiesForKeys: [.isRegularFileKey]
            ) else { continue }
            var sidecars: [String: (completedAt: Date?, byteCount: Int64?)] = [:]
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let fileName = json["fileName"] as? String else { continue }
                var completedAt: Date?
                if let raw = (json["completedAt"] as? NSNumber)?.doubleValue {
                    // JSONEncoder's default Date encoding: seconds since
                    // the 2001 reference date.
                    completedAt = Date(timeIntervalSinceReferenceDate: raw)
                } else if let raw = json["completedAt"] as? String {
                    completedAt = ISO8601DateFormatter().date(from: raw)
                }
                sidecars[fileName] = (completedAt, (json["byteCount"] as? NSNumber)?.int64Value)
            }
            for file in files where file.pathExtension != "json" {
                if let sidecar = sidecars[file.lastPathComponent],
                   let byteCount = sidecar.byteCount,
                   let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                   let size = attrs[.size] as? Int64, size != byteCount {
                    continue // incomplete/corrupt formal file
                }
                consider(file, source: "流缓存",
                         cachedAt: sidecars[file.lastPathComponent]?.completedAt,
                         kind: .streamCache)
            }
        }

        // Private offline store (recursive, audio subdirectories only).
        for namespace in namespaces {
            let offlineRoot = libraryURL(.applicationSupportDirectory)
                .appendingPathComponent("\(namespace)/Offline", isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(
                at: offlineRoot, includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let file as URL in enumerator {
                guard file.pathComponents.contains("audio"),
                      !file.pathComponents.contains("partial") else { continue }
                consider(file, source: "离线目录", cachedAt: nil,
                         kind: .offline)
            }
        }

        // Downloads (readable names already tried; duration pool as well).
        for dir in downloadsDirectories() {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isRegularFileKey]
            ) else { continue }
            for file in files {
                consider(file, source: "下载目录", cachedAt: nil,
                         kind: .download)
            }
        }

        // Most plausible first: tag score, then closest duration, then
        // most recently cached (the current song was likely just cached).
        pool.near.sort { a, b in
            let scoreA = tagScore(a, for: track)
            let scoreB = tagScore(b, for: track)
            if scoreA != scoreB { return scoreA > scoreB }
            let diffA = abs(a.duration - track.duration)
            let diffB = abs(b.duration - track.duration)
            if abs(diffA - diffB) > 0.05 { return diffA < diffB }
            return (a.cachedAt ?? .distantPast) > (b.cachedAt ?? .distantPast)
        }
        return pool
    }

    private static func makeCandidate(url: URL, sourceLabel: String,
                                      cachedAt: Date?,
                                      duration: TimeInterval? = nil,
                                      withTags: Bool) -> LocalAudioCandidate? {
        guard let resolvedDuration = duration ?? audioDuration(of: url) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        var tagTitle: String?
        var tagArtist: String?
        var tagAlbum: String?
        if withTags {
            let asset = AVURLAsset(url: url)
            for item in asset.commonMetadata {
                guard let value = item.stringValue, !value.isEmpty else { continue }
                switch item.commonKey {
                case .commonKeyTitle: tagTitle = value
                case .commonKeyArtist: tagArtist = value
                case .commonKeyAlbumName: tagAlbum = value
                default: break
                }
            }
        }
        return LocalAudioCandidate(
            url: url,
            duration: resolvedDuration,
            byteCount: (attrs?[.size] as? Int64) ?? 0,
            cachedAt: cachedAt ?? (attrs?[.modificationDate] as? Date),
            sourceLabel: sourceLabel,
            tagTitle: tagTitle,
            tagArtist: tagArtist,
            tagAlbum: tagAlbum
        )
    }

    /// Embedded-tag agreement with the current song: title 3, artist 2,
    /// album 1. Files without tags score 0 and are never auto-picked
    /// over another candidate on tags alone.
    private static func tagScore(_ candidate: LocalAudioCandidate,
                                 for track: NowPlayingTrack) -> Int {
        var score = 0
        if let tagTitle = candidate.tagTitle,
           titleCandidates(for: track).contains(normalize(tagTitle)) {
            score += 3
        }
        if let tagArtist = candidate.tagArtist, !track.artist.isEmpty,
           artistsOverlap(splitArtists(tagArtist), splitArtists(track.artist)) {
            score += 2
        }
        if let tagAlbum = candidate.tagAlbum, !track.album.isEmpty,
           normalize(tagAlbum) == normalize(track.album) {
            score += 1
        }
        return score
    }


    /// Possible song titles for matching. NowPlaying titles are not
    /// reliable with custom sources (the title can be a lyric line while
    /// the artist field carries "歌名 — 歌手"), so title equality is only
    /// ever a disambiguation hint, never a precondition: the duration +
    /// cache-time scan is the primary path.
    private static func titleCandidates(for track: NowPlayingTrack) -> [String] {
        var titles = [normalize(track.title)]
        for part in splitArtists(track.artist) where !titles.contains(part) {
            titles.append(part)
        }
        return titles.filter { !$0.isEmpty }
    }

    // MARK: - Stem cache identity & lookup

    /// Normalized identity tokens from title/artist/album, split on
    /// the separators custom sources use ("歌名 — 歌手", "A / B", …).
    /// Field order and assignment do not matter, only the token set.
    static func identityTokens(title: String, artist: String,
                               album: String) -> Set<String> {
        var tokens = Set<String>()
        for field in [title, artist, album] {
            var unified = field
            for separator in [" — ", " – ", " - ", " / ", "/", "、", "&",
                              " feat. ", " feat ", " ft. ", "×", "|", ","] {
                unified = unified.replacingOccurrences(of: separator, with: "\n")
            }
            for part in unified.split(separator: "\n") {
                let token = normalize(String(part))
                if !token.isEmpty { tokens.insert(token) }
            }
        }
        return tokens
    }

    struct StemCacheMeta: Codable {
        let title: String
        let artist: String
        let album: String
        let duration: TimeInterval
        let trackKey: String
    }

    /// Records song identity next to a separation result so later
    /// plays can fuzzy-match it even if NowPlaying fields shuffle.
    static func writeStemCacheMeta(track: NowPlayingTrack, directory: URL) {
        let meta = StemCacheMeta(title: track.title, artist: track.artist,
                                 album: track.album, duration: track.duration,
                                 trackKey: track.trackKey)
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: directory.appendingPathComponent("meta.json"),
                            options: .atomic)
        }
    }

    /// Finds a previous separation for this song: exact canonical key,
    /// legacy keys, then fuzzy metadata scan (duration ±1.5s and
    /// identity-token overlap). Hit = no download, no re-separation,
    /// for both local and online results (same cache).
    static func cachedStems(for track: NowPlayingTrack, cacheRoot: URL)
        -> (result: SeparatedStemsResult, directory: URL)? {
        func load(_ directory: URL) -> (SeparatedStemsResult, URL)? {
            let manifest = directory.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifest),
                  let result = try? JSONDecoder().decode(
                      SeparatedStemsResult.self, from: data),
                  FileManager.default.fileExists(
                      atPath: directory.appendingPathComponent(
                          result.vocalsFileName).path),
                  FileManager.default.fileExists(
                      atPath: directory.appendingPathComponent(
                          result.accompanimentFileName).path)
            else { return nil }
            return (result, directory)
        }
        for key in [track.trackKey] + track.legacyTrackKeys {
            if let hit = load(cacheRoot.appendingPathComponent(key, isDirectory: true)) {
                return hit
            }
        }
        guard track.duration > 0,
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: cacheRoot, includingPropertiesForKeys: [.isDirectoryKey])
        else { return nil }
        let wanted = identityTokens(title: track.title, artist: track.artist,
                                    album: track.album)
        var best: (score: Double, diff: Double, hit: (SeparatedStemsResult, URL))?
        for entry in entries {
            guard let data = try? Data(
                      contentsOf: entry.appendingPathComponent("meta.json")),
                  let meta = try? JSONDecoder().decode(StemCacheMeta.self, from: data),
                  abs(meta.duration - track.duration) <= 1.5 else { continue }
            let stored = identityTokens(title: meta.title, artist: meta.artist,
                                        album: meta.album)
            let intersection = wanted.intersection(stored).count
            guard intersection > 0 else { continue }
            let union = wanted.union(stored).count
            let score = Double(intersection) / Double(max(union, 1))
            let subset = wanted.isSubset(of: stored) || stored.isSubset(of: wanted)
            guard score >= 0.5 || subset else { continue }
            guard let hit = load(entry) else { continue }
            let diff = abs(meta.duration - track.duration)
            if best == nil || score > best!.score
                || (score == best!.score && diff < best!.diff) {
                best = (score, diff, hit)
            }
        }
        return best?.hit
    }

    // MARK: - Normalization

    private static func normalize(_ string: String) -> String {
        let stripped = string.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar) ? " " : Character(scalar)
        }
        return String(stripped)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Splits a credit string ("A / B", "A, B", "A、B", "A & B") into
    /// normalized individual artist names.
    private static func splitArtists(_ string: String) -> [String] {
        var unified = string
        for separator in [" / ", "/", "、", "&", " feat. ", " feat ", " ft. ", "×", " x ", " — ", " – ", " - "] {
            unified = unified.replacingOccurrences(of: separator, with: ",")
        }
        return unified.split(separator: ",")
            .map { normalize(String($0)) }
            .filter { !$0.isEmpty }
    }

    /// True when two credit lists share at least one artist — tolerates
    /// first-artist-only credits and ordering differences.
    private static func artistsOverlap(_ lhs: [String], _ rhs: [String]) -> Bool {
        let left = Set(lhs.map(normalize))
        let right = Set(rhs.map(normalize))
        if !left.isDisjoint(with: right) { return true }
        // Combined-name credits ("A B" vs "A"): containment either way.
        return left.contains { a in right.contains { b in a.contains(b) || b.contains(a) } }
    }
}
