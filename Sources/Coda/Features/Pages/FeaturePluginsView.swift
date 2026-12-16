import SwiftUI

/// 设置 → 功能插件: one switch per optional feature module. A feature that
/// is off shows no interface anywhere in the app and does no background
/// work; flipping the switch takes effect immediately.
struct FeaturePluginsSettingsPage: View {
    @ObservedObject private var featurePlugins = FeaturePlugins.shared
    @ObservedObject private var stemModels = StemModelManager.shared

    var body: some View {
        Form {
            Group {
                Section {
                    ForEach(FeaturePluginRegistry.all) { descriptor in
                        Toggle(isOn: binding(for: descriptor.id)) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                                Label(descriptor.title, systemImage: descriptor.systemImage)
                                Text(descriptor.detail)
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel(descriptor.title)
                        .accessibilityHint(descriptor.detail)
                    }
                } header: {
                    Text("功能插件")
                } footer: {
                    Text("关闭的功能不会出现在界面里，也不会在后台运行；开启后立即生效，无需重启。")
                }

                if featurePlugins.isEnabled(.aiAccompaniment) {
                    Section("AI 本地伴奏") {
                        NavigationLink {
                            StemModelsManagementPage()
                        } label: {
                            HStack {
                                Label("本地 AI 分轨模型", systemImage: "cpu")
                                Spacer()
                                Text(stemModels.activeInstalledModel != nil ? "已就绪" : "未下载")
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(stemModels.activeInstalledModel != nil ? .green : .secondary)
                            }
                        }
                        Text("模型下载后，在播放页的「更多」菜单里打开「AI 本地伴奏双轨」，即可生成伴奏并切换原唱 / 纯伴奏 / 纯人声 / 跟唱。")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        .navigationTitle("功能插件")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func binding(for id: FeaturePluginID) -> Binding<Bool> {
        Binding(
            get: { featurePlugins.isEnabled(id) },
            set: { featurePlugins.setEnabled($0, for: id) }
        )
    }
}

/// Settings-root row for the feature plugins page, with how many are on.
struct FeaturePluginsSettingsLink: View {
    @ObservedObject private var featurePlugins = FeaturePlugins.shared

    var body: some View {
        SettingsPageLink(page: .featurePlugins, title: "功能插件", systemImage: "puzzlepiece.extension") {
            Text(featurePlugins.enabledIDs.isEmpty ? "全部关闭" : "已开启 \(featurePlugins.enabledIDs.count) 项")
        }
    }
}
