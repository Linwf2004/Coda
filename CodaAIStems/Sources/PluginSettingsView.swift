import SwiftUI

/// Plugin settings: the master switch, model management (only while the
/// plugin is on), and usage notes. Reached by three-finger long press or
/// long-pressing the floating button.
struct PluginSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var controller = PluginController.shared
    @State private var method: SeparationMethod = SeparationSettings.method
    @State private var replicateModel = SeparationSettings.replicateModel
    @State private var replicateToken = ""
    @State private var hfSpace = SeparationSettings.huggingFaceSpace
    @State private var hfToken = ""
    @State private var customURL = SeparationSettings.customAPIURL
    @State private var customModel = SeparationSettings.customModel
    @State private var customKey = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { controller.isEnabled },
                        set: { controller.setEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("AI 本地伴奏双轨")
                            Text("开启后显示「伴奏」悬浮按钮；关闭后全部界面隐藏，不下载/不加载模型、不跑分轨")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("插件开关")
                } footer: {
                    Text("开关保存在 Documents/CodaPlugins.plist（键 AIStemsEnabled），与插件收纳共用同一文件。")
                }

                if controller.isEnabled {
                    Section {
                        Picker("分轨方式", selection: $method) {
                            ForEach(SeparationMethod.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        .onChange(of: method) { _, value in
                            SeparationSettings.method = value
                        }
                        switch method {
                        case .local:
                            Text("本地 CoreML 分轨，不上传歌曲。需要先下载本地模型（约 233 MB）。")
                                .font(.caption).foregroundStyle(.secondary)
                        case .replicate:
                            TextField("模型（默认 ryan5453/demucs）", text: $replicateModel)
                                .autocorrectionDisabled()
                                .onChange(of: replicateModel) { _, value in
                                    SeparationSettings.replicateModel = value
                                }
                            SecureField(SeparationSettings.replicateToken == nil
                                        ? "Replicate API token" : "Replicate API token（已保存，输入可覆盖）",
                                        text: $replicateToken)
                                .onChange(of: replicateToken) { _, value in
                                    if !value.isEmpty {
                                        SeparationSettings.replicateToken = value
                                    }
                                }
                            Text("整首歌曲上传到 Replicate 分轨，按计算秒数计费，一首歌预计约 0.03–0.08 美元（以模型页现价为准）。Token 存 Keychain。")
                                .font(.caption).foregroundStyle(.secondary)
                        case .huggingFace:
                            TextField("Space 地址（owner/name 或完整 URL）", text: $hfSpace)
                                .autocorrectionDisabled()
                                .onChange(of: hfSpace) { _, value in
                                    SeparationSettings.huggingFaceSpace = value
                                }
                            SecureField(SeparationSettings.huggingFaceToken == nil
                                        ? "HF token（可选）" : "HF token（已保存，输入可覆盖）",
                                        text: $hfToken)
                                .onChange(of: hfToken) { _, value in
                                    if !value.isEmpty {
                                        SeparationSettings.huggingFaceToken = value
                                    }
                                }
                            Text("免费社区 Space，无需 token 也可试；服务会休眠/排队/变更，不稳定，失败可换 Space 地址或切本地。整首歌曲会上传到该 Space。")
                                .font(.caption).foregroundStyle(.secondary)
                        case .custom:
                            TextField("API 地址（https://…）", text: $customURL)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .onChange(of: customURL) { _, value in
                                    SeparationSettings.customAPIURL = value
                                }
                            TextField("模型名", text: $customModel)
                                .autocorrectionDisabled()
                                .onChange(of: customModel) { _, value in
                                    SeparationSettings.customModel = value
                                }
                            SecureField(SeparationSettings.customAPIKey == nil
                                        ? "API Key" : "API Key（已保存，输入可覆盖）",
                                        text: $customKey)
                                .onChange(of: customKey) { _, value in
                                    if !value.isEmpty {
                                        SeparationSettings.customAPIKey = value
                                    }
                                }
                            Text("协议：POST multipart（file=音频，model=模型名，Authorization: Bearer Key），返回 vocals_url/accompaniment_url 或 task_id+status_url 轮询。详见 README。Key 存 Keychain。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("分轨方式")
                    } footer: {
                        Text("在线方式只在点分轨时上传整首歌曲；开关关闭时不上传、不轮询。")
                    }

                    Section("模型") {
                        NavigationLink {
                            StemModelsManagementPage()
                        } label: {
                            Label("本地 AI 分轨模型管理", systemImage: "cpu")
                        }
                    }
                } else {
                    Section("模型") {
                        Text("插件关闭时模型管理不可用，也不会下载或加载任何模型。已下载的模型与分轨缓存保留，重新开启即可继续使用。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("使用方法") {
                    Label("点「伴奏」悬浮按钮打开双轨页；长按悬浮按钮或三指长按任意界面打开本设置页；悬浮按钮可拖动", systemImage: "hand.tap")
                        .font(.caption)
                    Label("先在 Coda 里播放一首歌，再进双轨页生成伴奏。分轨需要本地音频：已下载或已完整缓存的歌曲可直接分轨；匹配不到本地文件时会提示先下载或完整播放缓存", systemImage: "music.note.list")
                        .font(.caption)
                    Label("双轨播放期间主播放器暂停；切回主播放会同步进度。切歌会自动停掉上一首的双轨", systemImage: "arrow.left.arrow.right")
                        .font(.caption)
                }

                Section("关于") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("1.0.2").foregroundStyle(.secondary)
                    }
                    Text("分轨引擎与双轨播放移植自 91vrvd/Coda 增强版（AGPL-3.0）；HTDemucs 模型为 Meta 开源（MIT），CoreML 转换来自 huggingface.co/dexxdean/htdemucs-coreml。模型按需手动下载，插件不预置任何模型。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("AI 本地伴奏插件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
