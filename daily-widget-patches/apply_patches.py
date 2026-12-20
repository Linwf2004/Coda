#!/usr/bin/env python3
"""Apply daily-widget patches. Usage: apply_patches.py <zhay-src> <codatweak-src> <patch-dir>"""
import pathlib, re, shutil, sys

zhay, tweak, patches = map(pathlib.Path, sys.argv[1:4])

def edit(path, pairs):
    s = path.read_text()
    for old, new in pairs:
        assert old in s, f"anchor not found in {path}: {old[:80]!r}"
        s = s.replace(old, new, 1)
    path.write_text(s)
    print("patched", path)

# --- main app: new files ---
dest = zhay / "Sources/Coda/Features/Widget"
dest.mkdir(parents=True, exist_ok=True)
for f in ["WidgetDailyExporter.swift", "DailyWidgetSettingsSection.swift", "DailyWidgetDeepLink.swift", "DailyWidgetCommand.swift"]:
    shutil.copy(patches / "mainapp" / f, dest / f)
    print("copied", f)

# iCloud folder picker fix: single-selection folder picker is unresponsive
# on re-signed installs (tap navigates, Open does nothing), and multiple
# selection with [.folder] alone has nothing checkable. Allow items too:
# user checks any file inside the sync folder (or the folder itself) and
# taps Open; a picked file connects its parent directory. Plus on-screen
# diagnostic of the last pick/connect result for screenshots.
edit(zhay / "Sources/Coda/Features/Sync/SyncSettingsSection.swift", [
    ("    @State private var connectionError: String?",
     "    @State private var connectionError: String?\n    @State private var lastPickDiagnostic: String?\n    @State private var showFolderImporter = false\n    @State private var pendingEnable = false\n    @State private var showPickGuide = false"),
    # Toggle: stay visually on while the picker/connect runs; only bounce
    # back with an explanation if the user cancels or it fails. Previously
    # the toggle bound straight to sync.enabled, which only flips after a
    # folder connects, so tapping it looked like it refused to open.
    ("""                Toggle("同步", isOn: Binding(
                    get: { sync.enabled },
                    set: { enabled in
                        Task {
                            connectionError = nil
                            if enabled {
                                do { if try await !sync.enable() { pickDirectory() } }
                                catch is CancellationError { return }
                                catch { connectionError = error.localizedDescription }
                            } else { await sync.disable() }
                        }
                    }
                ))""",
     """                Toggle("同步", isOn: Binding(
                    get: { sync.enabled || pendingEnable },
                    set: { enabled in
                        if enabled {
                            pendingEnable = true
                            lastPickDiagnostic = "正在打开同步：如弹出选择器，点 Coda 文件夹进入，再点右上角「打开」；选上后开关自动打开"
                            Task {
                                connectionError = nil
                                do {
                                    if try await sync.enable() {
                                        pendingEnable = false
                                        lastPickDiagnostic = "已连接同步文件夹"
                                    } else { pickDirectory() }
                                }
                                catch is CancellationError { pendingEnable = false }
                                catch {
                                    pendingEnable = false
                                    connectionError = error.localizedDescription
                                    lastPickDiagnostic = "打开同步失败：\(error.localizedDescription)，请点「选择同步文件夹」重新选择"
                                }
                            }
                        } else {
                            pendingEnable = false
                            Task { await sync.disable() }
                        }
                    }
                ))"""),
    ("""            if let error = errorMessage {
                Text(error).font(Theme.Typography.caption).foregroundStyle(.red)
            }""",
     """            if let error = errorMessage {
                Text(error).font(Theme.Typography.caption).foregroundStyle(.red)
            }
            Text("选择方法：打开上方「同步」开关后先看弹窗说明。推荐勾选法：不要点文件夹名字进入，点 Coda 文件夹左边的圆圈勾上，再点右上角「打开/完成」。选上后开关自动打开，诊断行显示完整路径。")
                .font(Theme.Typography.caption).foregroundStyle(.secondary)
            if let lastPickDiagnostic {
                Text(lastPickDiagnostic).font(Theme.Typography.caption).foregroundStyle(.secondary)
            }
            Button("选择同步文件夹") { pendingEnable = true; showPickGuide = true }
                .confirmationDialog("选择同步文件夹", isPresented: $showPickGuide, titleVisibility: .visible) {
                    Button("勾选法（推荐）") { pickDirectoryMulti() }
                    Button("进入法（备用）") { pickDirectorySingle() }
                    Button("取消", role: .cancel) { pendingEnable = false }
                } message: {
                    Text("勾选法：选择器里找到 iCloud Drive 里的 Coda 文件夹，不要点名字进入，点它左边的圆圈勾上（出现对勾），再点右上角「打开/完成」。\\n进入法：点 Coda 文件夹进入里面，再点右上角「打开/完成」选当前文件夹。\\n选上后同步开关自动打开。")
                }"""),
    ("        fileImporter.present([.folder], allowsMultipleSelection: allowsMultipleSelection) { result in",
     "        lastPickDiagnostic = \"已打开选择器（勾选法）：不要点 Coda 文件夹名字进入，点它左边圆圈勾上，再点右上角「打开/完成」\"\n        fileImporter.present([.folder], asCopy: false, allowsMultipleSelection: allowsMultipleSelection) { result in"),
    ("""            case .success(let directories):
                guard let directory = directories.first else { return }""",
     """            case .success(let directories):
                lastPickDiagnostic = "选择回调：\(directories.map(\\.lastPathComponent).joined(separator: \", \"))"
                guard let picked = directories.first else { return }
                let isDirectory = (try? picked.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? picked.hasDirectoryPath
                let directory = isDirectory ? picked : picked.deletingLastPathComponent()
                if directory.path.contains("-Inbox/") || directory.path.contains("/tmp/") {
                    pendingEnable = false
                    lastPickDiagnostic = "选择拿到的是临时副本，已拒绝：\(directory.path)，同步开关未打开，请重新选择文件夹"
                    RunLog.error(.sync, "拒绝 Inbox 副本路径：\(directory.path)")
                    return
                }"""),
    ("                Task { await sync.connect(to: directory) }",
     """                lastPickDiagnostic = "正在连接：\(directory.lastPathComponent)"
                Task {
                    let connectTask = Task { await sync.connect(to: directory) }
                    Task {
                        try? await Task.sleep(for: .seconds(30))
                        if !sync.connected {
                            lastPickDiagnostic = "连接超时（30秒）：请确认文件夹在 iCloud Drive 且网络正常，诊断：\(sync.errorMessage ?? \"无错误信息\")"
                        }
                    }
                    await connectTask.value
                    pendingEnable = false
                    if sync.connected {
                        lastPickDiagnostic = "已连接同步文件夹，同步已打开：\(directory.path)"
                    } else if lastPickDiagnostic?.contains("超时") != true {
                        lastPickDiagnostic = "连接失败：\(sync.errorMessage ?? \"未知错误\")"
                    }
                }"""),
    ("    private func pickDirectory() {",
     """    private func pickDirectory() { showPickGuide = true }

    private func pickDirectorySingle() {
        lastPickDiagnostic = "已打开选择器（进入法）：点 Coda 文件夹进入里面，再点右上角「打开/完成」选当前文件夹"
        RunLog.info(.sync, "打开同步文件夹选择器 UIKit 单选（主选）")
        fileImporter.present([.folder], asCopy: false, allowsMultipleSelection: false) { result in
            RunLog.info(.sync, "单选选择器 completion")
            switch result {
            case .success(let urls):
                if let url = urls.first { handlePickedDirectory(url) }
                else { lastPickDiagnostic = "选择回调为空" }
            case .failure(let error):
                pendingEnable = false
                lastPickDiagnostic = "未选择文件夹，同步开关未打开。重新打开开关，按弹窗说明用勾选法：点 Coda 文件夹左边圆圈勾上，再点右上角「打开/完成」"
                RunLog.error(.sync, "单选选择器失败：\(error.localizedDescription)")
            }
        }
    }

    private func handlePickedDirectory(_ directory: URL) {
        if directory.path.contains("-Inbox/") || directory.path.contains("/tmp/") {
            pendingEnable = false
            lastPickDiagnostic = "选择拿到的是临时副本，已拒绝：\(directory.path)，同步开关未打开，请重新选择文件夹"
            RunLog.error(.sync, "拒绝 Inbox 副本路径：\(directory.path)")
            return
        }
        connectionError = nil
        lastPickDiagnostic = "正在连接：\\(directory.lastPathComponent)"
        RunLog.info(.sync, "同步文件夹已选：\\(directory.path)")
        Task {
            let connectTask = Task { await sync.connect(to: directory) }
            Task {
                try? await Task.sleep(for: .seconds(30))
                if !sync.connected {
                    lastPickDiagnostic = "连接超时（30秒）：\\(sync.errorMessage ?? \"无错误信息\")"
                    RunLog.error(.sync, "同步文件夹连接超时")
                }
            }
            await connectTask.value
            pendingEnable = false
            lastPickDiagnostic = sync.connected
                ? "已连接同步文件夹，同步已打开：\\(directory.path)"
                : "连接失败，同步开关未打开：\\(sync.errorMessage ?? \"未知错误\")"
            RunLog.info(.sync, lastPickDiagnostic ?? "")
        }
    }

    private func pickDirectoryMulti() {"""),
    ("""            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {""",
     """            case .failure(let error):
                pendingEnable = false
                lastPickDiagnostic = "未选择文件夹，同步开关未打开（\(error.localizedDescription)）"
                if (error as? CocoaError)?.code != .userCancelled {"""),
])

# SyncService: a stale bookmark (e.g. pointing at a picker Inbox copy that
# died) must not wedge the toggle: clear it and report "needs picker"
# instead of throwing, so tapping the toggle reopens the folder picker.
edit(zhay / "Sources/Coda/Core/Sync/SyncService.swift", [
    ("                // Sideloaded builds carry no iCloud entitlement, so the user picks a folder.\n                return false",
     "                // Sideloaded builds carry no iCloud entitlement, so the user picks a folder.\n                enabled = false\n                defaults.set(false, forKey: Keys.enabled)\n                return false"),
    ("""            if let bookmark = defaults.data(forKey: Keys.bookmark) {
                let refreshed = try await repository.restore(bookmark: bookmark, connectionID: activeConnectionID)
                guard connectionID == activeConnectionID else { throw CancellationError() }
                defaults.set(refreshed, forKey: Keys.bookmark)
            } else {""",
     """            if let bookmark = defaults.data(forKey: Keys.bookmark) {
                do {
                    let refreshed = try await repository.restore(bookmark: bookmark, connectionID: activeConnectionID)
                    guard connectionID == activeConnectionID else { throw CancellationError() }
                    defaults.set(refreshed, forKey: Keys.bookmark)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    defaults.removeObject(forKey: Keys.bookmark)
                    enabled = false
                    defaults.set(false, forKey: Keys.enabled)
                    RunLog.error(.sync, "旧同步文件夹授权已失效，已清除，请重新选择文件夹：\(error.localizedDescription)")
                    return false
                }
            } else {"""),
])

# SyncRepository: never connect to a picker Inbox copy (tmp), it dies on
# relaunch/cleanup and sync would write the copy, not the iCloud folder.
edit(zhay / "Sources/Coda/Core/Sync/SyncRepository.swift", [
    ("    func connect(to selectedURL: URL, connectionID: UUID) throws -> Data {\n        disconnect()",
     "    func connect(to selectedURL: URL, connectionID: UUID) throws -> Data {\n        if selectedURL.path.contains(\"-Inbox/\") || selectedURL.path.contains(\"/tmp/\") { throw SyncError.unavailable }\n        disconnect()"),
])

# FilePicker: cancellation must reach completion (diagnostic), and a
# watchdog dismisses a picker stuck spinning (iCloud loading) after 180s.
edit(zhay / "Sources/Coda/Features/Shared/FilePicker.swift", [
    ("            if let urls { self.finish(.success(urls)) } else { self.request = nil }",
     "            if let urls { self.finish(.success(urls)) } else { self.finish(.failure(CocoaError(.userCancelled))) }"),
    ("        presenter.present(picker, animated: true)",
     "        RunLog.info(.sync, \"UIKit 选择器 present：types=\\(request.allowedContentTypes) multi=\\(request.allowsMultipleSelection) asCopy=\\(request.asCopy)\")\n        presenter.present(picker, animated: true)"),
    ("        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {",
     "        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {\n            RunLog.info(.sync, \"UIKit 选择器回调：\\(urls.map(\\.path).joined(separator: \", \"))\")"),
    ("        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {",
     "        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {\n            RunLog.info(.sync, \"UIKit 选择器取消\")"),
    ("        pickerDelegate = delegate",
     """        pickerDelegate = delegate
        Task { @MainActor [weak picker] in
            try? await Task.sleep(for: .seconds(180))
            if let picker, picker.presentingViewController != nil, self.request != nil {
                picker.dismiss(animated: true)
                self.pickerDelegate = nil
                self.finish(.failure(CocoaError(.fileReadUnknown)))
            }
        }"""),
])

# IOSMainWindow triggers + deep link
edit(zhay / "Sources/Coda/Features/IOSMainWindow.swift", [
    ("""        .onChange(of: account.sessionRevision) { _ in
            homePath = []; explorePath = []; libraryPath = []; searchPath = []; iPadPath = []
        }""",
     """        .onChange(of: account.sessionRevision) { _ in
            homePath = []; explorePath = []; libraryPath = []; searchPath = []; iPadPath = []
            WidgetDailyExporter.shared.refresh()
        }"""),
    ("""            .task {
                await DownloadManager.shared.start()
                await account.bootstrap()""",
     """            .task {
                DailyWidgetCommand.startObserving()
                await DownloadManager.shared.start()
                await account.bootstrap()
                WidgetDailyExporter.shared.refreshIfNeeded()"""),
])

# scenePhase + onOpenURL: anchor on the .task block end is fragile; append
# modifiers after the task block via the autoCheckUpdates tail.
s = (zhay / "Sources/Coda/Features/IOSMainWindow.swift").read_text()
anchor = "                if settings.autoCheckUpdates {"
assert anchor in s
# insert after the closing of .task: find the first "\n            }\n" after anchor block
idx = s.index(anchor)
end = s.index("\n            }\n", idx) + len("\n            }\n")
inject = """            .onChange(of: scenePhase) { phase in
                if phase == .active { DailyWidgetCommand.handlePending(); WidgetDailyExporter.shared.refreshIfNeeded() }
            }
            .onOpenURL { url in
                Task { await DailyWidgetDeepLink.handle(url, openDestination: openDestination) }
            }
"""
s = s[:end] + inject + s[end:]
(zhay / "Sources/Coda/Features/IOSMainWindow.swift").write_text(s)
print("patched IOSMainWindow scenePhase/onOpenURL")

# Cold-start background launch: observe widget commands in didFinishLaunching,
# before any SwiftUI scene/task, so AudioPlaybackIntent background play works
# without opening the UI.
app_files = list(zhay.glob("Sources/**/CodaIOSApp.swift"))
assert app_files, "CodaIOSApp.swift not found"
edit(app_files[0], [
    ("        RunLog.recordLaunch()",
     "        RunLog.recordLaunch()\n        DailyWidgetCommand.startObserving()"),
])

# Settings entry
edit(zhay / "Sources/Coda/Features/Pages/SettingsView.swift", [
    ("    case sync\n", "    case sync\n    #if os(iOS)\n    case dailyWidget\n    #endif\n"),
    ("""                SettingsPageLink(page: .storage, title: "存储空间", systemImage: "internaldrive")
                SyncSettingsLink()""",
     """                SettingsPageLink(page: .storage, title: "存储空间", systemImage: "internaldrive")
                SyncSettingsLink()
                #if os(iOS)
                SettingsPageLink(page: .dailyWidget, title: "小组件", systemImage: "square.grid.2x2")
                #endif"""),
    ("        case .sync: SyncSettingsPage()\n",
     "        case .sync: SyncSettingsPage()\n        #if os(iOS)\n        case .dailyWidget: DailyWidgetSettingsPage()\n        #endif\n"),
])

# Info.plist URL scheme
info = list(zhay.glob("Sources/**/Info.plist"))
target = None
for p in info:
    if "iOS" in str(p):
        target = p
assert target, f"Info.plist not found: {info}"
s = target.read_text()
if "CFBundleURLTypes" not in s:
    assert "</dict>" in s
    s = s.rsplit("</dict>", 1)[0] + """    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>wow.caicai.coda.widget</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>coda-widget</string>
            </array>
        </dict>
    </array>
</dict>""" + s.rsplit("</dict>", 1)[1]
    target.write_text(s)
    print("patched", target)

# --- widget extension ---
shutil.copy(patches / "widget" / "CodaDailyWidget.swift", tweak / "widget" / "CodaDailyWidget.swift")
edit(tweak / "widget" / "CodaWidget.swift", [
    ("@main struct CodaWidgetBundle:WidgetBundle{var body:some Widget{CodaWidget()}}",
     "@main struct CodaWidgetBundle:WidgetBundle{\n var body:some Widget{\n  CodaWidget()\n  CodaDailyWidget()\n }\n}"),
])
pbx = tweak / "widget" / "CodaWidget.xcodeproj" / "project.pbxproj"
s = pbx.read_text()
s = s.replace('MARKETING_VERSION = "0.1.8-beta1";', 'MARKETING_VERSION = "0.1.702";')
s = s.replace("PRODUCT_BUNDLE_IDENTIFIER = wow.caicai.coda.widget;",
              "PRODUCT_BUNDLE_IDENTIFIER = com.iwrpu.bssh.widget;")
# four inserts, anchored on CodaWidget.swift lines
lines = s.split("\n")
out = []
for line in lines:
    out.append(line)
    if "AA0000000000000000000001 /* CodaWidget.swift in Sources */ = {isa = PBXBuildFile" in line:
        out.append("\t\tAA0000000000000000000017 /* CodaDailyWidget.swift in Sources */ = {isa = PBXBuildFile; fileRef = AA0000000000000000000018 /* CodaDailyWidget.swift */; };")
    elif "AA0000000000000000000002 /* CodaWidget.swift */ = {isa = PBXFileReference" in line:
        out.append("\t\tAA0000000000000000000018 /* CodaDailyWidget.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = CodaDailyWidget.swift; sourceTree = \"<group>\"; };")
    elif line.strip() == "AA0000000000000000000002 /* CodaWidget.swift */,":
        out.append("\t\t\t\tAA0000000000000000000018 /* CodaDailyWidget.swift */,")
    elif line.strip() == "AA0000000000000000000001 /* CodaWidget.swift in Sources */,":
        out.append("\t\t\t\tAA0000000000000000000017 /* CodaDailyWidget.swift in Sources */,")
s = "\n".join(out)
assert s.count("CodaDailyWidget.swift") >= 4, "pbxproj inserts failed"
assert "com.iwrpu.bssh.widget" in s and "0.1.702" in s
pbx.write_text(s)
print("patched pbxproj")
print("ALL PATCHES OK")
