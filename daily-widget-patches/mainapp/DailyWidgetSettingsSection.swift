import SwiftUI

// 每日推荐小组件：设置页。
//
// 放置路径：Sources/Coda/Features/Widget/DailyWidgetSettingsSection.swift
// 接入点见 PATCHES.md（SettingsView.swift 三处小改：SettingsPage 加
// .dailyWidget、根列表加一行、SettingsPageView 加一个 case）。
//
// 设置全部存 App Group UserDefaults（suite group.wow.caicai.coda），
// 键名见 DailyWidgetShared.Key；改完立刻 reload 小组件时间线。
// 注意：entitlement 没加上时 suite 为 nil，设置写不进去、界面仍可操作，
// 这是预期降级（与导出器一致），流水线补上 app group 后自动生效。

#if os(iOS)

/// 设置二级页。SettingsPageForm 是 SettingsView.swift 里的 private 类型，
/// 这里用同样的 pageFormStyle()/pageFormRows()（internal，PageFormStyle.swift）
/// 复刻它的外观，不改动原文件可见性。
struct DailyWidgetSettingsPage: View {
    var body: some View {
        Form {
            Group { DailyWidgetSettingsSection() }
                .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        .navigationTitle("小组件")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DailyWidgetSettingsSection: View {
    /// 已登录平台列表随账号变化刷新（AggregateMode 是 ObservableObject）。
    @ObservedObject private var aggregate = AggregateMode.shared

    @State private var defaultProvider: String =
        DailyWidgetShared.defaults?.string(forKey: DailyWidgetShared.Key.defaultProvider) ?? ""
    @State private var hiddenProviders: Set<String> =
        Set(DailyWidgetShared.defaults?.stringArray(forKey: DailyWidgetShared.Key.hiddenProviders) ?? [])
    @State private var layout: String =
        DailyWidgetShared.defaults?.string(forKey: DailyWidgetShared.Key.layout) ?? "player"
    @State private var tapAction: String =
        DailyWidgetShared.defaults?.string(forKey: DailyWidgetShared.Key.tapAction) ?? "play"

    /// 与导出器同一口径、完全动态：已安装插件注册 ∩ 已登录 ∩ 已启用，
    /// 再按 recommendations 能力（dailySongs/recommendedSongs）过滤；
    /// 不硬编码平台，开关按实际安装生成，显示名用插件注册的 provider.name。
    private var providers: [MusicProvider] {
        aggregate.providers.filter { $0.supports(.dailySongs) || $0.supports(.recommendedSongs) }
    }

    var body: some View {
        Section {
            Picker("默认平台", selection: $defaultProvider) {
                Text("自动").tag("")
                ForEach(providers) { provider in
                    Text(provider.name).tag(provider.rawValue)
                }
            }
            .onChange(of: defaultProvider) { value in
                save(value, forKey: DailyWidgetShared.Key.defaultProvider)
            }
        } header: {
            Text("每日推荐小组件")
        } footer: {
            Text("小组件默认显示该平台的每日推荐；选「自动」时显示第一个已登录平台。")
        }

        Section {
            if providers.isEmpty {
                Text("暂无已登录且支持每日推荐的平台")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(providers) { provider in
                    Toggle(provider.name, isOn: shownBinding(for: provider))
                }
            }
        } header: {
            Text("显示平台")
        } footer: {
            Text("关闭的平台不会出现在小组件的平台切换里。")
        }

        Section {
            Picker("中号布局", selection: $layout) {
                Text("播放器").tag("player")
                Text("列表 · 3 首").tag("list3")
                Text("列表 · 4 首").tag("list4")
                Text("列表 · 5 首").tag("list5")
                Text("封面格").tag("grid")
            }
            .onChange(of: layout) { value in
                save(value, forKey: DailyWidgetShared.Key.layout)
            }
            Picker("点歌行为", selection: $tapAction) {
                Text("直接播放").tag("play")
                Text("只打开日推页").tag("open")
            }
            .onChange(of: tapAction) { value in
                save(value, forKey: DailyWidgetShared.Key.tapAction)
            }
        } footer: {
            Text("修改后小组件会立即刷新；每日推荐内容在打开 App 时更新。")
        }
    }

    private func shownBinding(for provider: MusicProvider) -> Binding<Bool> {
        Binding(
            get: { !hiddenProviders.contains(provider.rawValue) },
            set: { shown in
                if shown { hiddenProviders.remove(provider.rawValue) }
                else { hiddenProviders.insert(provider.rawValue) }
                DailyWidgetShared.defaults?.set(
                    Array(hiddenProviders).sorted(),
                    forKey: DailyWidgetShared.Key.hiddenProviders)
                DailyWidgetShared.reloadWidget()
            })
    }

    private func save(_ value: String, forKey key: String) {
        DailyWidgetShared.defaults?.set(value, forKey: key)
        DailyWidgetShared.reloadWidget()
    }
}

#endif
