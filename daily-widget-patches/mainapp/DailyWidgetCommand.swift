import Foundation
import Combine

#if os(iOS)

// 每日推荐小组件播放控件命令通道。
// 小组件 AppIntent 写共享容器 daily-command.txt（stamp action provider index）
// 并发 Darwin 通知 coda.daily.command；本文件在主 App 内监听执行，
// 全程不走 URL scheme，不弹「在 Coda 中打开」。
// action: playDaily（播该平台日推队列第 index 首）/ next / previous / toggle

@MainActor
public enum DailyWidgetCommand {
    private static var observing = false
    private static var cancellables: Set<AnyCancellable> = []
    private static var lastPublishedKey = ""
    private static var lastPlayDailyKey = ""
    private static var lastPlayDailyStamp: TimeInterval = 0
    private static var playDailyInFlight = false

    /// 切歌/播放状态一变就写共享组并刷新日推小组件。
    /// 之前只有点按瞬间 reload 一次，歌曲 resolve 完真正切过去时
    /// WidgetBridge 只 reload CodaPlayerWidget，日推小组件歌名/封面
    /// 停在旧歌（小号封面小、歌名截断，看起来完全没变）。
    static func publishNowPlaying(force: Bool = false) {
        let player = PlayerService.shared
        let track = player.currentTrack
        let title = track?.name ?? ""
        let artist = track?.artistNames ?? ""
        var indexKey = ""
        if player.source == .daily, player.currentIndex >= 0, let track {
            indexKey = "\(track.provider.rawValue):\(player.currentIndex)"
        }
        let key = "\(title)|\(artist)|\(player.isPlaying)|\(indexKey)"
        guard force || key != lastPublishedKey else { return }
        lastPublishedKey = key
        let defaults = DailyWidgetShared.defaults
        if !title.isEmpty {
            defaults?.set(title, forKey: "title")
            defaults?.set(artist, forKey: "artist")
        }
        defaults?.set(player.isPlaying, forKey: "playing")
        defaults?.set(Date().timeIntervalSince1970, forKey: "dailyWidget.nowStamp")
        if player.source == .daily, player.currentIndex >= 0, let track {
            defaults?.set(player.currentIndex,
                          forKey: "dailyWidget.queueIndex.\(track.provider.rawValue)")
        }
        defaults?.synchronize()
        RunLog.info(.app, "小组件状态已发布：title=\(title) playing=\(player.isPlaying) index=\(indexKey)")
        DailyWidgetShared.reloadWidget()
    }

    /// resolve 慢时点按瞬间的 reload 读到的还是旧歌，延迟补刷几次兜底，
    /// 每次都走 publishNowPlaying 的变化检测，没变化不浪费 reload 预算。
    static func schedulePublishRetries() {
        for delay in [0.8, 2.5, 5.0] {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                publishNowPlaying()
            }
        }
    }

    public static func startObserving() {
        guard !observing else { return }
        observing = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, _, _, _ in
                Task { @MainActor in DailyWidgetCommand.handlePending() }
            },
            "coda.daily.command" as CFString, nil, .deliverImmediately)
        handlePending()
        // 订阅当前歌曲/播放状态：切歌、自动下一首、暂停恢复都同步到小组件。
        PlayerService.shared.$currentTrack
            .receive(on: DispatchQueue.main)
            .sink { _ in Task { @MainActor in DailyWidgetCommand.publishNowPlaying(); DailyWidgetCommand.schedulePublishRetries() } }
            .store(in: &cancellables)
        PlayerService.shared.$isPlaying
            .receive(on: DispatchQueue.main)
            .sink { _ in Task { @MainActor in DailyWidgetCommand.publishNowPlaying() } }
            .store(in: &cancellables)
        publishNowPlaying()
    }

    public static func handlePending() {
        guard let container = DailyWidgetShared.containerURL,
              let text = try? String(contentsOf: container.appendingPathComponent("daily-command.txt"), encoding: .utf8)
        else { return }
        let parts = text.split(separator: " ").map(String.init)
        guard parts.count >= 2, let stamp = Double(parts[0]) else { return }
        let defaults = DailyWidgetShared.defaults
        let handled = defaults?.double(forKey: "dailyWidget.handledCommandStamp") ?? 0
        guard stamp > handled, Date().timeIntervalSince1970 - stamp < 180 else { clearPending(); return }
        defaults?.set(stamp, forKey: "dailyWidget.handledCommandStamp")
        RunLog.info(.app, "小组件命令文件收到：\(text)")
        let action = parts[1]
        let providerRaw = parts.count > 2 ? parts[2] : ""
        let index = parts.count > 3 ? (Int(parts[3]) ?? 0) : 0
        Task { await execute(action: action, providerRaw: providerRaw, index: index) }
    }

    private static func clearPending() {
        DailyWidgetShared.defaults?.removeObject(forKey: "dailyWidget.pendingPlayStamp")
        DailyWidgetShared.reloadWidget()
    }

    static func execute(action: String, providerRaw: String, index: Int) async {
        RunLog.info(.app, "小组件命令执行：\(action) provider=\(providerRaw) index=\(index)")
        defer { clearPending() }
        switch action {
        case "next":
            PlayerService.shared.next()
            publishNowPlaying(); schedulePublishRetries()
        case "previous":
            PlayerService.shared.previous()
            publishNowPlaying(); schedulePublishRetries()
        case "toggle":
            PlayerService.shared.togglePlayPause()
            publishNowPlaying(); schedulePublishRetries()
        case "playDaily":
            // 同一次点按可能两条路都到：宿主 intent 直接执行 + 命令文件
            // 被 handlePending 再执行一遍。5 秒内同平台同位置只播一次，
            // 避免双份拉取/resolve 互相打架造成间歇卡死。
            let playKey = "\(providerRaw):\(index)"
            let nowStamp = Date().timeIntervalSince1970
            if playDailyInFlight || (playKey == lastPlayDailyKey && nowStamp - lastPlayDailyStamp < 5) {
                RunLog.info(.app, "小组件 playDaily 去重跳过：\(playKey) inFlight=\(playDailyInFlight)")
                return
            }
            playDailyInFlight = true
            lastPlayDailyKey = playKey
            lastPlayDailyStamp = nowStamp
            defer { playDailyInFlight = false }
            // 冷启动 bootstrap/日推拉取都加超时上限：之前最坏 30 秒重试
            // 全程堵在 intent perform 里，系统超时后小组件像卡死。
            // 现在 bootstrap ≤8 秒、单次拉取 ≤6 秒、最多 4 次间隔 1.5 秒。
            if !AccountStore.shared.isBootstrapped {
                await withTimeout(seconds: 8) { await AccountStore.shared.bootstrap() }
            }
            var daily: [Track]?
            var provider: MusicProvider?
            for attempt in 0..<4 {
                provider = MusicProvider(rawValue: providerRaw)
                    ?? AggregateMode.shared.providers.first
                if let provider {
                    let fetched = await withTimeout(seconds: 6) {
                        try? await MusicProviderContext.scope(provider) {
                            try await MusicLibrary.dailyRecommendSongs()
                        }
                    }
                    if let songs = fetched ?? nil, !songs.isEmpty { daily = songs; break }
                }
                if attempt < 3 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            }
            guard let provider, let daily, !daily.isEmpty else {
                RunLog.warning(.app, "小组件 playDaily 拉取超时/为空：provider=\(providerRaw)")
                DailyWidgetShared.defaults?.set(false, forKey: "playing")
                clearPending()
                publishNowPlaying(force: true)
                return
            }
            let track = daily[min(max(index, 0), daily.count - 1)]
            PlayerService.shared.play(tracks: daily, source: .daily, startAt: track, context: .daily)
            DailyWidgetShared.defaults?.set(index, forKey: "dailyWidget.queueIndex.\(provider.rawValue)")
            DailyWidgetShared.defaults?.set(true, forKey: "playing")
            publishNowPlaying(force: true)
            schedulePublishRetries()
        default:
            break
        }
    }
    /// 超时兜底：operation 超过 seconds 还没回来就放弃等待（后台任务
    /// 自行结束），intent 不被无限期堵住。
    static func withTimeout<T>(seconds: Double,
                               _ operation: @escaping () async -> T) async -> T? {
        await withCheckedContinuation { (cont: CheckedContinuation<T?, Never>) in
            let box = DailyTimeoutBox()
            Task {
                let value = await operation()
                if box.claim() { cont.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if box.claim() { cont.resume(returning: nil) }
            }
        }
    }
}

private final class DailyTimeoutBox: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

#endif

#if os(iOS)
// MARK: - Host-side AudioPlaybackIntents (cold-start background play)
//
// AudioPlaybackIntent perform() runs in the HOST APP process, launched in
// the background by the system — but only if the intent type is also
// defined in the main app target. Defined only in the widget extension,
// taps wrote the command file in the extension and nobody launched Coda,
// so nothing happened until the app was opened by hand. These mirror the
// widget-side definitions (same type names/parameters) and execute
// directly here, no command file round-trip.

import AppIntents

struct DailyPlayIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放每日推荐"
    static var isDiscoverable = false
    static var openAppWhenRun: Bool = false
    @Parameter(title: "平台") var providerID: String
    @Parameter(title: "位置") var index: Int
    init() { providerID = ""; index = 0 }
    init(providerID: String, index: Int) { self.providerID = providerID; self.index = index }
    func perform() async throws -> some IntentResult {
        RunLog.info(.app, "小组件播放 intent 已在主 App 执行：provider=\(providerID) index=\(index)")
        DailyWidgetShared.defaults?.set(Date().timeIntervalSince1970, forKey: "dailyWidget.pendingPlayStamp")
        DailyWidgetShared.reloadWidget()
        await DailyWidgetCommand.execute(action: "playDaily", providerRaw: providerID, index: index)
        // Wait until audio is actually playing before returning, so the
        // system does not reclaim the background-launched process.
        for _ in 0..<12 {
            if await PlayerService.shared.isPlaying { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        await MainActor.run { DailyWidgetCommand.publishNowPlaying(force: true) }
        RunLog.info(.app, "小组件播放 intent 结束：isPlaying=\(await PlayerService.shared.isPlaying)")
        return .result()
    }
}

struct DailyPauseIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "暂停"
    static var isDiscoverable = false
    static var openAppWhenRun: Bool = false
    init() {}
    func perform() async throws -> some IntentResult {
        RunLog.info(.app, "小组件暂停 intent 已在主 App 执行")
        await DailyWidgetCommand.execute(action: "toggle", providerRaw: "", index: 0)
        return .result()
    }
}

struct DailyStepIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "每日推荐切歌"
    static var isDiscoverable = false
    static var openAppWhenRun: Bool = false
    @Parameter(title: "方向") var delta: Int
    @Parameter(title: "平台") var providerID: String
    @Parameter(title: "总数") var total: Int
    init() { delta = 1; providerID = ""; total = 0 }
    init(delta: Int, providerID: String, total: Int) {
        self.delta = delta; self.providerID = providerID; self.total = total
    }
    func perform() async throws -> some IntentResult {
        RunLog.info(.app, "小组件切歌 intent 已在主 App 执行：delta=\(delta) provider=\(providerID)")
        let defaults = DailyWidgetShared.defaults
        let key = "dailyWidget.queueIndex.\(providerID)"
        let cur = defaults?.integer(forKey: key) ?? 0
        let next = total > 0 ? (cur + delta + total) % total : 0
        defaults?.set(next, forKey: key)
        if await PlayerService.shared.isPlaying {
            await DailyWidgetCommand.execute(action: delta > 0 ? "next" : "previous",
                                             providerRaw: providerID, index: next)
        }
        DailyWidgetShared.reloadWidget()
        return .result()
    }
}
#endif
