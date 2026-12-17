import SwiftUI
import UniformTypeIdentifiers

/// Model management for the AI 本地伴奏 injected plugin, ported from
/// 91vrvd/Coda. Only reachable while the plugin is on; downloading a model
/// is always a manual tap here, never automatic.
struct StemModelsManagementPage: View {
    @ObservedObject private var manager = StemModelManager.shared
    @State private var showFileImporter = false
    @State private var importError: String?

    var body: some View {
        Form {
            Section("开源 CoreML 分轨模型") {
                ForEach(manager.allModels) { model in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(model.name)
                                        .font(.headline)
                                    Text(model.formattedSize)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                }
                                Text("\(model.version) · \(model.license)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("适用设备：\(model.deviceGuidance)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(model.performanceNote)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("支持音轨：\(model.stemNames.joined(separator: " / "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        modelActionBar(for: model)
                    }
                    .padding(.vertical, 4)
                }

                Button {
                    showFileImporter = true
                } label: {
                    Label("导入本地 CoreML 模型（.mlpackage / .mlmodelc）", systemImage: "square.and.arrow.down")
                }

                if let importError {
                    Text(importError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("分轨缓存管理") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已缓存的伴奏与分轨音频")
                        Text("已缓存 \(manager.stemCacheCount) 首，同一首歌分轨后自动复用，无需重复计算")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: manager.stemCacheBytes, countStyle: .file))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button(role: .destructive) {
                    manager.clearStemCache()
                } label: {
                    Label("清空分轨缓存", systemImage: "trash")
                }
                .disabled(manager.stemCacheBytes == 0)
            }
        }
        .navigationTitle("本地 AI 分轨模型")
        .onAppear { manager.refreshStates() }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.folder, .item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    do {
                        _ = try await manager.importLocalModel(from: url)
                        importError = nil
                    } catch {
                        importError = error.localizedDescription
                    }
                }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func modelActionBar(for model: StemModelDescriptor) -> some View {
        let state = manager.states[model.id] ?? .notInstalled
        switch state {
        case .notInstalled:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("来源：镜像 hf-mirror.com 优先，失败自动切官方")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button((manager.unfinishedBytes[model.id] ?? 0) > 0 ? "继续下载" : "下载模型") {
                        manager.startDownload(for: model)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.accentColor)
                    .controlSize(.small)
                }
                unfinishedRow(for: model)
            }

        case .downloading(let progress, let downloaded, let total, let speed, let sourceLabel):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("正在下载 \(ByteCountFormatter.string(fromByteCount: downloaded, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        .font(.caption.monospacedDigit())
                    Spacer()
                    Button("取消") {
                        manager.cancelDownload(for: model.id)
                    }
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                }
                ProgressView(value: progress)
                    .tint(Color.accentColor)
                Text(downloadStatusLine(speed: speed, downloaded: downloaded,
                                        total: total, sourceLabel: sourceLabel))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

        case .compiling:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在为本机芯片编译优化 CoreML 模型…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .installed:
            HStack {
                Label(manager.selectedModelID == model.id ? "当前使用 · 可离线分轨" : "已下载 · 可离线分轨",
                      systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                Spacer()
                if manager.selectedModelID != model.id {
                    Button("设为默认") {
                        manager.selectedModelID = model.id
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("删除模型", role: .destructive) {
                    manager.deleteModel(model.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                HStack {
                    Button((manager.unfinishedBytes[model.id] ?? 0) > 0 ? "继续下载" : "重新下载") {
                        manager.startDownload(for: model)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                }
                unfinishedRow(for: model)
            }
        }
    }

    @ViewBuilder
    private func unfinishedRow(for model: StemModelDescriptor) -> some View {
        if let unfinished = manager.unfinishedBytes[model.id], unfinished > 0 {
            HStack {
                Text("已保留未完成下载 \(ByteCountFormatter.string(fromByteCount: unfinished, countStyle: .file))，继续下载将断点续传")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清除未完成下载", role: .destructive) {
                    manager.clearUnfinishedDownloads(for: model.id)
                }
                .font(.caption)
                .buttonStyle(.plain)
            }
        }
    }

    private func downloadStatusLine(speed: Double, downloaded: Int64,
                                    total: Int64, sourceLabel: String) -> String {
        guard speed > 0 else { return "\(sourceLabel) · 连接中…" }
        let speedText = ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file)
        let remaining = max(0, total - downloaded)
        let etaSeconds = Int(Double(remaining) / speed)
        let etaText: String
        if etaSeconds >= 3600 {
            etaText = "约 \(etaSeconds / 3600) 小时 \((etaSeconds % 3600) / 60) 分"
        } else if etaSeconds >= 60 {
            etaText = "约 \(etaSeconds / 60) 分 \(etaSeconds % 60) 秒"
        } else {
            etaText = "约 \(etaSeconds) 秒"
        }
        return "\(sourceLabel) · \(speedText)/s · 剩余\(etaText)"
    }
}
