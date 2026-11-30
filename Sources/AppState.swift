import Foundation
import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case workspace = "工作台"
    case device = "设备与初始化"
    case advanced = "高级参数"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .workspace: return "square.grid.2x2"
        case .device: return "iphone.and.arrow.forward"
        case .advanced: return "slider.horizontal.3"
        }
    }
}

struct RecentTarget: Codable, Identifiable, Equatable {
    var id: String { target }
    let target: String
    let displayName: String?
    let bundleId: String?
}

enum DecryptOutcome {
    case success(outputPath: String)
    case failure(title: String, hint: String, actionKind: Engine.FailureAction?)
}

/// 全局状态：保存界面输入、导航状态、历史记录，并用 UserDefaults 持久化。
@MainActor
final class AppState: ObservableObject {
    @Published var activeTab: AppTab = .workspace

    @Published var target: String = "" { didSet { save() } }
    @Published var outputDir: String = NSHomeDirectory() + "/Downloads" { didSet { save() } }

    // 互斥开关在 didSet 中自动联动，避免拼出冲突命令（默认开启设备端砸壳，兼容 iOS 18/26 + Dopamine）
    @Published var onDevice = true {
        didSet {
            if onDevice && noOnDevice { noOnDevice = false }
            save()
        }
    }
    @Published var noOnDevice = false {
        didSet {
            if noOnDevice && onDevice { onDevice = false }
            save()
        }
    }
    @Published var noUninstall = false {
        didSet {
            if noUninstall && forceUninstall { forceUninstall = false }
            save()
        }
    }
    @Published var forceUninstall = false {
        didSet {
            if forceUninstall && noUninstall { noUninstall = false }
            save()
        }
    }
    @Published var keepWatch = false { didSet { save() } }
    @Published var skipAppex = false { didSet { save() } }
    @Published var extraVerify = false {
        didSet {
            if extraVerify && noVerify { noVerify = false }
            save()
        }
    }
    @Published var noVerify = false {
        didSet {
            if noVerify && extraVerify { extraVerify = false }
            save()
        }
    }
    @Published var patchDeviceType = false { didSet { save() } }
    @Published var verbose = true { didSet { save() } }
    @Published var redact = false { didSet { save() } }
    @Published var storefront: String = "US" { didSet { save() } }
    @Published var versionId: String = "" { didSet { save() } }
    @Published var rootDir: String = "~/.ipadecrypt" { didSet { save() } }
    @Published var isDark: Bool = true { didSet { save() } }

    @Published var recentTargets: [RecentTarget] = []
    @Published var lastOutcome: DecryptOutcome?

    private let engine = Engine()
    @Published var logLines: [LogLine] = []
    @Published var isRunning = false

    private let k = "IPAHelper.settings."
    private var isLoading = false

    init() {
        load()
        engine.$logLines.assign(to: &$logLines)
        engine.$isRunning.assign(to: &$isRunning)
    }

    var engineVersion: String { Engine.engineVersion }

    /// 统计当前启用的非默认高级参数，用于在顶栏角标与工作台提示
    var activeAdvancedBadges: [String] {
        var list: [String] = []
        if !onDevice { list.append("离线模式") }
        if noOnDevice { list.append("--no-on-device") }
        if noUninstall { list.append("--no-uninstall") }
        if forceUninstall { list.append("--force-uninstall") }
        if keepWatch { list.append("--keep-watch") }
        if skipAppex { list.append("--skip-appex") }
        if extraVerify { list.append("--extra-verify") }
        if noVerify { list.append("--no-verify") }
        if patchDeviceType { list.append("--patch-device-type") }
        if !verbose { list.append("静默日志") }
        if redact { list.append("--redact") }
        let sf = storefront.trimmingCharacters(in: .whitespaces)
        if !sf.isEmpty && sf.uppercased() != "US" {
            list.append("地区:\(sf)")
        }
        if !versionId.trimmingCharacters(in: .whitespaces).isEmpty {
            list.append("版本:\(versionId.trimmingCharacters(in: .whitespaces))")
        }
        let rd = rootDir.trimmingCharacters(in: .whitespaces)
        if !rd.isEmpty && rd != "~/.ipadecrypt" {
            list.append("自定义配置目录")
        }
        return list
    }

    func resetAdvancedOptions() {
        onDevice = true
        noOnDevice = false
        noUninstall = false
        forceUninstall = false
        keepWatch = false
        skipAppex = false
        extraVerify = false
        noVerify = false
        patchDeviceType = false
        verbose = true
        redact = false
        storefront = "US"
        versionId = ""
        rootDir = "~/.ipadecrypt"
    }

    /// 根据目标串推导默认输出文件名（保持 ipadecrypt 命名风格）
    func derivedOutputPath(for rawTarget: String? = nil) -> String {
        let t = (rawTarget ?? target).trimmingCharacters(in: .whitespaces)
        let base: String
        if t.hasPrefix("http"), let url = URL(string: t) {
            let comps = url.pathComponents.filter { $0 != "/" }
            if let idComp = comps.last(where: { $0.hasPrefix("id") && $0.dropFirst(2).allSatisfy(\.isNumber) }) {
                base = idComp
            } else {
                base = comps.last ?? "app"
            }
        } else if t.lowercased().hasSuffix(".ipa") {
            let file = (t as NSString).lastPathComponent
            base = (file as NSString).deletingPathExtension
        } else {
            base = t.isEmpty ? "app" : t
        }
        let sanitized = base
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        return (outputDir as NSString).appendingPathComponent("\(sanitized).decrypted.ipa")
    }

    func startDecrypt(target overrideTarget: String? = nil, displayName: String? = nil) {
        if let overrideTarget {
            target = overrideTarget
        }
        let cleaned = target.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty, !isRunning else { return }

        recordRecent(target: cleaned, displayName: displayName)
        lastOutcome = nil

        let outPath = derivedOutputPath(for: cleaned)
        var cfg = DecryptConfig()
        cfg.target = cleaned
        cfg.output = outPath
        cfg.onDevice = onDevice
        cfg.noOnDevice = noOnDevice
        cfg.noUninstall = noUninstall
        cfg.forceUninstall = forceUninstall
        cfg.keepWatch = keepWatch
        cfg.skipAppex = skipAppex
        cfg.extraVerify = extraVerify
        cfg.noVerify = noVerify
        cfg.patchDeviceType = patchDeviceType
        cfg.verbose = verbose
        cfg.redact = redact
        cfg.storefront = storefront.trimmingCharacters(in: .whitespaces).isEmpty ? nil : storefront.trimmingCharacters(in: .whitespaces)
        cfg.externalVersionId = versionId.trimmingCharacters(in: .whitespaces).isEmpty ? nil : versionId.trimmingCharacters(in: .whitespaces)
        cfg.rootDir = rootDir.trimmingCharacters(in: .whitespaces).isEmpty ? nil : (rootDir as NSString).expandingTildeInPath

        engine.clearLog()
        engine.startDecrypt(config: cfg) { [weak self] code, failure in
            guard let self else { return }
            if let failure {
                self.lastOutcome = .failure(
                    title: failure.title,
                    hint: failure.hint,
                    actionKind: failure.actionKind
                )
            } else if code == 0 {
                self.lastOutcome = .success(outputPath: outPath)
            }
        }
    }

    func cancel() { engine.cancel() }

    func clearLog() {
        engine.clearLog()
        lastOutcome = nil
    }

    func copyLogs() {
        let content = logLines.map(\.text).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
    }

    func appendStatus(_ text: String, kind: LogLine.Kind) {
        engine.appendLog(text, kind: kind)
    }

    func openIPAToolLogin() {
        engine.openIPAToolLoginInTerminal()
    }

    func openBootstrap(reset: Bool) {
        engine.openBootstrapInTerminal(reset: reset, rootDir: rootDir)
    }

    func openTestFlight() {
        engine.openTestFlightInTerminal(rootDir: rootDir)
    }

    func openVersions() {
        let t = target.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty {
            engine.openVersionsInTerminal(t, rootDir: rootDir)
        }
    }

    func chooseOutputDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = "选择 decrypted IPA 的保存目录"
        if panel.runModal() == .OK, let u = panel.url {
            outputDir = u.path
        }
    }

    func revealOutput(path overridePath: String? = nil) {
        let path = overridePath ?? derivedOutputPath()
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: outputDir))
        }
    }

    func removeRecent(_ item: RecentTarget) {
        recentTargets.removeAll { $0.target == item.target }
        saveRecents()
    }

    private func recordRecent(target: String, displayName: String?) {
        let existingName = recentTargets.first(where: { $0.target == target })?.displayName
        recentTargets.removeAll { $0.target == target }
        let item = RecentTarget(
            target: target,
            displayName: displayName ?? existingName,
            bundleId: target.contains(".") && !target.hasPrefix("http") && !target.hasSuffix(".ipa") ? target : nil
        )
        recentTargets.insert(item, at: 0)
        if recentTargets.count > 8 {
            recentTargets = Array(recentTargets.prefix(8))
        }
        saveRecents()
    }

    private func saveRecents() {
        if let data = try? JSONEncoder().encode(recentTargets) {
            UserDefaults.standard.set(data, forKey: k + "recentTargets")
        }
    }

    // MARK: 持久化
    private func save() {
        guard !isLoading else { return }
        let d = UserDefaults.standard
        d.set(target, forKey: k + "target")
        d.set(outputDir, forKey: k + "outputDir")
        d.set(onDevice, forKey: k + "onDevice")
        d.set(noOnDevice, forKey: k + "noOnDevice")
        d.set(noUninstall, forKey: k + "noUninstall")
        d.set(forceUninstall, forKey: k + "forceUninstall")
        d.set(keepWatch, forKey: k + "keepWatch")
        d.set(skipAppex, forKey: k + "skipAppex")
        d.set(extraVerify, forKey: k + "extraVerify")
        d.set(noVerify, forKey: k + "noVerify")
        d.set(patchDeviceType, forKey: k + "patchDeviceType")
        d.set(verbose, forKey: k + "verbose")
        d.set(redact, forKey: k + "redact")
        d.set(storefront, forKey: k + "storefront")
        d.set(versionId, forKey: k + "versionId")
        d.set(rootDir, forKey: k + "rootDir")
        d.set(isDark, forKey: k + "isDark")
    }

    private func load() {
        isLoading = true
        defer { isLoading = false }
        let d = UserDefaults.standard
        target = d.string(forKey: k + "target") ?? ""
        outputDir = d.string(forKey: k + "outputDir") ?? (NSHomeDirectory() + "/Downloads")
        let prefsVersion = d.integer(forKey: k + "prefsVersion")
        if prefsVersion < 2 {
            onDevice = true
            noOnDevice = false
            d.set(2, forKey: k + "prefsVersion")
            d.set(true, forKey: k + "onDevice")
            d.set(false, forKey: k + "noOnDevice")
        } else {
            onDevice = d.object(forKey: k + "onDevice") as? Bool ?? true
            noOnDevice = d.bool(forKey: k + "noOnDevice")
        }
        noUninstall = d.bool(forKey: k + "noUninstall")
        forceUninstall = d.bool(forKey: k + "forceUninstall")
        keepWatch = d.bool(forKey: k + "keepWatch")
        skipAppex = d.bool(forKey: k + "skipAppex")
        extraVerify = d.bool(forKey: k + "extraVerify")
        noVerify = d.bool(forKey: k + "noVerify")
        patchDeviceType = d.bool(forKey: k + "patchDeviceType")
        verbose = d.object(forKey: k + "verbose") as? Bool ?? true
        redact = d.bool(forKey: k + "redact")
        let savedStorefront = (d.string(forKey: k + "storefront") ?? "").trimmingCharacters(in: .whitespaces)
        if prefsVersion < 3 {
            storefront = savedStorefront.isEmpty ? "US" : savedStorefront
            d.set(3, forKey: k + "prefsVersion")
            d.set(storefront, forKey: k + "storefront")
        } else {
            storefront = savedStorefront.isEmpty ? "US" : savedStorefront
        }
        versionId = d.string(forKey: k + "versionId") ?? ""
        rootDir = d.string(forKey: k + "rootDir") ?? "~/.ipadecrypt"
        isDark = d.object(forKey: k + "isDark") as? Bool ?? true
        if let data = d.data(forKey: k + "recentTargets"),
           let decoded = try? JSONDecoder().decode([RecentTarget].self, from: data) {
            recentTargets = decoded
        }
    }
}
