import AVFoundation
import Combine
import Foundation
import os

/// Coordinates optional local AI stem separation for the currently playing
/// track (feature plugin `aiAccompaniment`, off by default).
///
/// Ported from 91vrvd/Coda's AccompanimentCoordinator, keeping only the
/// local-AI path: online accompaniment matching and the K歌 studio that also
/// lived in that type arrive as their own feature plugins in later batches.
/// While the plugin is off nothing here runs: no model is downloaded or
/// loaded and no separation starts. Separation needs a local audio file —
/// the playing cache/download copy, or the active stream downloaded on
/// demand — exactly as in the enhanced fork.
@MainActor
final class AccompanimentCoordinator: ObservableObject {
    static let shared = AccompanimentCoordinator()

    enum SeparationPhase: Equatable {
        case idle
        case running(progress: Double, status: String)
        case ready(SeparatedStemsResult, URL)
        case failed(String)
    }

    private static let log = Logger(subsystem: "wow.caicai.coda", category: "accompaniment")

    @Published private(set) var separationPhase: SeparationPhase = .idle

    private var separationTask: Task<Void, Never>?

    private init() {}

    static func trackKey(for track: Track) -> String {
        let provider = track.platformSong?.source.rawValue ?? MusicProviderContext.shared.current.rawValue
        return "\(provider)_\(track.id)"
    }

    /// Called by the player when a new track starts (only while the plugin
    /// is on): stops stem playback belonging to another track and surfaces
    /// already-cached stems for the new one without loading any model.
    func handleTrackChanged(_ track: Track?) async {
        guard FeaturePlugins.isEnabled(.aiAccompaniment) else { return }

        if StemMixerPlayer.shared.isLoaded,
           let track, StemMixerPlayer.shared.loadedTrackKey != Self.trackKey(for: track) {
            StemMixerPlayer.shared.stop()
        }

        guard let track else {
            separationPhase = .idle
            return
        }

        let key = Self.trackKey(for: track)
        if let cached = await LocalStemSeparationEngine.shared.cachedResult(
            for: key,
            cacheRoot: StemModelManager.shared.stemCacheDirectory
        ) {
            separationPhase = .ready(cached.result, cached.directory)
        } else if case .running = separationPhase {
            // A separation for the previous track is still going; leave its
            // progress alone rather than pretending this track is ready.
        } else {
            separationPhase = .idle
        }
    }

    /// Refreshes the phase for `track` from the on-disk stem cache. Called
    /// when the dual-track page opens, so a track separated earlier shows
    /// as ready even if it started playing before the plugin was enabled.
    func refreshCachedStems(for track: Track) async {
        guard FeaturePlugins.isEnabled(.aiAccompaniment) else { return }
        if case .running = separationPhase { return }
        let key = Self.trackKey(for: track)
        if let cached = await LocalStemSeparationEngine.shared.cachedResult(
            for: key,
            cacheRoot: StemModelManager.shared.stemCacheDirectory
        ) {
            separationPhase = .ready(cached.result, cached.directory)
        } else {
            separationPhase = .idle
        }
    }

    /// Starts optional local CoreML AI stem separation for `track`.
    func startLocalAISeparation(for track: Track) {
        guard FeaturePlugins.isEnabled(.aiAccompaniment) else { return }
        separationTask?.cancel()
        let models = StemModelManager.shared
        guard let model = models.activeInstalledModel else {
            separationPhase = .failed(LocalStemSeparationEngine.SeparationError.modelNotInstalled.localizedDescription)
            return
        }
        let compiledURL = models.compiledModelURL(for: model.id)
        let modelURL = FileManager.default.fileExists(atPath: compiledURL.path)
            ? compiledURL
            : models.packageModelURL(for: model.id)
        let key = Self.trackKey(for: track)
        let cacheRoot = models.stemCacheDirectory

        separationPhase = .running(progress: 0.01, status: "正在准备本地音频缓存…")
        separationTask = Task {
            do {
                guard let localAudioURL = await self.ensureLocalAudioURL(for: track) else {
                    throw LocalStemSeparationEngine.SeparationError.invalidAudioFile
                }
                let separated = try await LocalStemSeparationEngine.shared.separate(
                    audioURL: localAudioURL,
                    trackKey: key,
                    modelID: model.id,
                    modelURL: modelURL,
                    cacheRoot: cacheRoot
                ) { progress, status in
                    Task { @MainActor in
                        self.separationPhase = .running(progress: progress, status: status)
                    }
                }
                guard !Task.isCancelled else { return }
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
        separationTask?.cancel()
        separationTask = nil
        separationPhase = .idle
    }

    /// The plugin was switched off: stop stem playback and any running
    /// separation, and release the CoreML model. Downloaded models and the
    /// stem cache stay on disk.
    func handlePluginDisabled() {
        cancelLocalAISeparation()
        StemMixerPlayer.shared.stop()
        Task { await LocalStemSeparationEngine.shared.unloadModel() }
    }

    func activateSeparatedStemsPlayback(mode: StemListeningMode = .accompaniment) {
        guard FeaturePlugins.isEnabled(.aiAccompaniment) else { return }
        guard case .ready(let result, let directory) = separationPhase else { return }
        let startAt = PlayerService.shared.progress
        PlayerService.shared.pause()
        do {
            StemMixerPlayer.shared.mode = mode
            try StemMixerPlayer.shared.load(result: result, in: directory, startAt: startAt)
        } catch {
            separationPhase = .failed("启动分轨播放失败：\(error.localizedDescription)")
        }
    }

    func stopSeparatedStemsAndReturnToMainPlayer() {
        let resumeAt = StemMixerPlayer.shared.currentTime
        StemMixerPlayer.shared.stop()
        if resumeAt > 0 {
            PlayerService.shared.seek(to: resumeAt)
        }
    }

    /// Best-effort local file for `track`: the playing cache/download copy,
    /// an earlier backing download, or the active stream fetched on demand.
    func ensureLocalAudioURL(for track: Track) async -> URL? {
        if let cached = await resolveCachedLocalAudioURL(for: track), Self.isReadableAudioFile(cached) {
            return cached
        }
        if let activeRemote = PlayerService.shared.activeRemoteAudioURL(for: track.id),
           let downloaded = await downloadBackingFile(from: activeRemote, for: track),
           Self.isReadableAudioFile(downloaded) {
            return downloaded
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

    private func downloadBackingFile(from remoteURL: URL, for track: Track) async -> URL? {
        if remoteURL.isFileURL, FileManager.default.fileExists(atPath: remoteURL.path) {
            return remoteURL
        }
        let backingDir = CodaDirectories.caches("KaraokeBacking")
        try? FileManager.default.createDirectory(at: backingDir, withIntermediateDirectories: true)
        let rawExt = remoteURL.pathExtension.lowercased()
        let ext = ["mp3", "m4a", "flac", "wav", "aac", "ogg", "caf"].contains(rawExt) ? rawExt : "mp3"
        let dest = backingDir.appendingPathComponent("\(Self.trackKey(for: track)).\(ext)")
        if FileManager.default.fileExists(atPath: dest.path) {
            if Self.isReadableAudioFile(dest) { return dest }
            try? FileManager.default.removeItem(at: dest)
        }
        do {
            var req = URLRequest(url: remoteURL, timeoutInterval: 25)
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            let (tmp, response) = try await URLSession.shared.download(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tmp)
                return nil
            }
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tmp, to: dest)
            if !Self.isReadableAudioFile(dest) {
                try? FileManager.default.removeItem(at: dest)
                return nil
            }
            return dest
        } catch {
            Self.log.error("Failed to cache backing audio: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Best-effort lookup of an already cached or downloaded local audio file for `track`.
    func resolveCachedLocalAudioURL(for track: Track) async -> URL? {
        if let activeLocal = PlayerService.shared.activeLocalAudioURL(for: track.id),
           FileManager.default.fileExists(atPath: activeLocal.path) {
            return activeLocal
        }
        if let scope = AccountStore.shared.offlineScope,
           let lease = try? await OfflineStore.shared.acquire(
               accountScope: scope,
               trackID: track.id,
               preferredQuality: SettingsManager.shared.audioQuality.rawValue
           ) {
            let fileURL = lease.url
            try? await OfflineStore.shared.release(lease)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                return fileURL
            }
        }
        if let entry = try? await AudioCache.shared.fallbackEntry(for: track.id),
           FileManager.default.fileExists(atPath: entry.fileURL.path) {
            return entry.fileURL
        }
        let backingDir = CodaDirectories.caches("KaraokeBacking")
        let prefix = Self.trackKey(for: track)
        if let files = try? FileManager.default.contentsOfDirectory(at: backingDir, includingPropertiesForKeys: nil),
           let existing = files.first(where: { $0.deletingPathExtension().lastPathComponent == prefix }),
           FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        return nil
    }
}
