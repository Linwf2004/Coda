import Foundation

/// Captures the current song's remote stream URL so the plugin can
/// download the whole song itself on user tap — no need to play it
/// through for the host cache to complete, and no dependence on the
/// host cache at all.
///
/// Capture points (installed by Bootstrap.m via ObjC swizzling, before
/// any playback): `AVURLAsset initWithURL:options:` (the host builds
/// the playing asset from the remote URL, including any HTTP header
/// fields option) and `NSURLSession dataTaskWithRequest:` variants for
/// Range requests (the host's caching loader fetching audio bytes).
///
/// Privacy/scope: records live only in memory (never written to disk,
/// never sent anywhere), only the most recent few audio URLs are kept,
/// and nothing is recorded while the plugin switch is off. Turning the
/// switch off clears the records.
final class StreamURLCapture: @unchecked Sendable {
    static let shared = StreamURLCapture()

    struct Record {
        let url: URL
        let headers: [String: String]
        let capturedAt: Date
        /// 0 = AVURLAsset (actually playing), 1 = Range data task.
        let sourcePriority: Int
    }

    private let lock = NSLock()
    private var records: [Record] = []
    private let maxRecords = 8

    private init() {}

    func record(url: URL, headers: [String: String], sourcePriority: Int) {
        guard PluginPrefs.isEnabled else { return }
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        // Never capture our own song/model downloads.
        if headers["X-CodaAIStems-Download"] != nil { return }
        let ext = url.pathExtension.lowercased()
        let audioLike: Set<String> = [
            "mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "caf",
            "aiff", "aif", "mp4", "mflac", "qmc", "ncm", "kgm", "mgg",
        ]
        // AVURLAsset creations are audio/video by construction; data
        // tasks were already filtered to Range + audio extension in ObjC.
        if sourcePriority > 0, !audioLike.contains(ext) { return }
        // Drop headers that must not be replayed verbatim.
        var cleanHeaders = headers
        for key in Array(cleanHeaders.keys)
        where ["range", "host", "content-length", "connection"]
            .contains(key.lowercased()) {
            cleanHeaders.removeValue(forKey: key)
        }

        lock.lock()
        defer { lock.unlock() }
        let identity = "\(url.host ?? "")\(url.path)"
        records.removeAll { "\($0.url.host ?? "")\($0.url.path)" == identity }
        records.append(Record(url: url, headers: cleanHeaders,
                              capturedAt: Date(), sourcePriority: sourcePriority))
        if records.count > maxRecords {
            records.removeFirst(records.count - maxRecords)
        }
    }

    /// Candidates for the current song, most plausible first: playing
    /// asset captures before data-task captures, audio extensions
    /// before video-ish ones, most recent first within each group.
    func candidates() -> [Record] {
        lock.lock()
        defer { lock.unlock() }
        let videoExts: Set<String> = ["mp4", "mov", "m4v"]
        return records.sorted { a, b in
            if a.sourcePriority != b.sourcePriority {
                return a.sourcePriority < b.sourcePriority
            }
            let aVideo = videoExts.contains(a.url.pathExtension.lowercased())
            let bVideo = videoExts.contains(b.url.pathExtension.lowercased())
            if aVideo != bVideo { return !aVideo }
            return a.capturedAt > b.capturedAt
        }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return records.count
    }

    func clear() {
        lock.lock()
        records.removeAll()
        lock.unlock()
    }
}

// MARK: - ObjC bridge (Bootstrap.m swizzles)

@_cdecl("CodaAIStemsCaptureEnabled")
public func codaAIStemsCaptureEnabled() -> Bool {
    PluginPrefs.isEnabled
}

@_cdecl("CodaAIStemsCaptureStreamURL")
public func codaAIStemsCaptureStreamURL(_ urlString: NSString,
                                        _ headers: NSDictionary?,
                                        _ sourcePriority: Int32) {
    guard let url = URL(string: urlString as String) else { return }
    var headerDict: [String: String] = [:]
    if let headers {
        for (key, value) in headers {
            if let key = key as? String, let value = value as? String {
                headerDict[key] = value
            }
        }
    }
    StreamURLCapture.shared.record(url: url, headers: headerDict,
                                   sourcePriority: Int(sourcePriority))
}

// MARK: - Whole-song download

enum SongDownloadError: LocalizedError {
    case noCapturedURL
    case http(Int)
    case unknownSize
    case encryptedFormat(String)
    case durationMismatch
    case unreadable

    var errorDescription: String? {
        switch self {
        case .noCapturedURL:
            return "还没捕获到当前歌曲的流地址。切到下一首再切回来、或重播本首后，再点「下载当前歌曲并分轨」。"
        case .http(let code):
            return "下载当前歌曲失败（HTTP \(code)），链接可能已过期。重播本首刷新链接后再试。"
        case .unknownSize:
            return "无法确定当前歌曲文件大小，下载未开始。可改用手动选择音频文件。"
        case .encryptedFormat(let ext):
            return "当前歌曲流是加密格式（.\(ext)），下载下来也无法分轨。建议换普通音质/音源，或手动选择普通音频文件。"
        case .durationMismatch:
            return "下载到的文件时长与当前歌曲对不上，已丢弃。重播本首后再点下载，或手动选择音频文件。"
        case .unreadable:
            return "下载到的文件无法读取为音频，已丢弃。可改用手动选择音频文件。"
        }
    }
}

/// Downloads the whole current song from a captured stream URL with
/// parallel Range segments (single connection when the server ignores
/// Range), into plugin storage. Only ever runs on explicit user tap.
enum SongDownloader {
    struct Probe {
        let totalBytes: Int64
        let fileExtension: String
        let rangeSupported: Bool
    }

    static func probe(record: StreamURLCapture.Record) async throws -> Probe {
        var request = URLRequest(url: record.url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        for (field, value) in record.headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue("1", forHTTPHeaderField: "X-CodaAIStems-Download")
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SongDownloadError.unknownSize
        }
        guard http.statusCode == 206 || http.statusCode == 200 else {
            throw SongDownloadError.http(http.statusCode)
        }
        var total: Int64 = -1
        var rangeSupported = false
        if http.statusCode == 206,
           let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/"),
           let parsed = Int64(contentRange[contentRange.index(after: slash)...]) {
            total = parsed
            rangeSupported = true
        } else if http.expectedContentLength > 0 {
            total = http.expectedContentLength
        }
        guard total > 4096 else { throw SongDownloadError.unknownSize }

        let ext = fileExtension(url: record.url,
                                contentType: http.value(forHTTPHeaderField: "Content-Type"))
        if HostBridge.encryptedExtensions.contains(ext) {
            throw SongDownloadError.encryptedFormat(ext)
        }
        return Probe(totalBytes: total, fileExtension: ext,
                     rangeSupported: rangeSupported)
    }

    private static func fileExtension(url: URL, contentType: String?) -> String {
        let urlExt = url.pathExtension.lowercased()
        let known: Set<String> = ["mp3", "m4a", "flac", "wav", "aac", "ogg",
                                  "opus", "caf", "aiff", "aif", "mp4"]
        if known.contains(urlExt) || HostBridge.encryptedExtensions.contains(urlExt) {
            return urlExt
        }
        switch contentType?.lowercased().split(separator: ";").first
            .map({ $0.trimmingCharacters(in: .whitespaces) }) {
        case "audio/mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/aac": return "aac"
        case "audio/ogg": return "ogg"
        case "audio/opus": return "opus"
        default: return urlExt.isEmpty ? "mp3" : urlExt
        }
    }

    /// Downloads to `destination` (via a `.part` sibling with resume
    /// sidecar), reporting received bytes. Throws CancellationError on
    /// user cancel; partial progress stays for a later retry.
    static func download(record: StreamURLCapture.Record, probe: Probe,
                         destination: URL,
                         onProgress: @escaping @Sendable (Int64) -> Void) async throws {
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        let partURL = URL(fileURLWithPath: destination.path + ".part")
        let segmentCount = probe.rangeSupported && probe.totalBytes >= 2 * 1024 * 1024 ? 6 : 1
        do {
            try await SegmentedDownloader(
                url: record.url, partURL: partURL,
                expectedBytes: probe.totalBytes,
                segmentCount: segmentCount, headers: record.headers
            ) { received in
                onProgress(received)
            }.start()
        } catch SegmentedDownloader.Failure.rangeUnsupported {
            SegmentedDownloader.discardPartial(partURL: partURL)
            try await SegmentedDownloader(
                url: record.url, partURL: partURL,
                expectedBytes: probe.totalBytes,
                segmentCount: 1, headers: record.headers
            ) { received in
                onProgress(received)
            }.start()
        } catch SegmentedDownloader.Failure.cancelled {
            throw CancellationError()
        } catch SegmentedDownloader.Failure.http(let code) {
            throw SongDownloadError.http(code)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: partURL, to: destination)
        try? FileManager.default.removeItem(
            at: SegmentedDownloader.sidecarURL(for: partURL))
    }
}
