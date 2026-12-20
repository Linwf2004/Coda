import Foundation

#if os(iOS)

// 每日推荐小组件播放控件命令通道。
// 小组件 AppIntent 写共享容器 daily-command.txt（stamp action provider index）
// 并发 Darwin 通知 coda.daily.command；本文件在主 App 内监听执行，
// 全程不走 URL scheme，不弹「在 Coda 中打开」。
// action: playDaily（播该平台日推队列第 index 首）/ next / previous / toggle

@MainActor
public enum DailyWidgetCommand {
    private static var observing = false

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
        case "previous":
            PlayerService.shared.previous()
        case "toggle":
            PlayerService.shared.togglePlayPause()
        case "playDaily":
            // 冷启动时插件/账号可能还没 bootstrap 完，日推拉取会空/失败：
            // 重试最多约 30 秒，等就绪后再播，而不是一次失败就丢命令。
            if !AccountStore.shared.isBootstrapped { await AccountStore.shared.bootstrap() }
            var daily: [Track]?
            var provider: MusicProvider?
            for attempt in 0..<10 {
                provider = MusicProvider(rawValue: providerRaw)
                    ?? AggregateMode.shared.providers.first
                if let provider {
                    daily = try? await MusicProviderContext.scope(provider) {
                        try await MusicLibrary.dailyRecommendSongs()
                    }
                    if let daily, !daily.isEmpty { break }
                }
                if attempt < 9 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            }
            guard let provider, let daily, !daily.isEmpty else {
                DailyWidgetShared.defaults?.set(false, forKey: "playing")
                return
            }
            let track = daily[min(max(index, 0), daily.count - 1)]
            PlayerService.shared.play(tracks: daily, source: .daily, startAt: track, context: .daily)
            DailyWidgetShared.defaults?.set(index, forKey: "dailyWidget.queueIndex.\(provider.rawValue)")
            DailyWidgetShared.defaults?.set(true, forKey: "playing")
            DailyWidgetShared.reloadWidget()
        default:
            break
        }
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
        for _ in 0..<20 {
            if await PlayerService.shared.isPlaying { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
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
