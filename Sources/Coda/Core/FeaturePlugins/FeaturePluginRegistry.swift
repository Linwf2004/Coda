import Combine
import Foundation

/// Identifiers for the optional feature modules ("功能插件") ported from the
/// 91vrvd enhanced fork. Each one is off by default: turning it on in
/// 设置 → 功能插件 shows its interface and starts its behavior, turning it
/// off hides every entry point and stops its background work, leaving the
/// official app exactly as it was. See docs/feature-plugins.md.
enum FeaturePluginID: String, CaseIterable, Identifiable {
    case aiAccompaniment

    var id: String { rawValue }

    var defaultsKey: String { "featurePlugin.\(rawValue).enabled" }
}

struct FeaturePluginDescriptor: Identifiable {
    let id: FeaturePluginID
    let title: String
    let detail: String
    let systemImage: String
}

/// The registry of feature plugins shipped in this build. Adding a feature
/// in a later batch is one descriptor here plus `FeaturePlugins.isEnabled`
/// checks at its entry points.
enum FeaturePluginRegistry {
    static let all: [FeaturePluginDescriptor] = [
        FeaturePluginDescriptor(
            id: .aiAccompaniment,
            title: "AI 本地伴奏",
            detail: "本地 AI 分轨生成伴奏，播放页可切换原唱 / 纯伴奏 / 纯人声 / 跟唱并调各轨音量。模型按需手动下载（约 233 MB），关闭时入口全部隐藏、不下载不加载模型、不跑分轨；已下载模型与分轨缓存保留。",
            systemImage: "waveform.and.mic"
        ),
    ]
}

/// Persisted on/off state for the feature plugins. Views observe `shared`
/// so toggling a switch shows or hides entry points immediately, without a
/// restart; non-view code reads `FeaturePlugins.isEnabled(_:)`.
@MainActor
final class FeaturePlugins: ObservableObject {
    static let shared = FeaturePlugins()

    @Published private(set) var enabledIDs: Set<FeaturePluginID>

    private init() {
        enabledIDs = Set(FeaturePluginID.allCases.filter {
            UserDefaults.standard.bool(forKey: $0.defaultsKey)
        })
    }

    func isEnabled(_ id: FeaturePluginID) -> Bool {
        enabledIDs.contains(id)
    }

    func setEnabled(_ enabled: Bool, for id: FeaturePluginID) {
        UserDefaults.standard.set(enabled, forKey: id.defaultsKey)
        if enabled {
            enabledIDs.insert(id)
        } else {
            enabledIDs.remove(id)
            // Switching a feature off also stops whatever it is doing.
            switch id {
            case .aiAccompaniment:
                AccompanimentCoordinator.shared.handlePluginDisabled()
            }
        }
    }

    /// Synchronous check for code outside the view tree (player, stores).
    /// Reads the same defaults key the switch writes, so it is always in
    /// step with the settings page.
    nonisolated static func isEnabled(_ id: FeaturePluginID) -> Bool {
        UserDefaults.standard.bool(forKey: id.defaultsKey)
    }
}
