import AVFoundation
import Combine
import Foundation
import os

/// Coordinates local AI stem separation for the host's current song in
/// the injected CodaAIStems plugin. Ported from 91vrvd/Coda (via the
/// feature-plugins batch), with host coupling replaced by HostBridge:
/// current song from MPNowPlayingInfoCenter, local file by sandbox
/// matching, host pause/resume/seek via MediaRemote. Online accompaniment
/// and the K歌 studio are not part of this plugin.
///
/// While the plugin is off nothing here runs: no model is downloaded or
/// loaded and no separation starts.
@MainActor
final class AccompanimentCoordinator: ObservableObject {
    static let shared = AccompanimentCoordinator()

    enum SeparationPhase: Equatable {
        case idle
        case running(progress: Double, status: String)
        case ready(SeparatedStemsResult, URL)
        case failed(String)
    }

    private static let log = Logger(subsystem: "coda.plugin.aistems", category: "accompaniment")

    @Published private(set) var separationPhase: SeparationPhase = .idle
    /// Whether a complete local file was found for the current song.
    /// nil = not checked yet.
    @Published private(set) var localFileAvailable: Bool?
    /// Full matching outcome for the current song: resolved file, or
    /// duration-close candidates to pick from, plus scan diagnostics.
    @Published private(set) var matchResult: LocalMatchResult?
    /// Stream URLs captured for recent playback (in memory only).
    @Published private(set) var capturedStreamCount = 0

    private var separationTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?

    private init() {}

    /// Called by the plugin controller's poller when the host track
    /// changes (only while the plugin is on): stops stem playback
    /// belonging to another track and surfaces cached stems for the new
    /// one without loading any model.
    func handleTrackChanged() {
        guard PluginPrefs.isEnabled else { return }
        let track = HostBridge.nowPlaying()
        if StemMixerPlayer.shared.isLoaded,
           StemMixerPlayer.shared.loadedTrackKey != track?.trackKey {
            StemMixerPlayer.shared.stop()
        }
        Task { await refresh(for: track) }
    }

    /// Refreshes phase + local-file availability for the current song.
    /// Called when the dual-track page opens.
    func refreshForCurrentTrack() async {
        await refresh(for: HostBridge.nowPlaying())
    }

    private func refresh(for track: NowPlayingTrack?) async {
        guard PluginPrefs.isEnabled else { return }
        guard let track else {
            separationPhase = .idle
            localFileAvailable = nil
            matchResult = nil
            return
        }
        capturedStreamCount = StreamURLCapture.shared.count
        if case .running = separationPhase { return }
        // Stem cache first: a previously separated song (local or
        // online) loads instantly — no scan, no download, no re-run.
        if let cached = HostBridge.cachedStems(
            for: track,
            cacheRoot: StemModelManager.shared.stemCacheDirectory
        ) {
            localFileAvailable = true
            separationPhase = .ready(cached.result, cached.directory)
            return
        }
        // Scanning the cache can open many files; keep it off the main actor.
        let result = await Task.detached(priority: .userInitiated) {
            HostBridge.matchLocalAudio(for: track)
        }.value
        matchResult = result
        localFileAvailable = result.resolvedURL != nil
        separationPhase = .idle
    }

    /// Starts local CoreML AI stem separation for the current song.
    /// With no explicit file it uses the resolved match, re-scanning
    /// first if needed; ambiguous candidates are never guessed — the
    /// page lists them for the user to pick.
    func startLocalAISeparation(with explicitURL: URL? = nil) {
        guard PluginPrefs.isEnabled else { return }
        guard let track = HostBridge.nowPlaying() else {
            separationPhase = .failed("没有正在播放的歌曲，请先在 Coda 里播放一首歌。")
            return
        }
        let models = StemModelManager.shared
        let model = models.activeInstalledModel
        if SeparationSettings.method == .local, model == nil {
            separationPhase = .failed(LocalStemSeparationEngine.SeparationError.modelNotInstalled.localizedDescription)
            return
        }
        if let explicitURL {
            beginSeparation(track: track, localAudioURL: explicitURL, model: model)
            return
        }
        if let resolved = matchResult?.resolvedURL, HostBridge.isReadableAudioFile(resolved) {
            beginSeparation(track: track, localAudioURL: resolved, model: model)
            return
        }
        separationPhase = .running(progress: 0.01, status: "正在查找本地音频…")
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                HostBridge.matchLocalAudio(for: track)
            }.value
            matchResult = result
            localFileAvailable = result.resolvedURL != nil
            if let resolved = result.resolvedURL {
                beginSeparation(track: track, localAudioURL: resolved, model: model)
            } else if !result.candidates.isEmpty {
                separationPhase = .failed("找到 \(result.candidates.count) 个时长接近的本地文件，无法确定是哪一首，请在下方候选列表里点选（点选后开始分轨并记住）。")
            } else if let hint = result.encryptedHint {
                separationPhase = .failed(hint)
            } else {
                separationPhase = .failed("没找到这首歌的本地音频文件。先在 Coda 里下载这首歌，或完整播放一遍让它缓存完整，再点「重新扫描」；也可以手动选择音频文件。")
            }
        }
    }

    /// Downloads the whole current song from its captured stream URL
    /// (parallel Range, progress/speed/cancel), validates the duration
    /// against the current song, then separates it. This is the main
    /// path when no complete local file exists yet: it does not depend
    /// on the host cache and does not require playing the song through.
    func startDownloadCurrentSongAndSeparate() {
        guard PluginPrefs.isEnabled else { return }
        guard let track = HostBridge.nowPlaying() else {
            separationPhase = .failed("没有正在播放的歌曲，请先在 Coda 里播放一首歌。")
            return
        }
        let models = StemModelManager.shared
        let model = models.activeInstalledModel
        if SeparationSettings.method == .local, model == nil {
            separationPhase = .failed(LocalStemSeparationEngine.SeparationError.modelNotInstalled.localizedDescription)
            return
        }
        if let cached = HostBridge.cachedStems(
            for: track,
            cacheRoot: StemModelManager.shared.stemCacheDirectory
        ) {
            localFileAvailable = true
            separationPhase = .ready(cached.result, cached.directory)
            return
        }
        let candidates = StreamURLCapture.shared.candidates()
        capturedStreamCount = candidates.count
        guard !candidates.isEmpty else {
            separationPhase = .failed(SongDownloadError.noCapturedURL.localizedDescription)
            return
        }
        downloadTask?.cancel()
        separationPhase = .running(progress: 0.01, status: "正在下载当前歌曲…")
        downloadTask = Task {
            var lastError: Error = SongDownloadError.noCapturedURL
            // Most plausible captured URL first; a stale/wrong one fails
            // probe or duration validation and the next is tried.
            for record in candidates.prefix(3) {
                if Task.isCancelled { break }
                do {
                    let probe = try await SongDownloader.probe(record: record)
                    let songsDir = PluginDirs.downloads
                        .appendingPathComponent("Songs", isDirectory: true)
                    let destination = songsDir.appendingPathComponent(
                        "\(track.trackKey).\(probe.fileExtension)")
                    if !(HostBridge.isReadableAudioFile(destination)
                         && Self.durationMatches(destination, track: track)) {
                        let tracker = DownloadSpeedTracker()
                        tracker.resetBaseline(totalDownloaded: 0)
                        try await SongDownloader.download(
                            record: record, probe: probe,
                            destination: destination
                        ) { received in
                            let speed = tracker.update(totalDownloaded: received)
                            let fraction = probe.totalBytes > 0
                                ? Double(received) / Double(probe.totalBytes) : 0
                            Task { @MainActor in
                                guard case .running = self.separationPhase else { return }
                                self.separationPhase = .running(
                                    progress: max(0.01, fraction),
                                    status: "正在下载当前歌曲 \(Int(fraction * 100))% · \(String(format: "%.1f", speed / 1_000_000)) MB/s")
                            }
                        }
                    }
                    guard HostBridge.isReadableAudioFile(destination) else {
                        try? FileManager.default.removeItem(at: destination)
                        throw SongDownloadError.unreadable
                    }
                    guard Self.durationMatches(destination, track: track) else {
                        try? FileManager.default.removeItem(at: destination)
                        throw SongDownloadError.durationMismatch
                    }
                    HostBridge.rememberChoice(destination, for: track)
                    var updated = self.matchResult ?? LocalMatchResult()
                    updated.resolvedURL = destination
                    updated.candidates = []
                    self.matchResult = updated
                    self.localFileAvailable = true
                    self.beginSeparation(track: track, localAudioURL: destination,
                                         model: model)
                    return
                } catch is CancellationError {
                    self.separationPhase = .idle
                    return
                } catch {
                    lastError = error
                }
            }
            if Task.isCancelled {
                self.separationPhase = .idle
            } else {
                self.separationPhase = .failed(
                    (lastError as? LocalizedError)?.errorDescription
                        ?? "下载当前歌曲失败：\(lastError.localizedDescription)")
            }
        }
    }

    private static func durationMatches(_ url: URL, track: NowPlayingTrack) -> Bool {
        guard track.duration > 0 else { return true }
        guard let duration = HostBridge.audioDuration(of: url) else { return false }
        return abs(duration - track.duration) <= 3.0
    }

    /// User picked one of the ambiguous candidates: remember it for this
    /// song and separate it right away.
    func chooseCandidate(_ candidate: LocalAudioCandidate) {
        guard PluginPrefs.isEnabled, let track = HostBridge.nowPlaying() else { return }
        HostBridge.rememberChoice(candidate.url, for: track)
        var updated = matchResult ?? LocalMatchResult()
        updated.resolvedURL = candidate.url
        updated.candidates = []
        matchResult = updated
        localFileAvailable = true
        startLocalAISeparation(with: candidate.url)
    }

    /// Manual fallback: copy the picked file into plugin storage (the
    /// document-picker URL is security-scoped and may not persist),
    /// remember it for this song, and separate it right away.
    func useManualFile(_ pickedURL: URL) {
        guard PluginPrefs.isEnabled, let track = HostBridge.nowPlaying() else { return }
        let scoped = pickedURL.startAccessingSecurityScopedResource()
        defer { if scoped { pickedURL.stopAccessingSecurityScopedResource() } }
        guard HostBridge.isReadableAudioFile(pickedURL) else {
            let ext = pickedURL.pathExtension.lowercased()
            separationPhase = .failed(
                HostBridge.encryptedExtensions.contains(ext)
                    ? "选中的文件是加密格式（.\(ext)），无法分轨，请选择普通音频文件（MP3/M4A/FLAC/WAV 等）。"
                    : "选中的文件无法读取为音频，请选择普通音频文件（MP3/M4A/FLAC/WAV 等）。")
            return
        }
        let manualDir = PluginDirs.root.appendingPathComponent("ManualAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: manualDir, withIntermediateDirectories: true)
        let ext = pickedURL.pathExtension.isEmpty ? "audio" : pickedURL.pathExtension
        let destination = manualDir.appendingPathComponent("\(track.trackKey).\(ext)")
        var finalURL = pickedURL
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: pickedURL, to: destination)
            finalURL = destination
        } catch {
            Self.log.error("manual file copy failed: \(error.localizedDescription, privacy: .public)")
        }
        HostBridge.rememberChoice(finalURL, for: track)
        var updated = matchResult ?? LocalMatchResult()
        updated.resolvedURL = finalURL
        updated.candidates = []
        matchResult = updated
        localFileAvailable = true
        startLocalAISeparation(with: finalURL)
    }

    /// Last audio file a separation was attempted on, for one-tap
    /// local retry after an online failure.
    private var lastSeparation: (track: NowPlayingTrack, url: URL)?

    func retryWithLocalSeparation() {
        guard PluginPrefs.isEnabled, let last = lastSeparation else { return }
        guard let model = StemModelManager.shared.activeInstalledModel else {
            separationPhase = .failed(LocalStemSeparationEngine.SeparationError.modelNotInstalled.localizedDescription)
            return
        }
        beginSeparation(track: last.track, localAudioURL: last.url,
                        model: model, forceLocal: true)
    }

    private func beginSeparation(track: NowPlayingTrack, localAudioURL: URL,
                                 model: StemModelDescriptor?,
                                 forceLocal: Bool = false) {
        if let cached = HostBridge.cachedStems(
            for: track,
            cacheRoot: StemModelManager.shared.stemCacheDirectory
        ) {
            localFileAvailable = true
            separationPhase = .ready(cached.result, cached.directory)
            return
        }
        separationTask?.cancel()
        let models = StemModelManager.shared
        localFileAvailable = true
        lastSeparation = (track, localAudioURL)
        let key = track.trackKey
        let cacheRoot = models.stemCacheDirectory
        let method = forceLocal ? SeparationMethod.local : SeparationSettings.method
        let startedAt = Date()

        separationPhase = .running(progress: 0.01, status: "正在准备音频…")
        separationTask = Task {
            do {
                let separated: (result: SeparatedStemsResult, directory: URL)
                if method != .local {
                    separated = try await OnlineStemSeparator.separate(
                        audioURL: localAudioURL, trackKey: key,
                        cacheRoot: cacheRoot, method: method
                    ) { progress, status in
                        Task { @MainActor in
                            self.separationPhase = .running(progress: progress, status: status)
                        }
                    }
                } else {
                    guard let model else {
                        throw LocalStemSeparationEngine.SeparationError.modelNotInstalled
                    }
                    let compiledURL = models.compiledModelURL(for: model.id)
                    let modelURL = FileManager.default.fileExists(atPath: compiledURL.path)
                        ? compiledURL
                        : models.packageModelURL(for: model.id)
                    separated = try await LocalStemSeparationEngine.shared.separate(
                        audioURL: localAudioURL,
                        trackKey: key,
                        modelID: model.id,
                        modelURL: modelURL,
                        cacheRoot: cacheRoot
                    ) { progress, status in
                        Task { @MainActor in
                            var text = status
                            if progress > 0.15, progress < 1 {
                                let elapsed = Date().timeIntervalSince(startedAt)
                                let remaining = elapsed / progress * (1 - progress)
                                text += "（预计剩余约 \(Int(remaining.rounded())) 秒）"
                            }
                            self.separationPhase = .running(progress: progress, status: text)
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                HostBridge.writeStemCacheMeta(track: track,
                                              directory: separated.directory)
                self.separationPhase = .ready(separated.result, separated.directory)
                models.refreshStemCacheSize()
            } catch is CancellationError {
                self.separationPhase = .idle
            } catch {
                Self.log.error("AI stem separation failed: \(error.localizedDescription, privacy: .public)")
                self.separationPhase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelLocalAISeparation() {
        downloadTask?.cancel()
        downloadTask = nil
        separationTask?.cancel()
        separationTask = nil
        separationPhase = .idle
    }

    /// The plugin was switched off: stop stem playback and any running
    /// separation, and release the CoreML model. Downloaded models and
    /// the stem cache stay on disk.
    func handlePluginDisabled() {
        StreamURLCapture.shared.clear()
        capturedStreamCount = 0
        cancelLocalAISeparation()
        StemMixerPlayer.shared.stop()
        Task { await LocalStemSeparationEngine.shared.unloadModel() }
    }

    /// Enter dual-track playback: pause the host, start stems at the
    /// host's current position.
    func activateSeparatedStemsPlayback(mode: StemListeningMode = .accompaniment) {
        guard PluginPrefs.isEnabled else { return }
        guard case .ready(let result, let directory) = separationPhase else { return }
        let startAt = HostBridge.nowPlaying()?.elapsed ?? 0
        HostBridge.pauseHost()
        try? AVAudioSession.sharedInstance().setActive(true)
        do {
            StemMixerPlayer.shared.mode = mode
            try StemMixerPlayer.shared.load(result: result, in: directory, startAt: startAt)
        } catch {
            separationPhase = .failed("启动分轨播放失败：\(error.localizedDescription)")
        }
    }

    /// Leave dual-track playback: sync the position back to the host
    /// (best-effort seek, see HostBridge.seekHost) and resume it.
    func stopSeparatedStemsAndReturnToMainPlayer() {
        let resumeAt = StemMixerPlayer.shared.currentTime
        StemMixerPlayer.shared.stop()
        if resumeAt > 0 {
            HostBridge.seekHost(to: resumeAt)
        }
        HostBridge.playHost()
    }
}
