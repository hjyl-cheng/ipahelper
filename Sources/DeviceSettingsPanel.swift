import SwiftUI

struct DeviceSettingsPanel: View {
    @EnvironmentObject var store: DeviceStore
    @EnvironmentObject var usb: USBManager
    @EnvironmentObject var dump: DumpManager
    @EnvironmentObject var state: AppState
    @Environment(\.theme) var t

    @State private var showPassword = false
    @State private var showAdvancedSSH = false
    @State private var showLegacyTools = false

    private var step1Done: Bool {
        store.sshVerified || (usb.proxyRunning && store.device.isConfigured && !(store.device.auth?.password ?? "").isEmpty)
    }

    private var step2Done: Bool {
        dump.serviceState == 1
    }

    private var step3Done: Bool {
        dump.ipatoolLoggedIn
    }

    private var completedSteps: Int {
        (step1Done ? 1 : 0) + (step2Done ? 1 : 0) + (step3Done ? 1 : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部总览与进度栏
            headerBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            ScrollView {
                VStack(spacing: 12) {
                    step1Card
                    step2Card
                    step3Card
                    legacySection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            refreshAll()
        }
    }

    // MARK: - 顶部向导总览
    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("设备初始化向导（按 1 → 2 → 3 顺序操作）")
                    .font(.headline)
                    .foregroundColor(t.fg)
                Text("软件已内置 USB 转发、手机端解密服务与下载引擎；新电脑 / 新手机按下面 3 步完成一次配置即可使用。")
                    .font(.caption2)
                    .foregroundColor(t.muted)
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(completedSteps == 3 ? t.green : t.amber)
                    .frame(width: 7, height: 7)
                Text("进度 \(completedSteps) / 3")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(completedSteps == 3 ? t.green : t.fg2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(t.pill)
            .cornerRadius(12)

            Button {
                refreshAll()
            } label: {
                Label("刷新状态", systemImage: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.bordered)

            if completedSteps == 3 {
                Button {
                    state.activeTab = .workspace
                } label: {
                    Label("去工作台砸壳", systemImage: "arrow.right.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(t.green)
            }
        }
    }

    // MARK: - 步骤 1：手机装 OpenSSH + 连接 USB 与 SSH
    private var step1Card: some View {
        VStack(alignment: .leading, spacing: 11) {
            stepHeader(
                number: 1,
                title: "手机安装 OpenSSH 并连接 USB / SSH",
                done: step1Done,
                badge: store.sshVerified ? "SSH 已连通" : (usb.proxyRunning ? "USB 已转发 · 待测 SSH" : "待连接")
            )

            // 手机端必须准备的事项
            HStack(spacing: 14) {
                prereqPill("1. 越狱环境", detail: "Dopamine / palera1n 无根越狱")
                prereqPill("2. Sileo 装 OpenSSH", detail: "必装，用于连接手机")
                prereqPill("3. 数据线连 Mac", detail: "解锁并在手机点「信任此电脑」")
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.pill.opacity(0.65))
            .cornerRadius(8)

            // USB 自动连接操作行
            HStack(spacing: 8) {
                Button {
                    usb.autoConnect(deviceStore: store) { msg, kind in
                        state.appendStatus(msg, kind: kind)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if usb.autoConnectBusy { ProgressView().controlSize(.small) }
                        Image(systemName: "cable.connector")
                        Text(usb.autoConnectBusy ? "连接中…" : "① 检测并自动连接 USB")
                            .fontWeight(.medium)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(t.accent)
                .font(.caption)
                .disabled(usb.autoConnectBusy || usb.devices.isEmpty)

                Button("刷新设备") { usb.refreshDevices() }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .disabled(usb.autoConnectBusy)

                Button("检测信任") { usb.checkTrust() }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .disabled(usb.devices.isEmpty || usb.autoConnectBusy)

                if usb.trustState == "待信任" {
                    Button("等待信任弹窗") {
                        usb.waitForTrust(seconds: 60) { msg, kind in
                            state.appendStatus(msg, kind: kind)
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .tint(t.amber)
                    .disabled(usb.autoConnectBusy)
                }

                if usb.proxyRunning {
                    Button("断开转发") { usb.stopProxy() }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .tint(t.red)
                }

                Spacer()

                HStack(spacing: 5) {
                    Circle().fill(trustColor).frame(width: 7, height: 7)
                    Text(usb.devices.isEmpty ? "未检测到 USB 设备" : "\(usb.devices.count) 台设备 · \(usb.trustState)")
                        .font(.caption2)
                        .foregroundColor(usb.devices.isEmpty ? t.muted : t.fg2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(t.pill)
                .cornerRadius(10)
            }

            if let dev = usb.devices.first {
                HStack(spacing: 8) {
                    if !usb.deviceName.isEmpty {
                        Text("\(usb.deviceName) (iOS \(usb.iosVersion))")
                            .font(.caption2.weight(.medium))
                            .foregroundColor(t.green)
                    }
                    Text("UDID: \(dev.UDID)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(t.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if !usb.lastMessage.isEmpty {
                        Text("· \(usb.lastMessage)")
                            .font(.caption2)
                            .foregroundColor(usb.trustState == "待信任" ? t.amber : t.muted)
                            .lineLimit(1)
                    }
                }
            } else if !usb.lastMessage.isEmpty {
                Text(usb.lastMessage)
                    .font(.caption2)
                    .foregroundColor(t.amber)
            }

            Divider().background(t.line2)

            // SSH 账号密码 + 保存并测试
            HStack(alignment: .bottom, spacing: 10) {
                labeledField("SSH 用户名（mobile 或 root）", text: Binding(
                    get: { store.device.user ?? "mobile" },
                    set: { store.device.user = $0 }
                ), placeholder: "mobile")
                .frame(width: 175)

                if store.device.auth?.kind == "key" {
                    labeledField("私钥路径", text: Binding(
                        get: { store.device.auth?.keyPath ?? "" },
                        set: { store.device.auth?.keyPath = $0 }
                    ), placeholder: "~/.ssh/id_ed25519")
                } else {
                    secureField("SSH 密码（默认 alpine 或越狱时设置的密码）", text: Binding(
                        get: { store.device.auth?.password ?? "" },
                        set: {
                            if store.device.auth == nil {
                                store.device.auth = DeviceConfig.Auth(kind: "password", password: $0, keyPath: "", keyPassphrase: "")
                            } else {
                                store.device.auth?.password = $0
                            }
                        }
                    ))
                }

                Button {
                    store.saveAndTest()
                } label: {
                    HStack(spacing: 5) {
                        if store.isTestingConnection { ProgressView().controlSize(.small) }
                        Image(systemName: "checkmark.shield")
                        Text("保存并测试 SSH")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(step1Done ? t.green : t.accent)
                .font(.caption)
                .disabled(store.isTestingConnection)

                Button {
                    showAdvancedSSH.toggle()
                } label: {
                    Text(showAdvancedSSH ? "收起高级" : "Wi-Fi / 高级")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }

            if !store.lastMessage.isEmpty {
                Text(store.lastMessage)
                    .font(.caption2)
                    .foregroundColor(store.lastMessageIsError ? t.red : t.green)
            }

            if showAdvancedSSH {
                advancedSSHSection
            }
        }
        .padding(14)
        .background(t.card)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(step1Done ? t.green.opacity(0.45) : t.line))
    }

    private var advancedSSHSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().background(t.line2)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("连接方式").font(.caption2).foregroundColor(t.muted)
                    Picker("", selection: Binding(
                        get: { store.device.usb == true },
                        set: { isUSB in
                            store.device.usb = isUSB
                            if isUSB && (store.device.port == nil || store.device.port == 22) {
                                store.device.port = 2222
                            } else if !isUSB && store.device.port == 2222 {
                                store.device.port = 22
                            }
                        }
                    )) {
                        Text("本机转发 / Wi-Fi IP").tag(false)
                        Text("USB 直连模式").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("认证方式").font(.caption2).foregroundColor(t.muted)
                    Picker("", selection: Binding(
                        get: { store.device.auth?.kind ?? "password" },
                        set: {
                            if store.device.auth == nil {
                                store.device.auth = DeviceConfig.Auth(kind: $0, password: "", keyPath: "~/.ssh/id_ed25519", keyPassphrase: "")
                            } else {
                                store.device.auth?.kind = $0
                            }
                        }
                    )) {
                        Text("密码").tag("password")
                        Text("SSH 密钥").tag("key")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
            }

            HStack(spacing: 10) {
                if store.device.usb == true {
                    labeledField("设备 UDID（留空自动）", text: Binding(
                        get: { store.device.udid ?? "" },
                        set: { store.device.udid = $0 }
                    ), placeholder: "自动识别或手动填写")
                } else {
                    labeledField("主机 IP（USB 转发时固定 127.0.0.1）", text: Binding(
                        get: { store.device.host ?? "" },
                        set: { store.device.host = $0 }
                    ), placeholder: "127.0.0.1 或 192.168.x.x")
                }

                labeledField("端口", text: Binding(
                    get: { String(store.device.port ?? (store.device.usb == true ? 2222 : 22)) },
                    set: { store.device.port = Int($0) }
                ), placeholder: "2222")
                .frame(width: 82)

                if store.device.auth?.kind == "key" {
                    secureField("密钥口令 / sudo 密码", text: Binding(
                        get: { store.device.auth?.password ?? "" },
                        set: { store.device.auth?.password = $0 }
                    ))
                }

                Button("清除设备配置") { store.clearDevice() }
                    .buttonStyle(.bordered)
                    .font(.caption)
                    .padding(.top, 14)
            }
        }
    }

    // MARK: - 步骤 2：一键安装手机端解密服务 unfaird
    private var step2Card: some View {
        VStack(alignment: .leading, spacing: 10) {
            stepHeader(
                number: 2,
                title: "一键安装手机端砸壳服务（unfaird）",
                done: step2Done,
                badge: dump.serviceState == 1 ? "服务运行中" : (dump.serviceState == 0 ? "未安装或未运行" : "检测中…")
            )

            Text("砸壳核心服务包（unfaird-rootless.deb）已内置在桌面软件中，无需自己在手机上找插件。完成第 1 步后，点下方按钮即可自动推送安装并启动（每台手机只需安装一次；解密时手机需保持 16GB 以上剩余空间）。")
                .font(.caption2)
                .foregroundColor(t.muted)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    // 先把当前表单里的 SSH 配置保存下来，确保 dumptool 读到最新密码
                    store.save()
                    dump.ensureService { msg, kind in
                        state.appendStatus(msg, kind: kind)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if dump.busy { ProgressView().controlSize(.small) }
                        Image(systemName: step2Done ? "arrow.triangle.2.circlepath" : "arrow.down.circle.fill")
                        Text(dump.busy ? dump.phase : (step2Done ? "重新检查 / 修复服务" : "② 一键安装手机端服务"))
                            .fontWeight(.medium)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(step2Done ? t.green : t.accent)
                .font(.caption)
                .disabled(dump.busy)

                Button("检测服务状态") {
                    dump.checkService()
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .disabled(dump.busy)

                Spacer()

                if !dump.lastMessage.isEmpty {
                    Text(dump.lastMessage)
                        .font(.caption2)
                        .foregroundColor(step2Done ? t.green : t.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(14)
        .background(t.card)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(step2Done ? t.green.opacity(0.45) : t.line))
    }

    // MARK: - 步骤 3：登录 Apple ID（用于下载未安装 App）
    private var step3Card: some View {
        VStack(alignment: .leading, spacing: 10) {
            stepHeader(
                number: 3,
                title: "登录 Apple ID（App Store 自动下载加密包）",
                done: step3Done,
                badge: step3Done ? "已登录 · \(dump.ipatoolEmail)" : "未登录（必做）"
            )

            Text("必须先在终端完成一次 Apple ID 登录（推荐美区账号，支持双重认证 2FA；软件已默认美区且内置本地国家代码表）。步骤 1 → 2 → 3 全部打钩后，工作台「一键砸壳」按钮会自动解锁。")
                .font(.caption2)
                .foregroundColor(t.muted)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    state.openIPAToolLogin()
                } label: {
                    Label(step3Done ? "切换 / 重新登录 Apple ID" : "③ 打开终端登录 Apple ID", systemImage: "person.badge.key.fill")
                        .fontWeight(.medium)
                }
                .buttonStyle(.borderedProminent)
                .tint(step3Done ? t.green : t.accent)
                .font(.caption)

                Button("刷新登录状态") {
                    dump.checkIPAToolAuth()
                }
                .font(.caption)
                .buttonStyle(.bordered)

                if step3Done {
                    Button("退出账号") {
                        dump.logoutIPATool { msg, kind in
                            state.appendStatus(msg, kind: kind)
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .tint(t.red)
                }

                Spacer()
            }
        }
        .padding(14)
        .background(t.card)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(step3Done ? t.green.opacity(0.45) : t.line))
    }

    // MARK: - 折叠：兼容旧引擎工具（不影响主流程）
    private var legacySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showLegacyTools.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showLegacyTools ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text("高级 / 兼容旧版 ipadecrypt 引擎凭证（普通使用无需操作）")
                        .font(.caption2)
                    Spacer()
                    if store.hasAppleAccount {
                        Text("旧引擎账号: \(store.appleEmail)")
                            .font(.caption2)
                            .foregroundColor(t.muted)
                    }
                }
                .foregroundColor(t.muted)
            }
            .buttonStyle(.plain)

            if showLegacyTools {
                HStack(spacing: 8) {
                    Button("ipadecrypt 终端初始化") { state.openBootstrap(reset: false) }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    Button("重置旧凭证") { state.openBootstrap(reset: true) }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    Button("刷新 TestFlight") { state.openTestFlight() }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    Spacer()
                    Text((store.configPath as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(t.faint)
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(t.card2)
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(t.line2))
    }

    // MARK: - 辅助组件

    private func refreshAll() {
        usb.refreshDevices()
        store.refreshStatus()
        dump.checkService()
        dump.checkIPAToolAuth()
    }

    private func stepHeader(number: Int, title: String, done: Bool, badge: String) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(done ? t.green : t.accent)
                    .frame(width: 24, height: 24)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                } else {
                    Text("\(number)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(t.accentFG)
                }
            }

            Text("步骤 \(number) · \(title)")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(t.fg)

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: done ? "checkmark.circle.fill" : "clock")
                    .font(.caption2)
                    .foregroundColor(done ? t.green : t.amber)
                Text(badge)
                    .font(.caption2.weight(.medium))
                    .foregroundColor(done ? t.green : t.amber)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((done ? t.green : t.amber).opacity(0.12))
            .cornerRadius(10)
        }
    }

    private func prereqPill(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundColor(t.fg2)
            Text(detail)
                .font(.system(size: 10))
                .foregroundColor(t.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var trustColor: Color {
        if usb.devices.isEmpty { return t.faint }
        switch usb.trustState {
        case "已信任": return t.green
        case "待信任": return t.amber
        default: return t.accent
        }
    }

    private func labeledField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2).foregroundColor(t.muted)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(t.fg)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(t.pill)
                .cornerRadius(6)
        }
    }

    private func secureField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2).foregroundColor(t.muted)
            HStack {
                if showPassword {
                    TextField("alpine", text: text)
                        .textFieldStyle(.plain)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(t.fg)
                } else {
                    SecureField("••••••••", text: text)
                        .textFieldStyle(.plain)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(t.fg)
                }
                Button { showPassword.toggle() } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .font(.caption)
                        .foregroundColor(t.muted)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(t.pill)
            .cornerRadius(6)
        }
    }
}
