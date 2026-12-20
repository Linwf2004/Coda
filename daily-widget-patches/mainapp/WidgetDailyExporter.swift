import Foundation
#if os(iOS)
import WidgetKit
#endif

// 每日推荐小组件：主 App 侧导出。
//
// 放置路径：Sources/Coda/Features/Widget/WidgetDailyExporter.swift
// （CodaCore SPM target 的 path 是 Sources/Coda，新文件自动纳入；
//   Xcode 工程的 Sources 分组若不是同步文件夹，需手动把文件加进 target。）
//
// 核对过的源码 API（zhay1 v0.1.702）：
// - AggregateMode.shared.providers：已启用且已登录的平台（用户顺序），@MainActor。
// - MusicProvider.supports(.dailySongs / .recommendedSongs)、.name、.rawValue。
// - MusicProviderContext.scope(provider) { ... }：在该平台上下文里发请求，
//   与 AggregateProviderHome.load(force:) 的用法一致。
// - MusicLibrary.dailyRecommendSongs()：@MainActor，优先插件
//   recommendations@1 getDailySongs，兜底 getRecommendedSongs
//   （MusicLibrary+Routing.swift）。调用前必须已登录（见 DailySongsView 的
//   guard account.isLoggedIn；聚合首页靠 AggregateProviderHome.isSignedIn），
//   这里靠 providers 只含已登录平台来保证。
// - Track.id: Int、Track.name、Track.artistNames、Track.album.picUrl: String?、
//   String.resizedImageURL(_:) -> URL?（Models.swift）。
//
// WidgetKit：源码里没有任何 WidgetKit 引用、没有 widget target，
// pbxproj 也没有显式链接。WidgetKit 是系统框架，iOS 上 `import WidgetKit`
// 靠 Swift autolink 即可链接，不需要改 pbxproj；macOS 上本文件整体不参与
// （#if os(iOS) 包住全部实现），CodaCore 的 macOS 构建不受影响。
// 另外再发一个 Darwin 通知作兜底（widget 进程一般收不到，仅作信号保留）。

#if os(iOS)

/// 主 App 与小组件共享的常量与设置键。设置页、深链处理共用这一份，
/// 避免键名在多处手写漂移。
enum DailyWidgetShared {
    /// 与小组件扩展同一套解析：ALTAppGroups → embedded.mobileprovision
    /// 的 application-groups → fallback。换证书/SideStore 时两边一致。
    static let appGroupID: String = {
        let fallback = "group.a4cb01159be1f588.1"
        if let alt = Bundle.main.infoDictionary?["ALTAppGroups"] {
            let groups: [String] = (alt as? [String]) ?? ((alt as? String).map { [$0] } ?? [])
            if let g = groups.first(where: { $0.hasPrefix("group.") }) { return g }
        }
        let url = Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")
        if let raw = try? Data(contentsOf: url),
           let start = raw.range(of: Data("<?xml".utf8)),
           let end = raw.range(of: Data("</plist>".utf8), options: .backwards) {
            let plist = raw.subdata(in: start.lowerBound..<end.upperBound)
            if let root = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil) as? [String: Any],
               let ent = root["Entitlements"] as? [String: Any],
               let groups = ent["com.apple.security.application-groups"] as? [String], !groups.isEmpty {
                if groups.contains(fallback) { return fallback }
                if let g = groups.first(where: { $0.hasPrefix("group.") }) { return g }
            }
        }
        return fallback
    }()
    static let widgetKind = "CodaDailyWidget"
    static let jsonFileName = "daily-widget.json"
    static let coversDirectoryName = "daily-covers"

    enum Key {
        /// String，平台 rawValue；空字符串 = 自动（第一个已登录平台）。
        static let defaultProvider = "dailyWidget.defaultProvider"
        /// [String]，不在小组件里显示的平台 rawValue。
        static let hiddenProviders = "dailyWidget.hiddenProviders"
        /// String："player"（默认）/ "list3" / "list4" / "list5" / "grid"。
        static let layout = "dailyWidget.layout"
        /// String："play"（点歌直接播放）/ "open"（只打开日推页）。
        static let tapAction = "dailyWidget.tapAction"
    }

    /// App Group 共享 UserDefaults。entitlement 没加上时返回 nil，
    /// 调用方必须容忍（当前 CodaIOS.entitlements 里 app group 还在注释里）。
    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroupID) }

    /// App Group 共享容器目录。entitlement 没加上时为 nil。
    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    static var tapAction: String { defaults?.string(forKey: Key.tapAction) ?? "play" }

    /// 刷新小组件时间线。主 App 链接了 WidgetKit（autolink）时直接调；
    /// 同时发 Darwin 通知兜底。
    private static var lastReloadStamp: TimeInterval = 0
    private static var trailingReloadScheduled = false
    static func reloadWidget() {
        // 合并高频 reload：WidgetKit 有刷新预算，导出/命令/状态发布
        // 连发 reload 会把预算打光，之后切歌 reload 被系统吞掉，
        // 表现为某个尺寸小组件间歇不刷新。1.5 秒内只发一次，
        // 窗口内的后续请求安排一次尾随 reload，不丢最终状态。
        let now = Date().timeIntervalSince1970
        if now - lastReloadStamp < 1.5 {
            if !trailingReloadScheduled {
                trailingReloadScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    DailyWidgetShared.trailingReloadScheduled = false
                    DailyWidgetShared.lastReloadStamp = 0
                    DailyWidgetShared.reloadWidget()
                }
            }
            return
        }
        lastReloadStamp = now
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("group.wow.caicai.coda.daily-widget.updated" as CFString),
            nil, nil, true)
    }

    /// 与 SidebarResources.dailyPeriod() 同一套日切：Asia/Shanghai、凌晨 6 点换日。
    /// JSON 的 date 用这个口径，小组件侧判断"是不是今天"时请用同一口径，
    /// 不要用设备本地日期，否则凌晨 0–6 点会误判过期。
    static func todayString(now: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let shifted = now.addingTimeInterval(-6 * 3600)
        let day = calendar.startOfDay(for: shifted)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day)
    }
}

/// 导出 JSON 的结构：{date, platforms:[{id, name, tracks:[{id, name, artist, coverFile}]}]}
/// coverFile 是 daily-covers/ 下的文件名，空字符串表示没有封面。
private struct DailyWidgetPayload: Codable {
    struct Platform: Codable {
        let id: String
        let name: String
        let playlistCoverFile: String
        let tracks: [TrackEntry]
    }
    struct TrackEntry: Codable {
        let id: Int
        let name: String
        let artist: String
        let coverFile: String
        let lyric: String
    }
    let date: String
    let platforms: [Platform]
}

@MainActor
final class WidgetDailyExporter {
    static let shared = WidgetDailyExporter()
    private init() {}

    private var isExporting = false
    /// 本进程内上次成功导出的 (日期, 平台集合)，用于进前台时去重。
    private var lastExportKey: String?

    /// 进前台 / 启动后调用：今天已导出过且平台集合没变就不重复拉。
    func refreshIfNeeded() {
        DailyWidgetCommand.startObserving()
        Task { await export(force: false) }
    }

    /// 登录状态变化、日推页手动刷新后调用：强制重新导出。
    func refresh(force: Bool = true) {
        Task { await export(force: force) }
    }

    func export(force: Bool) async {
        guard !isExporting else { return }
        guard let container = DailyWidgetShared.containerURL else {
            // App Group entitlement 还没加上（或签名里没有该 group）时走到这里。
            RunLog.warning(.app, "小组件导出跳过：App Group 容器不可用（\(DailyWidgetShared.appGroupID)）")
            return
        }
        // 平台列表完全动态：AggregateMode.providers 是「已安装插件注册的
        // 平台 ∩ 已登录 ∩ 已启用」（用户顺序），不硬编码任何平台 id——
        // 锅小洋插件源（GJY1026/coda-plugins）15 个插件里装了哪个、登录了
        // 哪个就出现哪个（如 applemusic/kuwo/migu/spotify/youtube 等新平台
        // 自动纳入；映匣无登录、Emby 等无推荐能力的自动被下面过滤掉）。
        // 能力判定走插件注册的 descriptor endpoints：supports(.dailySongs)
        // 对应 recommendations@1 getDailySongs，supports(.recommendedSongs)
        // 对应 getRecommendedSongs；两者都没有的跳过不显示。
        // 聚合首页只认 .dailySongs；这里把只有 .recommendedSongs 的平台也
        // 算上，因为 dailyRecommendSongs() 本身会兜底到推荐歌曲。
        // 平台显示名用 provider.name（插件注册的 descriptor.name）。
        let providers = AggregateMode.shared.providers.filter {
            $0.supports(.dailySongs) || $0.supports(.recommendedSongs)
        }
        let today = DailyWidgetShared.todayString()
        let key = today + "|" + providers.map(\.rawValue).joined(separator: ",")
        if !force, key == lastExportKey,
           FileManager.default.fileExists(atPath: container.appendingPathComponent(DailyWidgetShared.jsonFileName).path) {
            return
        }

        isExporting = true
        defer { isExporting = false }

        // 各平台并行拉，单个失败不拖垮其他平台（与 AggregateHomeModel.load 同思路）。
        // MusicLibrary 是 @MainActor，scope 是 TaskLocal，并行任务各自带上下文。
        var fetched: [MusicProvider: [Track]] = [:]
        var playlistCovers: [MusicProvider: String] = [:]
        await withTaskGroup(of: (MusicProvider, [Track]?, String?).self) { group in
            for provider in providers {
                group.addTask { @MainActor in
                    let result = try? await MusicProviderContext.scope(provider) { () async throws -> ([Track], String?) in
                        async let songs = MusicLibrary.dailyRecommendSongs()
                        let playlists = try? await MusicLibrary.recommendResource()
                        return (try await songs, playlists?.first?.coverURL)
                    }
                    return (provider, result?.0, result?.1)
                }
            }
            for await (provider, tracks, cover) in group {
                if let tracks, !tracks.isEmpty { fetched[provider] = tracks }
                if let cover, !cover.isEmpty { playlistCovers[provider] = cover }
            }
        }

        // 一个平台都没拉到时保留旧 JSON（可能是断网），不覆盖成空。
        guard !fetched.isEmpty else {
            RunLog.warning(.app, "小组件导出跳过：所有平台日推均为空/失败，保留旧数据")
            return
        }

        let coversDir = container.appendingPathComponent(DailyWidgetShared.coversDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true)

        var platforms: [DailyWidgetPayload.Platform] = []
        var usedCoverFiles = Set<String>()
        for provider in providers {
            guard let tracks = fetched[provider] else { continue }
            var entries: [DailyWidgetPayload.TrackEntry] = []
            for (offset, track) in tracks.enumerated() {
                // 完整日推全部导出；封面只存第一首（小组件主体用歌单封面），
                // 歌词只取前 10 首首句，控制 JSON 体积与导出耗时。
                let coverFile = offset == 0 ? await downloadCover(for: track, provider: provider, into: coversDir) : ""
                if !coverFile.isEmpty { usedCoverFiles.insert(coverFile) }
                let lyric = offset < 10 ? await firstLyricLine(for: track, provider: provider) : "" 
                entries.append(.init(id: track.id, name: track.name,
                                     artist: track.artistNames, coverFile: coverFile, lyric: lyric))
            }
            var playlistCoverFile = ""
            if let cover = playlistCovers[provider] {
                playlistCoverFile = await downloadCover(urlString: cover, fileName: "\(provider.rawValue)-daily-playlist-\(today).jpg", into: coversDir)
            }
            if playlistCoverFile.isEmpty { playlistCoverFile = entries.first?.coverFile ?? "" }
            if !playlistCoverFile.isEmpty { usedCoverFiles.insert(playlistCoverFile) }
            platforms.append(.init(id: provider.rawValue, name: provider.name,
                                   playlistCoverFile: playlistCoverFile, tracks: entries))
        }

        let payload = DailyWidgetPayload(date: today, platforms: platforms)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: container.appendingPathComponent(DailyWidgetShared.jsonFileName),
                           options: .atomic)
        } catch {
            RunLog.warning(.app, "小组件导出写 JSON 失败：\(RunLog.describe(error))")
            return
        }

        // 清掉不再引用的旧封面，避免共享容器只涨不缩。
        if let existing = try? FileManager.default.contentsOfDirectory(atPath: coversDir.path) {
            for name in existing where !usedCoverFiles.contains(name) {
                try? FileManager.default.removeItem(at: coversDir.appendingPathComponent(name))
            }
        }

        lastExportKey = key
        DailyWidgetShared.reloadWidget()
        RunLog.info(.app, "小组件日推已导出：\(platforms.count) 个平台，\(today)")
    }

    private func firstLyricLine(for track: Track, provider: MusicProvider) async -> String {
        let response = try? await MusicProviderContext.scope(provider) {
            try await MusicLibrary.lyric(id: track.id)
        }
        guard let text = response?.lrc?.lyric ?? response?.yrc?.lyric else { return "" }
        for raw in text.split(separator: "\n") {
            var line = String(raw)
            while let close = line.firstIndex(of: "]"), line.hasPrefix("[") {
                line = String(line[line.index(after: close)...])
            }
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty, !line.contains("作词"), !line.contains("作曲") { return line }
        }
        return ""
    }

    /// 下载小图封面（160px）存进共享容器，返回文件名；失败返回空字符串。
    private func downloadCover(for track: Track, provider: MusicProvider, into directory: URL) async -> String {
        guard let picUrl = track.album.picUrl, !picUrl.isEmpty else { return "" }
        return await downloadCover(urlString: picUrl, fileName: "\(provider.rawValue)-\(track.id).jpg", into: directory)
    }

    private func downloadCover(urlString: String, fileName: String, into directory: URL) async -> String {
        guard let url = urlString.resizedImageURL(320) ?? URL(string: urlString) else { return "" }
        let destination = directory.appendingPathComponent(fileName)
        // 同一首歌同一天重复导出时不重复下载。
        if FileManager.default.fileExists(atPath: destination.path) { return fileName }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              !data.isEmpty,
              (try? data.write(to: destination, options: .atomic)) != nil else { return "" }
        return fileName
    }
}

#endif
