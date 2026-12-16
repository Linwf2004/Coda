import SwiftUI

/// AI 本地伴奏双轨 page for the `aiAccompaniment` feature plugin, adapted
/// from the accompaniment tab of 91vrvd/Coda's AudioStudioSheet (local-AI
/// path only; online accompaniment matching is a later batch). Reached
/// from the now-playing more menu, which only shows the entry while the
/// plugin is on.
struct AccompanimentDualTrackView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var accompaniment = AccompanimentCoordinator.shared
    @ObservedObject private var stemModels = StemModelManager.shared
    @ObservedObject private var stemMixer = StemMixerPlayer.shared
    @EnvironmentObject private var player: PlayerService

    @State private var showModelManager = false

    private var sheetSurface: Color {
        colorScheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(red: 0.96, green: 0.96, blue: 0.98)
    }

    private var cardSurface: Color {
        colorScheme == .dark ? Color.white.opacity(0.075) : Color.white
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                    if let track = player.currentTrack {
                        trackCard(track)
                        separationCard(track)
                    } else {
                        Text("请先播放一首歌曲")
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 240)
                    }
                }
                .padding(Theme.Spacing.component)
            }
            .scrollContentBackground(.hidden)
            .background(sheetSurface.ignoresSafeArea())
            .navigationTitle("AI 本地伴奏双轨")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .preferredColorScheme(colorScheme)
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 520, idealHeight: 640)
        #endif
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
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 460)
            #endif
        }
        .task {
            if let track = player.currentTrack {
                await accompaniment.refreshCachedStems(for: track)
            }
        }
    }

    private func trackCard(_ track: Track) -> some View {
        card {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.name)
                    .font(Theme.Typography.cardTitle)
                    .lineLimit(1)
                Text(track.artistNames)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("本地 AI 分轨需要这首歌的本地音频：已缓存或已下载的歌曲可直接分轨，流式播放的歌曲会先把当前音源缓存下来再处理。")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
    }

    private func separationCard(_ track: Track) -> some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Spacing.control) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本地 AI 人声与乐器分轨")
                            .font(Theme.Typography.cardTitle)
                        Text("离线 CoreML 分轨，分离后支持原唱 / 纯伴奏 / 纯人声 / 跟唱与多轨音量")
                            .font(Theme.Typography.caption)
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
                    if let model = stemModels.activeInstalledModel {
                        HStack {
                            Label("已就绪：\(model.name)", systemImage: "checkmark.seal.fill")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.green)
                            Spacer()
                            Button("开始 AI 分轨") {
                                accompaniment.startLocalAISeparation(for: track)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .controlSize(.small)
                        }
                    } else {
                        Text("尚未下载本地 AI 模型。点「模型管理」按需下载开源 HTDemucs 模型（约 233 MB）或导入本地 CoreML 模型，下载不会自动开始。")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }

                case .running(let progress, let status):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(status)
                                .font(Theme.Typography.caption)
                            Spacer()
                            Text("\(Int(progress * 100))%")
                                .font(Theme.Typography.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button("取消") {
                                accompaniment.cancelLocalAISeparation()
                            }
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.accent)
                            .buttonStyle(.plain)
                        }
                        ProgressView(value: progress)
                            .tint(Theme.accent)
                    }

                case .ready:
                    readyContent(track)

                case .failed(let message):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.orange)
                        Button("重试分轨") {
                            accompaniment.startLocalAISeparation(for: track)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func readyContent(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            HStack {
                Label("本地 AI 分轨已缓存（离线可用）", systemImage: "sparkles")
                    .font(Theme.Typography.caption.weight(.medium))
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
                    .tint(Theme.accent)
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
                            .foregroundStyle(Theme.accent)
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
                    .tint(Theme.accent)

                    Text(formatClock(stemMixer.currentTime))
                        .font(Theme.Typography.caption.monospacedDigit())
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
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(Theme.Spacing.component)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: Theme.Radius.large))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.large)
                    .stroke(cardBorder, lineWidth: 0.75)
            )
    }

    private func sliderRow(title: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(Theme.Typography.secondary)
                Spacer()
                Text(valueText)
                    .font(Theme.Typography.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .tint(Theme.accent)
        }
    }

    private func formatClock(_ time: TimeInterval) -> String {
        guard time.isFinite, time >= 0 else { return "--:--" }
        let sec = Int(time)
        return String(format: "%d:%02d", sec / 60, sec % 60)
    }
}
