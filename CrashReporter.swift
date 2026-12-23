import Foundation
import UIKit
import Darwin

/// 崩溃诊断：捕获 NSException 与致命信号，把堆栈写到文档目录；
/// 下次启动时弹窗展示并支持一键复制，便于定位 iOS 26/27 系统级闪退。
enum CrashReporter {
    private static let reportURL: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Singing", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("last_crash.txt")
    }()

    /// 启动时缓存 C 路径，信号处理器里不再触碰 Swift 属性
    private static let cPath: UnsafeMutablePointer<CChar>? = strdup(reportURL.path)

    static func install() {
        NSSetUncaughtExceptionHandler { exc in
            let reason = exc.reason ?? "(no reason)"
            let stack = Thread.callStackSymbols.joined(separator: "\n")
            let info = exc.userInfo.map { "\($0)" } ?? "{}"
            let text = "EXCEPTION: \(exc.name.rawValue)\nREASON: \(reason)\nUSERINFO: \(info)\n\n\(stack)\n"
            writeSync(text)
        }

        let handler: @convention(c) (Int32) -> Void = { sig in
            guard let path = cPath else { return }
            let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            guard fd >= 0 else { return }
            let head = "FATAL SIGNAL: \(sig)\n"
            head.withCString { _ = write(fd, $0, strlen($0)) }
            // Darwin 的 backtrace 参数类型是 UnsafeMutablePointer<UnsafeMutableRawPointer?>!
            var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
            let n = backtrace(&frames, Int32(frames.count))
            backtrace_symbols_fd(&frames, n, fd)
            close(fd)
            signal(sig, SIG_DFL)
            raise(sig)
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGFPE, SIGILL] {
            signal(sig, handler)
        }
    }

    private static func writeSync(_ text: String) {
        guard let path = cPath else { return }
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { return }
        let data = text.data(using: .utf8) ?? Data()
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = write(fd, base.advanced(by: offset), raw.count - offset)
                if n <= 0 { break }
                offset += n
            }
        }
        close(fd)
    }

    /// 若上次留下崩溃记录，弹窗展示（可一键复制发回）
    static func presentIfNeeded(from vc: UIViewController?) {
        guard let vc = vc,
              let text = try? String(contentsOf: reportURL, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try? FileManager.default.removeItem(at: reportURL)
        let preview = String(text.prefix(1400))
        let alert = UIAlertController(title: "上次闪退诊断（可复制发我）",
                                      message: preview,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "复制全文", style: .default) { _ in
            UIPasteboard.general.string = text
        })
        alert.addAction(UIAlertAction(title: "关闭", style: .cancel, handler: nil))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard vc.view.window != nil, vc.presentedViewController == nil else { return }
            vc.present(alert, animated: true)
        }
    }
}
