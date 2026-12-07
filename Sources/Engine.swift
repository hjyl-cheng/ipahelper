import Foundation
import Combine

/// 引擎层：把 ipadecrypt 二进制的调用封装成干净的 Swift API。
/// decrypt 是纯非交互命令，直接用 Process 运行并实时回读管道日志；
/// bootstrap / testflight / versions 为交互命令，交给系统 Terminal.app 执行。
@MainActor
final class Engine: ObservableObject {
    @Published var isRunning = false
    @Published var logLines: [LogLine] = []

    private var currentProcess: Process?
    private var readPipe: Pipe?
    private let ioQueue = DispatchQueue(label: "com.kuaixiang.ipahelper.engine.io")

    /// 引擎二进制在 App Bundle 里的路径；开发调试时回落到源码旁的 Build 目录。
    static var enginePath: String {
        if let bundled = Bundle.main.path(forResource: "ipadecrypt_arm64", ofType: nil) {
            return bundled
        }
        return Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("Build/ipadecrypt_arm64").path
    }

    /// 内置 ipatool 二进制路径（优先使用打包在 App 内的独立版本，零外部依赖）。
    static var ipatoolPath: String {
        if let bundled = Bundle.main.path(forResource: "ipatool", ofType: nil) {
            return bundled
        }
        let dev = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("Build/ipatool").path
        if FileManager.default.fileExists(atPath: dev) {
            return dev
        }
        return "/opt/homebrew/bin/ipatool"
    }

    /// 启动时读取一次并缓存，避免每次界面重绘都在主线程拉起子进程。
    static let engineVersion: String = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: enginePath)
        p.arguments = ["--version"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知"
        } catch {
            return "读取失败"
        }
    }()

    // MARK: - 错误内容检测

    enum FailureAction {
        case openBootstrap
        case resetBootstrap
        case openDeviceSettings
        case switchToWorkspace
    }

    struct DetectedFailure {
        let title: String
        let hint: String
        let action: String?
        let actionKind: FailureAction?
    }

    /// 引擎部分错误仍以退出码 0 结束，需要结合日志文本识别。
    nonisolated static func detectFailure(in text: String) -> DetectedFailure? {
        let lower = text.lowercased()
        if lower.contains("no apple account configured") || (lower.contains("bootstrap") && lower.contains("sign in")) {
            return DetectedFailure(
                title: "尚未配置 Apple 账号",
                hint: "请先完成首次初始化：在 Terminal 中登录 Apple ID 并通过 2FA，凭证会缓存在本地。",
                action: "» 打开「设备与初始化」→「打开终端初始化」",
                actionKind: .openBootstrap
            )
        }
        if lower.contains("[err]") && (lower.contains("credential") || lower.contains("sign in")) {
            return DetectedFailure(
                title: "凭证缺失或已失效",
                hint: "重新初始化登录；若旧凭证损坏，先点「重置凭证」再登录。",
                action: "» 点「重置凭证」重新初始化",
                actionKind: .resetBootstrap
            )
        }
        if lower.contains("[err]") && (lower.contains("install failed") || lower.contains("appinst")) {
            return DetectedFailure(
                title: "设备端安装失败（appinst 出错）",
                hint: "旧引擎兜底需往手机装应用，iOS 26 上 AppSync 常在此翻车。改走新路：先在该越狱机的 App Store 把目标应用正常装上，再回工作台「一键砸壳」刷新、选中、点砸壳——提取→解密→回传全自动。",
                action: "» 回工作台用「一键砸壳」（先在手机 App Store 装好应用）",
                actionKind: .switchToWorkspace)
        }
        if lower.contains("invalid credential") || lower.contains("expired") || lower.contains("re-login") {
            return DetectedFailure(
                title: "账号凭证已过期",
                hint: "本地缓存的旧凭证已失效，重置凭证后重新登录即可恢复。",
                action: "» 点「重置凭证」",
                actionKind: .resetBootstrap
            )
        }
        if lower.contains("device not trusted") || lower.contains("could not connect") || lower.contains("connection refused") {
            return DetectedFailure(
                title: "设备连接失败",
                hint: "请检查越狱设备是否解锁并已信任此电脑，或前往「设备与初始化」重新连接。",
                action: "» 前往「设备与初始化」检查设备连接",
                actionKind: .openDeviceSettings
            )
        }
        if lower.contains("appinst not found") || lower.contains("install appsync unified") {
            return DetectedFailure(
                title: "手机端缺少 appinst / AppSync Unified",
                hint: "在手机 Sileo 添加源 https://lukezgd.github.io/repo，搜索并安装「AppSync Unified」和「appinst」后重试。",
                action: nil,
                actionKind: nil
            )
        }
        if lower.contains("[err]") || text.contains("✗ ") {
            let errLine = text.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { $0.contains("✗ ") || $0.lowercased().contains("[err]") })
            return DetectedFailure(
                title: "砸壳失败（详见上方日志）",
                hint: errLine ?? "请查看上方日志中的具体报错原因。",
                action: nil,
                actionKind: nil
            )
        }
        return nil
    }

    func appendLog(_ text: String, kind: LogLine.Kind = .normal) {
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.isEmpty { continue }
            logLines.append(LogLine(text: line, kind: kind))
        }
        if logLines.count > 3000 {
            logLines.removeFirst(logLines.count - 3000)
        }
    }

    func clearLog() { logLines.removeAll() }

    // MARK: - 交互式初始化（交给 Terminal.app）

    private func rootDirFlag(_ rootDir: String?) -> String {
        guard let r = rootDir?.trimmingCharacters(in: .whitespaces),
              !r.isEmpty, r != "~/.ipadecrypt" else { return "" }
        let expanded = (r as NSString).expandingTildeInPath
        return " --root-dir \(expanded.swiftShellEscaped)"
    }

    func openIPAToolLoginInTerminal() {
        let bin = Self.ipatoolPath
        // 登录前清理旧的 anisette-v4 / kbsync-v1 与 cookies，强制重新置备机器凭证，避免 Apple 返回 action: SM 死循环
        let resetCmd = "/usr/bin/security delete-generic-password -s ipatool-auth.service -a anisette-v4 >/dev/null 2>&1 || true; "
            + "/usr/bin/security delete-generic-password -s ipatool-auth.service -a kbsync-v1 >/dev/null 2>&1 || true; "
            + "/usr/bin/security delete-generic-password -s ipatool-auth.service -a account >/dev/null 2>&1 || true; "
            + "rm -f ~/.ipatool/cookies; "
        let cmd = "clear; echo '=== IPAHelper · 登录 App Store 账号（推荐美区 Apple ID）==='; "
            + "echo '正在重置旧机器凭证缓存，避免 Apple AMD-Action:SM 错误…'; "
            + resetCmd
            + "echo '按提示输入 Apple ID 邮箱、密码和 6 位双重认证码：'; echo; "
            + "'\(bin)' auth login; "
            + "echo; echo '—— 登录流程结束，请切换回 IPAHelper 窗口查看状态 ——'; exec bash"
        let script = "tell application \"Terminal\" to activate\n" +
                     "tell application \"Terminal\" to do script \(cmd.swiftEscaped)"
        runAppleScript(script)
        appendLog("» 已在 Terminal 中重置缓存并启动 Apple ID 登录（ipatool auth login）", kind: .command)
    }

    func openBootstrapInTerminal(reset: Bool, rootDir: String? = nil) {
        let arg = (reset ? "bootstrap --reset" : "bootstrap") + rootDirFlag(rootDir)
        let cmd = "clear; '\(Self.enginePath)' \(arg); echo; echo '—— 初始化命令已结束，可关闭本窗口 ——'; exec bash"
        let script = "tell application \"Terminal\" to activate\n" +
                     "tell application \"Terminal\" to do script \(cmd.swiftEscaped)"
        runAppleScript(script)
        appendLog("» 已在 Terminal 中启动: ipadecrypt \(arg)", kind: .command)
    }

    func openTestFlightInTerminal(rootDir: String? = nil) {
        let arg = "bootstrap testflight" + rootDirFlag(rootDir)
        let cmd = "clear; '\(Self.enginePath)' \(arg); echo; echo '—— 已结束 ——'; exec bash"
        let script = "tell application \"Terminal\" to activate\n" +
                     "tell application \"Terminal\" to do script \(cmd.swiftEscaped)"
        runAppleScript(script)
        appendLog("» 已在 Terminal 中启动: ipadecrypt \(arg)", kind: .command)
    }

    func openVersionsInTerminal(_ target: String, rootDir: String? = nil) {
        let arg = "versions \(target.swiftShellEscaped)" + rootDirFlag(rootDir)
        let cmd = "clear; '\(Self.enginePath)' \(arg); echo; echo '—— 已结束 ——'; exec bash"
        let script = "tell application \"Terminal\" to activate\n" +
                     "tell application \"Terminal\" to do script \(cmd.swiftEscaped)"
        runAppleScript(script)
        appendLog("» 已在 Terminal 中启动: ipadecrypt \(arg)", kind: .command)
    }

    private func runAppleScript(_ source: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", source]
        try? p.run()
    }

    // MARK: - 非交互式砸壳

    func buildDecryptArgs(config: DecryptConfig) -> [String] {
        var args: [String] = ["decrypt", config.target]
        if let out = config.output, !out.isEmpty { args += ["-o", out] }
        if config.onDevice { args.append("--on-device") }
        if config.noOnDevice { args.append("--no-on-device") }
        if config.noUninstall { args.append("--no-uninstall") }
        if config.forceUninstall { args.append("--force-uninstall") }
        if config.keepWatch { args.append("--keep-watch") }
        if config.skipAppex { args.append("--skip-appex") }
        if config.extraVerify { args.append("--extra-verify") }
        if config.noVerify { args.append("--no-verify") }
        if config.patchDeviceType { args.append("--patch-device-type") }
        if config.verbose { args.append("--verbose") }
        if config.redact { args.append("--redact") }
        if let sf = config.storefront, !sf.isEmpty { args += ["--storefront", sf] }
        if let vid = config.externalVersionId, !vid.isEmpty { args += ["--external-version-id", vid] }
        if let root = config.rootDir, !root.isEmpty { args += ["--root-dir", root] }
        return args
    }

    /// 启动砸壳进程，实时回读 stdout/stderr，并在结束时返回退出码与识别到的错误。
    func startDecrypt(
        config: DecryptConfig,
        onFinish: @escaping (Int32, DetectedFailure?) -> Void
    ) {
        guard !isRunning else { return }
        let args = buildDecryptArgs(config: config)
        appendLog("$ ipadecrypt \(args.map { $0.swiftShellEscaped }.joined(separator: " "))", kind: .command)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: Self.enginePath)
        task.arguments = args

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        currentProcess = task
        readPipe = pipe

        let handle = pipe.fileHandleForReading
        let queue = ioQueue
        var collected = ""

        handle.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { return }
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            queue.async {
                collected += text
                Task { @MainActor in
                    self.appendLog(text)
                }
            }
        }

        task.terminationHandler = { proc in
            handle.readabilityHandler = nil
            let rest = handle.readDataToEndOfFile()
            let restText = rest.isEmpty ? "" : (String(data: rest, encoding: .utf8) ?? String(decoding: rest, as: UTF8.self))
            let code = proc.terminationStatus

            queue.async {
                if !restText.isEmpty {
                    collected += restText
                }
                let fullOutput = collected
                let detected = Self.detectFailure(in: fullOutput)

                Task { @MainActor in
                    if !restText.isEmpty {
                        self.appendLog(restText)
                    }
                    self.isRunning = false
                    self.currentProcess = nil
                    self.readPipe = nil

                    if let failure = detected {
                        self.appendLog("✘ 砸壳失败：\(failure.title)", kind: .error)
                        self.appendLog(failure.hint, kind: .warning)
                        if let act = failure.action {
                            self.appendLog(act, kind: .command)
                        }
                        onFinish(-99, failure)
                    } else if code == 0 {
                        self.appendLog("✔ 砸壳完成，退出码 0", kind: .success)
                        onFinish(0, nil)
                    } else {
                        self.appendLog("✘ 进程退出，退出码 \(code)", kind: .error)
                        onFinish(code, DetectedFailure(
                            title: "进程异常退出（退出码 \(code)）",
                            hint: "请查看上方日志定位失败原因。",
                            action: nil,
                            actionKind: nil
                        ))
                    }
                }
            }
        }

        isRunning = true
        do {
            try task.run()
        } catch {
            isRunning = false
            currentProcess = nil
            readPipe = nil
            let errText = "无法启动引擎: \(error.localizedDescription)"
            appendLog("✘ \(errText)", kind: .error)
            onFinish(-1, DetectedFailure(title: "无法启动引擎", hint: errText, action: nil, actionKind: nil))
        }
    }

    func cancel() {
        guard let p = currentProcess, p.isRunning else { return }
        appendLog("■ 已发送中断信号…", kind: .warning)
        p.interrupt()
    }
}

// MARK: - 数据模型

struct LogLine: Identifiable {
    enum Kind { case normal, command, success, error, warning }
    let id = UUID()
    let text: String
    let kind: Kind
}

struct DecryptConfig {
    var target: String = ""
    var output: String?
    var onDevice = false
    var noOnDevice = false
    var noUninstall = false
    var forceUninstall = false
    var keepWatch = false
    var skipAppex = false
    var extraVerify = false
    var noVerify = false
    var patchDeviceType = false
    var verbose = true
    var redact = false
    var storefront: String?
    var externalVersionId: String?
    var rootDir: String?
}

// MARK: - 字符串转义小工具

extension String {
    /// 供 AppleScript 的 do script 使用：把字符串变成安全的 AppleScript 字符串字面量
    var swiftEscaped: String {
        let e = self.replacingOccurrences(of: "\\", with: "\\\\")
                   .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(e)\""
    }

    /// 供 shell 使用：单引号包裹，内部的单引号做 '\"'\"' 拆分
    var swiftShellEscaped: String {
        "'" + self.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
