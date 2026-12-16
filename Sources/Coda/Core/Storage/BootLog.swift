import Foundation
#if os(iOS)
import UIKit
#endif

/// 启动诊断日志：同步落盘到 Documents/coda-boot.log（文件 App 里可见），
/// 记录进程启动到首屏出现的每个阶段。RunLog 是异步队列写入，启动闪退
/// 时来不及落盘；这里每条都直接 write + fsync，崩到哪一步就停在哪一步。
/// 若连这个文件都没有生成，说明进程死在 dyld 加载阶段（符号/库缺失），
/// 还没执行到任何 App 代码。
public enum BootLog {
    private static let lock = NSLock()
    private static var installed = false
    private static var pathCString: UnsafeMutablePointer<CChar>?

    public static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("coda-boot.log")
    }

    /// Install exception/signal handlers and write the launch banner.
    /// Called from the app entry point's init, the earliest Swift code.
    public static func install() {
        lock.lock()
        defer { lock.unlock() }
        guard !installed else { return }
        installed = true
        pathCString = strdup(fileURL.path)
        NSSetUncaughtExceptionHandler { exception in
            BootLog.mark("未捕获异常 \(exception.name.rawValue): \(exception.reason ?? "")")
            BootLog.mark(exception.callStackSymbols.joined(separator: "\n"))
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
            signal(sig) { received in
                // Async-signal-safe enough: open/write/close on the log file.
                if let path = BootLog.pathCString {
                    let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
                    if fd >= 0 {
                        var line = "signal \(received)\n"
                        line.withUTF8 { buffer in
                            _ = write(fd, buffer.baseAddress, buffer.count)
                        }
                        fsync(fd)
                        close(fd)
                    }
                }
                signal(received, SIG_DFL)
                raise(received)
            }
        }
        #if os(iOS)
        let device = "\(UIDevice.current.model) \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        #else
        let device = "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #endif
        let info = AppAboutInfo()
        appendLocked("==== 启动 \(info.name) \(info.version) (\(info.build)) · \(device) ====")
    }

    public static func mark(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        appendLocked(message)
    }

    private static func appendLocked(_ message: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss.SSS"
        let line = "\(formatter.string(from: Date())) \(message)\n"
        let url = fileURL
        // Keep the log bounded: past ~256 KB, keep the newer half.
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
           size > 256 * 1024,
           let data = try? Data(contentsOf: url) {
            try? Data(data.suffix(128 * 1024)).write(to: url)
        }
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        line.withCString { _ = write(fd, $0, strlen($0)) }
        fsync(fd)
        close(fd)
    }

    public static func read() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }
}
