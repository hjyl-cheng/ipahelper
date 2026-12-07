import Foundation
import Combine

struct DumpApp: Identifiable {
    let id = UUID()
    let name: String
    let sizeKB: String
}

/// 与隔离无关的常量
enum DumpPaths {
    static var outputDir: String { NSString(string: "~/Downloads/IPAHelper-Decrypted").expandingTildeInPath }
}

/// 一键砸壳管理器（纯 Swift 原生工具链，零 Python 依赖）：
/// 1) 已装 App：从越狱机提取加密 App（含 SC_Info 正版授权）→ 本地打 IPA
///    未装 App：本地国家码表解析 app-id → 内置 ipatool 下载加密包
/// 2) 流式上传给设备端 unfaird 服务（原生无超时 usbmux 中继）解密
/// 3) 拉回 decrypted IPA 到输出目录
@MainActor
final class DumpManager: ObservableObject {
    @Published var apps: [DumpApp] = []
    @Published var selected: DumpApp?
    @Published var busy = false
    @Published var phase = "待命"
    @Published var lastOutput = ""
    @Published var serviceState: Int = -1   // -1未知 0未运行 1运行中
    @Published var lastMessage = ""
    @Published var ipatoolLoggedIn = false
    @Published var ipatoolEmail = ""

    nonisolated private func sizeMBString(from dict: [String: Any]) -> String {
        guard let raw = dict["sizeMB"] else { return "?" }
        if let s = raw as? String, !s.isEmpty { return s }
        if let n = raw as? NSNumber { return String(format: "%.1f", n.doubleValue) }
        return "?"
    }

    // MARK: 状态检测

    func checkService() {
        Task.detached { [weak self] in
            let res = NativeDumpTool.shared.health()
            await MainActor.run { [weak self] in
                self?.serviceState = res.ok ? 1 : 0
            }
        }
    }

    func checkIPAToolAuth() {
        Task.detached { [weak self] in
            let res = NativeDumpTool.shared.authInfo()
            await MainActor.run { [weak self] in
                self?.ipatoolLoggedIn = res.loggedIn
                self?.ipatoolEmail = res.email
            }
        }
    }

    func logoutIPATool(log: @escaping (String, LogLine.Kind) -> Void) {
        Task.detached { [weak self] in
            let res = NativeDumpTool.shared.authLogout()
            await MainActor.run { [weak self] in
                self?.ipatoolLoggedIn = false
                self?.ipatoolEmail = ""
                log(res.ok ? "✔ \(res.message)" : "✘ \(res.message)", res.ok ? .success : .error)
            }
        }
    }

    func ensureService(log: @escaping (String, LogLine.Kind) -> Void) {
        guard !busy else { return }
        busy = true
        phase = "安装/修复服务…"
        log("» 安装/修复设备端 unfaird 服务…", .command)
        Task.detached { [weak self] in
            let res = NativeDumpTool.shared.ensureService()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busy = false
                self.serviceState = res.ok ? 1 : 0
                let msg = res.message ?? (res.ok ? "服务就绪" : "修复失败")
                self.lastMessage = msg
                self.phase = "待命"
                log(res.ok ? "✔ \(msg)" : "✘ 修复失败: \(msg)", res.ok ? .success : .error)
            }
        }
    }

    // MARK: 刷新列表

    func refresh(log: ((String, LogLine.Kind) -> Void)? = nil) {
        Task.detached { [weak self] in
            let res = NativeDumpTool.shared.listInstalledApps()
            await MainActor.run { [weak self] in
                guard let self else { return }
                if res.ok, let arr = res.data["apps"] as? [[String: String]] {
                    self.apps = arr.compactMap { item in
                        guard let n = item["name"] else { return nil }
                        return DumpApp(name: n, sizeKB: item["sizeKB"] ?? "")
                    }
                    self.lastMessage = "发现 \(self.apps.count) 个可砸应用"
                    self.selected = self.selected.flatMap { sel in
                        self.apps.first(where: { $0.name == sel.name })
                    } ?? self.apps.first
                } else {
                    self.apps = []
                    self.lastMessage = res.message ?? "枚举失败"
                }
                log?(self.lastMessage, self.apps.isEmpty ? .warning : .normal)
            }
        }
    }

    // MARK: 初始化 1-2-3 门禁检查（全部完成才允许点击砸壳）

    func missingSetupSteps(usb: USBManager, store: DeviceStore) -> [String] {
        var missing: [String] = []
        let hasPasswordOrKey = (store.device.auth?.kind == "key")
            || !(store.device.auth?.password ?? "").isEmpty
        let step1Ready = store.sshVerified || (usb.proxyRunning && store.device.isConfigured && hasPasswordOrKey)
        if !step1Ready {
            missing.append("1.连接USB/SSH")
        }
        if serviceState != 1 {
            missing.append("2.安装手机服务")
        }
        if !ipatoolLoggedIn {
            missing.append("3.登录Apple ID")
        }
        return missing
    }

    func isSetupComplete(usb: USBManager, store: DeviceStore) -> Bool {
        missingSetupSteps(usb: usb, store: store).isEmpty
    }

    // MARK: 统一入口（界面唯一的砸壳按钮）

    func buttonTitle(for query: String) -> String {
        if busy { return phase }
        if selected != nil { return "一键砸壳" }
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { return "下载并砸壳" }
        return "一键砸壳"
    }

    func canRun(query: String) -> Bool {
        if busy { return false }
        if selected != nil { return true }
        return !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 单按钮分发：已装App→提取解密；未装→下载加密包→解密（全自动，无需手动装）
    func runUnified(query: String, country: String = "us", log: @escaping (String, LogLine.Kind) -> Void) {
        guard canRun(query: query) else { return }
        let q = query.trimmingCharacters(in: .whitespaces)

        if let matched = apps.first(where: {
            $0.name.lowercased() == q.lowercased() || q.lowercased().contains($0.name.lowercased())
        }) {
            selected = matched
            dump(log: log)
            return
        }
        if let sel = selected, q.isEmpty || q == sel.name {
            dump(log: log)
            return
        }
        downloadAndDump(q, country: country, log: log)
    }

    // MARK: 下载加密包 + 解密（全自动）

    func downloadAndDump(_ term: String, country: String = "us", log: @escaping (String, LogLine.Kind) -> Void) {
        guard !busy else { return }
        busy = true
        lastOutput = ""
        let q = term.trimmingCharacters(in: .whitespaces)
        let region = country.trimmingCharacters(in: .whitespaces).isEmpty ? "us" : country.trimmingCharacters(in: .whitespaces)

        Task.detached { [weak self] in
            guard let self else { return }

            var targetId = q
            let isNumericId = !q.isEmpty && q.allSatisfy(\.isNumber)
            if !q.contains(".") && !isNumericId {
                await MainActor.run { self.phase = "解析应用…" }
                let resolved = NativeDumpTool.shared.resolveAppID(term: q, country: region)
                if let bid = resolved.bundleId, !bid.isEmpty {
                    targetId = bid
                } else if let aid = resolved.appId, !aid.isEmpty {
                    targetId = aid
                }
            }
            let resolvedTarget = targetId
            await MainActor.run {
                self.lastMessage = "目标：\(resolvedTarget)"
                log("» 目标应用：\(resolvedTarget)（地区：\(region.uppercased())）", .command)
            }

            // ① 下载加密包（本地国家码解析 app-id + 断点重试）
            await MainActor.run { self.phase = "① 下载 \(resolvedTarget)…" }
            await MainActor.run { log("» App Store 下载加密包…", .command) }
            let dl = NativeDumpTool.shared.downloadEncryptedIPA(term: resolvedTarget, destDir: DumpPaths.outputDir, country: region)
            guard dl.ok, let encIPA = dl.data["ipa"] as? String else {
                let msg = dl.message ?? "下载失败"
                let authExpired = (dl.data["authExpired"] as? Bool) == true
                await MainActor.run {
                    self.busy = false; self.phase = "待命"; self.lastMessage = msg
                    if authExpired {
                        self.ipatoolLoggedIn = false
                        self.ipatoolEmail = ""
                    }
                    log("✘ \(msg)", .error)
                }
                return
            }
            let encMB = self.sizeMBString(from: dl.data)
            await MainActor.run {
                log("✔ 已下载 \(encMB) MB 加密包，开始解密", .success)
            }

            // ② 解密（内部自动清 FAT 残留 cryptid）
            await MainActor.run {
                self.phase = "② 解密中…"
                log("» 喂给越狱机解密服务（自动清加密标记）…", .command)
            }
            let outIPA = (DumpPaths.outputDir as NSString).appendingPathComponent(resolvedTarget + "-decrypted.ipa")
            let de = NativeDumpTool.shared.decryptIPA(ipaPath: encIPA, outIPA: outIPA)

            await MainActor.run {
                self.busy = false; self.phase = "待命"
                if de.ok {
                    let out = (de.data["output"] as? String) ?? outIPA
                    let mb = self.sizeMBString(from: de.data)
                    let fx = (de.data["cryptidFixed"] as? Int) ?? 0
                    self.lastOutput = out
                    self.lastMessage = "完成：\(out)"
                    log("✔ 砸壳完成 → \(out) (\(mb) MB，清理 \(fx) 处加密标记)", .success)
                } else {
                    let msg = de.message ?? "解密失败"
                    self.lastMessage = msg
                    log("✘ 解密失败: \(msg)", .error)
                    if msg.contains("服务未运行") || msg.contains("Connection refused") {
                        self.serviceState = 0
                    }
                }
            }
        }
    }

    // MARK: 商店直达 + 安装盯梢

    private func performDump(_ app: DumpApp, log: @escaping (String, LogLine.Kind) -> Void) {
        selected = app
        dump(log: log)
    }

    func openShopAndWatch(_ term: String, autoDump: Bool,
                          log: @escaping (String, LogLine.Kind) -> Void) {
        guard !busy else { return }
        busy = true
        lastOutput = ""
        Task.detached { [weak self] in
            guard let self else { return }

            await MainActor.run { self.phase = "打开商店页…" }
            let shop = NativeDumpTool.shared.openShopOnDevice(term: term, country: "us")
            guard shop.ok else {
                let msg = shop.message ?? "商店检索失败"
                await MainActor.run {
                    self.busy = false; self.phase = "待命"; self.lastMessage = msg
                    log("✘ \(msg)", .error)
                }
                return
            }
            let targetName = (shop.data["name"] as? String) ?? term
            await MainActor.run {
                self.lastMessage = "已打开商店：\(targetName)，请点「获取」安装"
                log("» 已在手机上打开 App Store：\(targetName) —— 请点亮屏幕点「获取」", .command)
            }

            var found: DumpApp?
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                let ld = NativeDumpTool.shared.listInstalledApps()
                var appsNow: [DumpApp] = []
                if ld.ok, let arr = ld.data["apps"] as? [[String: String]] {
                    appsNow = arr.compactMap { item in
                        guard let n = item["name"] else { return nil }
                        return DumpApp(name: n, sizeKB: item["sizeKB"] ?? "")
                    }
                }
                found = appsNow.first { $0.name.lowercased() == targetName.lowercased() }
                    ?? appsNow.first { $0.name.lowercased().contains(term.lowercased()) }
                let hit = found
                let count = appsNow.count
                let snapshot = appsNow
                await MainActor.run {
                    self.apps = snapshot
                    self.phase = hit == nil ? "等待安装…（手机点「获取」）" : "检测到安装 ✓"
                    if !self.lastMessage.contains(targetName) {
                        self.lastMessage = "等待「\(targetName)」安装完成（已扫到 \(count) 个可砸）"
                    }
                }
                if hit != nil { break }
            }

            guard let app = found else {
                await MainActor.run {
                    self.busy = false; self.phase = "待命"
                    self.lastMessage = "等待超时：未检测到 «\(targetName)» 安装完成"
                    log("✘ 等待超时——请确认手机上已点「获取」并完成安装", .warning)
                }
                return
            }

            await MainActor.run {
                log("✔ 检测到已安装：\(app.name)，开始砸壳", .success)
            }
            if autoDump {
                await MainActor.run { self.performDump(app, log: log) }
            } else {
                await MainActor.run {
                    self.selected = app
                    self.busy = false; self.phase = "待命"
                    self.lastMessage = "已选中 \(app.name)，点「一键砸壳」开始"
                }
            }
        }
    }

    func dump(log: @escaping (String, LogLine.Kind) -> Void) {
        guard !busy, let app = selected else { return }
        busy = true
        lastOutput = ""

        Task.detached { [weak self] in
            guard let self else { return }

            await MainActor.run {
                self.phase = "① 提取 \(app.name).app…"
                log("» 从设备提取 \(app.name).app（含 SC_Info 授权）…", .command)
            }
            let ex = NativeDumpTool.shared.extractApp(appName: app.name, destDir: DumpPaths.outputDir)

            guard ex.ok, let encIPA = ex.data["ipa"] as? String else {
                let msg = ex.message ?? "提取失败"
                await MainActor.run {
                    self.busy = false; self.phase = "待命"; self.lastMessage = msg
                    log("✘ 提取失败: \(msg)", .error)
                }
                return
            }
            let exMB = self.sizeMBString(from: ex.data)
            await MainActor.run {
                self.lastMessage = "\(app.name)-encrypted.ipa (\(exMB) MB)"
                log("✔ 已打包 \(encIPA)", .success)
            }

            await MainActor.run {
                self.phase = "② 上传并解密…"
                log("» 喂给设备端 unfaird 解密（约半分钟）…", .command)
            }
            let decIPA = (DumpPaths.outputDir as NSString).appendingPathComponent("\(app.name)-decrypted.ipa")
            let de = NativeDumpTool.shared.decryptIPA(ipaPath: encIPA, outIPA: decIPA)

            await MainActor.run {
                self.busy = false; self.phase = "待命"
                if de.ok {
                    let out = (de.data["output"] as? String) ?? decIPA
                    let mb = self.sizeMBString(from: de.data)
                    self.lastOutput = out
                    self.lastMessage = "完成: \(out)"
                    log("✔ 砸壳完成 → \(out) (\(mb) MB)", .success)
                } else {
                    let msg = de.message ?? "解密失败"
                    self.lastMessage = msg
                    log("✘ 解密失败: \(msg)", .error)
                    if msg.contains("服务未运行") || msg.contains("Connection refused") {
                        self.serviceState = 0
                    }
                }
            }
        }
    }
}
