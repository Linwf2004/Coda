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

    private var separationTask: Task<Void, Never>?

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
            return
        }
        localFileAvailable = HostBridge.localAudioURL(for: track) != nil
        if case .running = separationPhase { return }
        if let cached = await LocalStemSeparationEngine.shared.cachedResult(
            for: track.trackKey,
            cacheRoot: StemModelManager.shared.stemCacheDirectory
        ) {
            separationPhase = .ready(cached.result, cached.directory)
        } else {
            separationPhase = .idle
        }
    }

    /// Starts local CoreML AI stem separation for the current song.
    func startLocalAISeparation() {
        guard PluginPrefs.isEnabled else { return }
        guard let track = HostBridge.nowPlaying() else {
            separationPhase = .failed("没有正在播放的歌曲，请先在 Coda 里播放一首歌。")
            return
        }
        separationTask?.cancel()
        let models = StemModelManager.shared
        guard let model = models.activeInstalledModel else {
            separationPhase = .failed(LocalStemSeparationEngine.SeparationError.modelNotInstalled.localizedDescription)
            return
        }
        guard let localAudioURL = HostBridge.localAudioURL(for: track) else {
            localFileAvailable = false
            separationPhase = .failed("没找到这首歌的本地音频文件。先在 Coda 里下载这首歌，或完整播放一遍让它缓存完整，再回来分轨。")
            return
        }
        localFileAvailable = true
        let compiledURL = models.compiledModelURL(for: model.id)
        let modelURL = FileManager.default.fileExists(atPath: compiledURL.path)
            ? compiledURL
            : models.packageModelURL(for: model.id)
        let key = track.trackKey
        let cacheRoot = models.stemCacheDirectory

        separationPhase = .running(progress: 0.01, status: "正在准备本地音频…")
        separationTask = Task {
            do {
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
    /// separation, and release the CoreML model. Downloaded models and
    /// the stem cache stay on disk.
    func handlePluginDisabled() {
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
