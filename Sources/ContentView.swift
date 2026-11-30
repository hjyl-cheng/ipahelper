import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var deviceStore: DeviceStore
    @EnvironmentObject var usb: USBManager
    @EnvironmentObject var dump: DumpManager
    @Environment(\.theme) var t

    @State private var isDropTargeted = false
    @State private var dumpQuery = ""
    @State private var copiedLogs = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().frame(height: 1).foregroundColor(t.line)

            // 主内容区：一屏展示，不设外层页面滚动
            Group {
                switch state.activeTab {
                case .workspace:
                    workspaceView
                case .device:
                    DeviceSettingsPanel()
                case .advanced:
                    AdvancedSettingsPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(t.bg)

            Rectangle().frame(height: 1).foregroundColor(t.line)
            footer
        }
        .background(t.bg)
    }

    // MARK: - 顶部一体化导航 + 状态胶囊
    private var topBar: some View {
        HStack(spacing: 12) {
            // 品牌标识
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(LinearGradient(colors: [t.accent, t.accent.opacity(0.65)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 30, height: 30)
                    Image(systemName: "lock.open.rotation")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(t.accentFG)
                }
                Text("IPAHelper")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(t.fg)
            }

            // 中央分段导航标签
            HStack(spacing: 3) {
                ForEach(AppTab.allCases) { tab in
                    tabButton(tab)
                }
            }
            .padding(3)
            .background(t.pill)
            .cornerRadius(9)

            Spacer()

            // 右侧状态胶囊（与 1→2→3 初始化门禁完全同步）
            let missing = dump.missingSetupSteps(usb: usb, store: deviceStore)
            let setupReady = missing.isEmpty
            let doneCount = 3 - missing.count
            let authLabel = setupReady ? "初始化就绪 (3/3)" : "待初始化 (\(doneCount)/3)"

            Button {
                state.activeTab = .device
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(setupReady ? t.green : t.amber)
                        .frame(width: 7, height: 7)
                    Text(authLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(setupReady ? t.fg2 : t.amber)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(setupReady ? t.pill : t.amber.opacity(0.14))
                .cornerRadius(7)
            }
            .buttonStyle(.plain)
            .help(setupReady ? "设备服务与 Apple ID 已就绪，点击查看初始化步骤" : "点击前往「设备与初始化」按 1 → 2 → 3 完成配置")

            Button {
                state.activeTab = .device
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(usbStatusColor)
                        .frame(width: 7, height: 7)
                    Text(usbStatusText)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(t.fg2)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(t.pill)
                .cornerRadius(7)
            }
            .buttonStyle(.plain)
            .help("点击查看 USB 与 SSH 设备连接设置")

            // 明暗主题切换
            Button {
                state.isDark.toggle()
            } label: {
                Image(systemName: state.isDark ? "sun.max" : "moon")
                    .font(.system(size: 13))
                    .foregroundColor(t.fg2)
                    .frame(width: 28, height: 28)
                    .background(t.pill)
                    .cornerRadius(7)
            }
            .buttonStyle(.plain)
            .help(state.isDark ? "切换到亮色主题" : "切换到暗色主题")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(t.card)
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let selected = state.activeTab == tab
        let badgeCount = (tab == .advanced) ? state.activeAdvancedBadges.count : 0

        return Button {
            state.activeTab = tab
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.icon)
                    .font(.system(size: 11.5))
                Text(tab.rawValue)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(t.accentFG)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(t.accent)
                        .cornerRadius(8)
                }
            }
            .foregroundColor(selected ? t.fg : t.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? t.card : Color.clear)
            .cornerRadius(6)
            .shadow(color: selected ? Color.black.opacity(state.isDark ? 0.25 : 0.06) : .clear, radius: 1, y: 1)
        }
        .buttonStyle(.plain)
    }

    private var usbStatusColor: Color {
        if usb.proxyRunning { return t.green }
        if !usb.devices.isEmpty { return t.accent }
        return t.faint
    }

    private var usbStatusText: String {
        if usb.proxyRunning { return "USB 已连" }
        if !usb.devices.isEmpty { return "检测到 iPhone" }
        return "离线模式"
    }

    // MARK: - 工作台（左：搜索与快捷，右：目标控制 + 实时日志）
    private var workspaceView: some View {
        HStack(alignment: .top, spacing: 14) {
            SearchPanel()
                .frame(minWidth: 340, idealWidth: 390, maxWidth: 430)
                .frame(maxHeight: .infinity)

            VStack(spacing: 12) {
                DumpPanel(query: $dumpQuery)
                logCard
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
    }

    // MARK: 右下：自适应高度日志面板 + 快捷结果条
    private var logCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("运行日志", systemImage: "terminal")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(t.fg)
                if state.isRunning {
                    Text("运行中…")
                        .font(.caption2)
                        .foregroundColor(t.accent)
                }
                Spacer()
                Button(copiedLogs ? "已复制" : "复制") {
                    state.copyLogs()
                    copiedLogs = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedLogs = false
                    }
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundColor(state.logLines.isEmpty ? t.faint : t.muted)
                .disabled(state.logLines.isEmpty)

                Button("清空") { state.clearLog() }
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundColor(state.logLines.isEmpty ? t.faint : t.muted)
                    .disabled(state.logLines.isEmpty)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    if state.logLines.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "terminal")
                                .font(.title2)
                                .foregroundColor(t.faint)
                            Text("在左侧搜索应用或上方输入目标，点击「一键下载并砸壳」查看实时输出")
                                .font(.caption)
                                .foregroundColor(t.muted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, minHeight: 160)
                        .padding(16)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(state.logLines) { line in
                                Text(line.text)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(logColor(line.kind))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                            }
                        }
                        .padding(10)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(t.card2)
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(t.line2))
                .onChange(of: state.logLines.count) { _ in
                    if let last = state.logLines.last {
                        withAnimation(.none) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }

            // 结果引导条（成功直接打开 Finder，失败直接给对应操作按钮）
            if let outcome = state.lastOutcome {
                outcomeBanner(outcome)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(t.card)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(t.line))
    }

    @ViewBuilder
    private func outcomeBanner(_ outcome: DecryptOutcome) -> some View {
        switch outcome {
        case .success(let outPath):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundColor(t.green)
                Text("已完成：\((outPath as NSString).lastPathComponent)")
                    .font(.caption.weight(.medium))
                    .foregroundColor(t.fg)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("在 Finder 中显示") {
                    state.revealOutput(path: outPath)
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(t.green)
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(t.green.opacity(0.12))
            .cornerRadius(7)

        case .failure(let title, let hint, let actionKind):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(t.red)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(t.red)
                    Text(hint)
                        .font(.system(size: 10.5))
                        .foregroundColor(t.muted)
                        .lineLimit(2)
                }
                Spacer()
                if let actionKind {
                    switch actionKind {
                    case .openBootstrap:
                        Button("打开终端初始化") { state.openBootstrap(reset: false) }
                            .font(.caption2).buttonStyle(.borderedProminent).tint(t.accent).controlSize(.small)
                    case .resetBootstrap:
                        Button("重置凭证") { state.openBootstrap(reset: true) }
                            .font(.caption2).buttonStyle(.borderedProminent).tint(t.amber).controlSize(.small)
                    case .openDeviceSettings:
                        Button("检查设备连接") { state.activeTab = .device }
                            .font(.caption2).buttonStyle(.borderedProminent).tint(t.accent).controlSize(.small)
                    case .switchToWorkspace:
                        Button("回工作台砸壳") {
                            state.activeTab = .workspace
                            dump.refresh()
                        }
                        .font(.caption2).buttonStyle(.borderedProminent).tint(t.green).controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(t.red.opacity(0.1))
            .cornerRadius(7)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else {
            return false
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            DispatchQueue.main.async {
                state.target = url.path
            }
        }
        return true
    }

    private func logColor(_ k: LogLine.Kind) -> Color {
        switch k {
        case .command: return t.accent
        case .success: return t.green
        case .error: return t.red
        case .warning: return t.amber
        case .normal: return t.fg2
        }
    }

    // MARK: - 底部状态栏
    private var footer: some View {
        let footerText: String = {
            if state.isRunning { return "正在执行砸壳任务，请勿关闭窗口" }
            if state.onDevice {
                return deviceStore.hasAppleAccount
                    ? "设备端模式就绪 · 保持越狱机 USB/SSH 在线即可一键砸壳"
                    : "设备端模式 · 请先在「设备与初始化」完成 Apple ID 登录并连好 SSH"
            }
            return deviceStore.hasCredential
                ? "离线模式就绪 · 日常砸壳无需连接手机"
                : "离线模式 · 需先提取离线凭证或勾选「设备端砸壳」"
        }()

        return HStack {
            Label(
                footerText,
                systemImage: state.isRunning ? "bolt.horizontal.circle" : "info.circle"
            )
            .font(.caption2)
            .foregroundColor(t.muted)

            Spacer()

            Text("引擎 \(state.engineVersion) · \((state.rootDir as NSString).abbreviatingWithTildeInPath)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(t.faint)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(t.card)
    }
}

// MARK: - 保留 MagpieGroupBox 供兼容使用
struct MagpieGroupBox: GroupBoxStyle {
    let theme: MagpieTheme
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            configuration.label
            configuration.content
        }
        .padding(12)
        .background(theme.card)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.line))
    }
}
