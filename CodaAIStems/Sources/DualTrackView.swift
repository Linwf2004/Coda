import SwiftUI
import UniformTypeIdentifiers

/// AI 本地伴奏双轨 page of the injected CodaAIStems plugin, adapted from
/// the accompaniment tab of 91vrvd/Coda's AudioStudioSheet (local-AI path
/// only). Reached from the floating 「伴奏」 button, which only exists
/// while the plugin is on. Current song comes from HostBridge
/// (MPNowPlayingInfoCenter), not from host source.
struct DualTrackView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var accompaniment = AccompanimentCoordinator.shared
    @ObservedObject private var stemModels = StemModelManager.shared
    @ObservedObject private var stemMixer = StemMixerPlayer.shared

    @State private var showModelManager = false
    @State private var showAudioImporter = false
    @State private var importError: String?
    @State private var track: NowPlayingTrack?

    private var sheetSurface: Color {
        colorScheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(red: 0.96, green: 0.96, blue: 0.98)
    }

    private var cardSurface: Color {
        colorScheme == .dark ? Color.white.opacity(0.075) : Color.white
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }

    private var localFileHint: String {
        if let result = accompaniment.matchResult {
            if result.resolvedURL != nil {
                return "已找到这首歌的本地音频（下载或完整缓存），可直接分轨。"
            }
            if !result.candidates.isEmpty {
                return "找到 \(result.candidates.count) 个时长接近的本地文件，无法确定是哪一首，请在下方点选（点选后开始分轨并记住，下次自动识别）。"
            }
            if let hint = result.encryptedHint {
                return hint
            }
            return "还没找到这首歌的完整本地文件。不用播完：点「下载当前歌曲并分轨」，插件会把整首歌下载下来再分轨；也可以手动选择音频文件。"
        }
        switch accompaniment.localFileAvailable {
        case .some(true):
            return "已找到这首歌的本地音频（下载或完整缓存），可直接分轨。"
        case .some(false):
            return "还没找到这首歌的本地音频文件。先在 Coda 里下载这首歌，或完整播放一遍让它缓存完整，再回来分轨。"
        case .none:
            return "本地 AI 分轨需要这首歌的本地音频：已下载或已完整缓存的歌曲可直接分轨。"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let track {
                        trackCard(track)
                        separationCard(track)
                    } else {
                        Text("请先播放一首歌曲")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 240)
                    }
                }
                .padding(16)
            }
            .scrollContentBackground(.hidden)
            .background(sheetSurface.ignoresSafeArea())
            .navigationTitle("AI 本地伴奏双轨")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .preferredColorScheme(colorScheme)
        .sheet(isPresented: $showModelManager) {
            NavigationStack {
                StemModelsManagementPage()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showModelManager = false }
                        }
                    }
            }
            .preferredColorScheme(colorScheme)
        }
        .fileImporter(
            isPresented: $showAudioImporter,
            allowedContentTypes: [.audio, .item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                importError = nil
                accompaniment.useManualFile(url)
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
        .task {
            track = HostBridge.nowPlaying()
            await accompaniment.refreshForCurrentTrack()
        }
    }

    private func trackCard(_ track: NowPlayingTrack) -> some View {
        card {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(localFileHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
    }

    private func separationCard(_ track: NowPlayingTrack) -> some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本地 AI 人声与乐器分轨")
                            .font(.headline)
                        Text("离线 CoreML 分轨，分离后支持原唱 / 纯伴奏 / 纯人声 / 跟唱与多轨音量")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("模型管理") {
                        showModelManager = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                switch accompaniment.separationPhase {
                case .idle:
                    if SeparationSettings.method != .local {
                        HStack {
                            Label("在线分轨：\(SeparationSettings.method.label)",
                                  systemImage: "cloud")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if accompaniment.matchResult?.resolvedURL != nil {
                                Button("开始在线分轨") {
                                    accompaniment.startLocalAISeparation()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.accentColor)
                                .controlSize(.small)
                            } else {
                                Button("下载当前歌曲并分轨") {
                                    accompaniment.startDownloadCurrentSongAndSeparate()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.accentColor)
                                .controlSize(.small)
                            }
                        }
                    } else if let model = stemModels.activeInstalledModel {
                        HStack {
                            Label("已就绪：\(model.name)", systemImage: "checkmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                            Spacer()
                            if accompaniment.matchResult?.resolvedURL != nil {
                                Button("开始 AI 分轨") {
                                    accompaniment.startLocalAISeparation()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.accentColor)
                                .controlSize(.small)
                            } else {
                                Button("下载当前歌曲并分轨") {
                                    accompaniment.startDownloadCurrentSongAndSeparate()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.accentColor)
                                .controlSize(.small)
                            }
                        }
                    } else {
                        Text("尚未下载本地 AI 模型。点「模型管理」按需下载开源 HTDemucs 模型（约 233 MB）或导入本地 CoreML 模型，下载不会自动开始。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                case .running(let progress, let status):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(status)
                                .font(.caption)
                            Spacer()
                            Text("\(Int(progress * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button("取消") {
                                accompaniment.cancelLocalAISeparation()
                            }
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .buttonStyle(.plain)
                        }
                        ProgressView(value: progress)
                            .tint(Color.accentColor)
                    }

                case .ready:
                    readyContent(track)

                case .failed(let message):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.orange)
                        HStack(spacing: 10) {
                            Button("重试分轨") {
                                accompaniment.startLocalAISeparation()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            if SeparationSettings.method != .local {
                                Button("切本地重试") {
                                    accompaniment.retryWithLocalSeparation()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }

                matchAssistContent(track)
            }
        }
    }

    /// Candidate picker + scan diagnostics + manual file fallback, shown
    /// whenever the current song has no resolved local file (and the
    /// manual entry stays available even when one is resolved, in case
    /// the match picked the wrong version).
    @ViewBuilder
    private func matchAssistContent(_ track: NowPlayingTrack) -> some View {
        let result = accompaniment.matchResult
        let unresolved = result?.resolvedURL == nil
        if case .running = accompaniment.separationPhase {
            EmptyView()
        } else if case .ready = accompaniment.separationPhase {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if unresolved, let candidates = result?.candidates, !candidates.isEmpty {
                    Text("候选文件（点选后开始分轨）")
                        .font(.caption.weight(.semibold))
                    ForEach(candidates) { candidate in
                        Button {
                            accompaniment.chooseCandidate(candidate)
                        } label: {
                            candidateRow(candidate, track: track)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if unresolved, let result {
                    diagnosticsView(track: track, result: result)
                }

                if unresolved {
                    Button {
                        accompaniment.startDownloadCurrentSongAndSeparate()
                    } label: {
                        Label("下载当前歌曲并分轨（不用播完）", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.accentColor)
                    .controlSize(.small)
                    if accompaniment.capturedStreamCount == 0 {
                        Text("还没捕获到当前歌曲的流地址：切歌或重播本首后再点下载。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        showAudioImporter = true
                    } label: {
                        Label("手动选择音频文件", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if unresolved {
                        Button {
                            Task { await accompaniment.refreshForCurrentTrack() }
                        } label: {
                            Label("重新扫描", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if let importError {
                    Text(importError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func candidateRow(_ candidate: LocalAudioCandidate,
                              track: NowPlayingTrack) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(candidate.formatLabel)
                    .font(.caption.weight(.semibold))
                Text(ByteCountFormatter.string(fromByteCount: candidate.byteCount, countStyle: .file))
                    .font(.caption.monospacedDigit())
                Text(formatClock(candidate.duration))
                    .font(.caption.monospacedDigit())
                Text(candidate.sourceLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let tagTitle = candidate.tagTitle {
                Text([tagTitle, candidate.tagArtist, candidate.tagAlbum]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let cachedAt = candidate.cachedAt {
                Text("缓存于 \(cachedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }

    private func diagnosticsView(track: NowPlayingTrack,
                                 result: LocalMatchResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("匹配诊断（截图反馈时带上这块）")
                .font(.caption.weight(.semibold))
            Text("当前歌曲：\(track.title) · \(track.artist) · \(formatClock(track.duration))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("已捕获流地址：\(accompaniment.capturedStreamCount) 条")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            ForEach(result.diagnostics.summaryLines, id: \.self) { line in
                Text(line)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func readyContent(_ track: NowPlayingTrack) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本地 AI 分轨已缓存（离线可用）", systemImage: "sparkles")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                Spacer()
                if stemMixer.isLoaded {
                    Button("切回主播放") {
                        accompaniment.stopSeparatedStemsAndReturnToMainPlayer()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button("进入双轨播放") {
                        accompaniment.activateSeparatedStemsPlayback(mode: .accompaniment)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.accentColor)
                    .controlSize(.small)
                }
            }

            if stemMixer.isLoaded {
                Picker("听歌模式", selection: $stemMixer.mode) {
                    ForEach(StemListeningMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 12) {
                    Button {
                        stemMixer.togglePlayPause()
                    } label: {
                        Image(systemName: stemMixer.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Slider(
                        value: Binding(
                            get: { stemMixer.currentTime },
                            set: { stemMixer.seek(to: $0) }
                        ),
                        in: 0...max(stemMixer.duration, 1)
                    )
                    .tint(Color.accentColor)

                    Text(formatClock(stemMixer.currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                sliderRow(title: "人声轨", valueText: "\(Int(stemMixer.vocalsVolume * 100))%",
                          value: Binding(get: { Double(stemMixer.vocalsVolume) }, set: { stemMixer.vocalsVolume = Float($0) }),
                          range: 0...1.2)
                if stemMixer.hasFourStems {
                    sliderRow(title: "鼓组轨", valueText: "\(Int(stemMixer.drumsVolume * 100))%",
                              value: Binding(get: { Double(stemMixer.drumsVolume) }, set: { stemMixer.drumsVolume = Float($0) }),
                              range: 0...1.2)
                    sliderRow(title: "贝斯轨", valueText: "\(Int(stemMixer.bassVolume * 100))%",
                              value: Binding(get: { Double(stemMixer.bassVolume) }, set: { stemMixer.bassVolume = Float($0) }),
                              range: 0...1.2)
                    sliderRow(title: "其他乐器", valueText: "\(Int(stemMixer.otherVolume * 100))%",
                              value: Binding(get: { Double(stemMixer.otherVolume) }, set: { stemMixer.otherVolume = Float($0) }),
                              range: 0...1.2)
                } else {
                    sliderRow(title: "伴奏轨", valueText: "\(Int(stemMixer.accompanimentVolume * 100))%",
                              value: Binding(get: { Double(stemMixer.accompanimentVolume) }, set: { stemMixer.accompanimentVolume = Float($0) }),
                              range: 0...1.2)
                }

                Text("双轨播放期间主播放器暂停；「切回主播放」会把进度同步回主播放器。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(cardBorder, lineWidth: 0.75)
            )
    }

    private func sliderRow(title: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(valueText)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .tint(Color.accentColor)
        }
    }

    private func formatClock(_ time: TimeInterval) -> String {
        guard time.isFinite, time >= 0 else { return "--:--" }
        let sec = Int(time)
        return String(format: "%d:%02d", sec / 60, sec % 60)
    }
}
