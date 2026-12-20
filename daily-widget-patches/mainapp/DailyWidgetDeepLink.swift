import Foundation

// 每日推荐小组件：点歌深链处理。
//
// 放置路径：Sources/Coda/Features/Widget/DailyWidgetDeepLink.swift
// 深链格式：coda-widget://daily?provider=<rawValue>&id=<Track.id>
// 接入点见 PATCHES.md：IOSMainWindow.body 加 .onOpenURL，
// Info.plist 注册 coda-widget URL scheme（源码目前没有任何 URL scheme、
// 没有 onOpenURL，这是新增入口）。
//
// 核对过的源码 API：
// - Destination.aggregate(.daily(provider))：聚合日推页
//   （Navigation.swift / AggregateHomeView.swift 的 AggregatePage.daily），
//   IOSMainWindow.openDestination(_:) 是现成的导航入口（private，
//   所以由它把闭包传进来）。
// - MusicProvider(rawValue:)：非法 id 返回 nil。
// - MusicProviderContext.scope(provider) + MusicLibrary.dailyRecommendSongs()：
//   在目标平台上下文里重新拉日推，找到 id 对应的歌。
// - MusicLibrary.songDetails(ids:) -> SongDetailPage.songs：日推里找不到
//   （跨天/已刷新）时的兜底。注意它内部按 id 路由到归属平台，
//   在 scope 里调用同样安全。
// - PlayerService.shared.play(tracks:source:startAt:context:)：
//   与 DailySongsView「播放全部」同一调用（source/context 都是 .daily），
//   startAt 定位到点中的那首，队列是整份日推。
//
// 「切到对应平台」：聚合模式下不切换主账号（那要走
// MusicAccountManager.makeBase，会动整个 App 的默认上下文），
// 而是用 scope 在目标平台上下文里取歌、打开该平台的聚合日推页；
// Track 自带 platformSong，播放器按歌的归属平台取流，不依赖主账号。
// 这与聚合首页点开某平台日推卡的行为一致。

#if os(iOS)

@MainActor
enum DailyWidgetDeepLink {
    /// 处理小组件深链。是 coda-widget 链接就返回 true（哪怕参数不全，
    /// 也只打开日推页兜底），不是则返回 false 交给其他处理。
    /// - Parameter openDestination: IOSMainWindow.openDestination 的转发。
    @discardableResult
    static func handle(_ url: URL, openDestination: @escaping (Destination) -> Void) async -> Bool {
        guard url.scheme == "coda-widget" else { return false }

        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let providerRaw = query.first { $0.name == "provider" }?.value ?? ""
        let trackID = query.first { $0.name == "id" }?.value.flatMap(Int.init)

        // 平台参数缺失/非法：退到第一个已登录平台；一个都没有就只打开首页日推入口。
        let provider = MusicProvider(rawValue: providerRaw)
            ?? AggregateMode.shared.providers.first
        guard let provider else {
            openDestination(.daily)
            return true
        }

        // 只打开：直接进该平台日推页，不播放。
        guard DailyWidgetShared.tapAction != "open", let trackID else {
            openDestination(.aggregate(.daily(provider)))
            return true
        }

        // 直接播放：先在目标平台日推里找这首歌（队列用整份日推）。
        let daily = try? await MusicProviderContext.scope(provider) {
            try await MusicLibrary.dailyRecommendSongs()
        }
        if let daily, let track = daily.first(where: { $0.id == trackID }) {
            PlayerService.shared.play(tracks: daily, source: .daily, startAt: track, context: .daily)
            return true
        }

        // 日推里没有（跨天点了旧小组件）：按 id 单独取歌播。
        let detail = try? await MusicProviderContext.scope(provider) {
            try await MusicLibrary.songDetails(ids: [trackID])
        }
        if let track = detail?.songs.first(where: { $0.id == trackID }) ?? detail?.songs.first {
            PlayerService.shared.play(tracks: [track], source: .daily, context: .daily)
            return true
        }

        // 都找不到：打开日推页让用户自己选，不静默失败。
        openDestination(.aggregate(.daily(provider)))
        return true
    }
}

#endif
