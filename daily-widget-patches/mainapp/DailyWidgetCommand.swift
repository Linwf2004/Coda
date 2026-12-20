import Foundation

#if os(iOS)

// 每日推荐小组件播放控件命令通道。
// 小组件 AppIntent 写共享容器 daily-command.txt（stamp action provider index）
// 并发 Darwin 通知 coda.daily.command；本文件在主 App 内监听执行，
// 全程不走 URL scheme，不弹「在 Coda 中打开」。
// action: playDaily（播该平台日推队列第 index 首）/ next / previous / toggle

@MainActor
enum DailyWidgetCommand {
    private static var observing = false

    static func startObserving() {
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

    static func handlePending() {
        guard let container = DailyWidgetShared.containerURL,
              let text = try? String(contentsOf: container.appendingPathComponent("daily-command.txt"), encoding: .utf8)
        else { return }
        let parts = text.split(separator: " ").map(String.init)
        guard parts.count >= 2, let stamp = Double(parts[0]) else { return }
        let defaults = DailyWidgetShared.defaults
        let handled = defaults?.double(forKey: "dailyWidget.handledCommandStamp") ?? 0
        guard stamp > handled, Date().timeIntervalSince1970 - stamp < 60 else { return }
        defaults?.set(stamp, forKey: "dailyWidget.handledCommandStamp")
        let action = parts[1]
        let providerRaw = parts.count > 2 ? parts[2] : ""
        let index = parts.count > 3 ? (Int(parts[3]) ?? 0) : 0
        Task { await execute(action: action, providerRaw: providerRaw, index: index) }
    }

    private static func execute(action: String, providerRaw: String, index: Int) async {
        switch action {
        case "next":
            PlayerService.shared.next()
        case "previous":
            PlayerService.shared.previous()
        case "toggle":
            PlayerService.shared.togglePlayPause()
        case "playDaily":
            guard let provider = MusicProvider(rawValue: providerRaw)
                    ?? AggregateMode.shared.providers.first else { return }
            let daily = try? await MusicProviderContext.scope(provider) {
                try await MusicLibrary.dailyRecommendSongs()
            }
            guard let daily, !daily.isEmpty else { return }
            let track = daily[min(max(index, 0), daily.count - 1)]
            PlayerService.shared.play(tracks: daily, source: .daily, startAt: track, context: .daily)
            DailyWidgetShared.defaults?.set(index, forKey: "dailyWidget.queueIndex.\(provider.rawValue)")
            DailyWidgetShared.reloadWidget()
        default:
            break
        }
    }
}

#endif
