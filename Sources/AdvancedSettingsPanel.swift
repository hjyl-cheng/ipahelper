import SwiftUI

struct AdvancedSettingsPanel: View {
    @EnvironmentObject var state: AppState
    @Environment(\.theme) var t

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 顶部说明与重置
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("高级砸壳参数")
                        .font(.headline)
                        .foregroundColor(t.fg)
                    Text("以下选项直接对应 ipadecrypt 命令行参数，互斥开关会自动联动取消冲突项。")
                        .font(.caption2)
                        .foregroundColor(t.muted)
                }
                Spacer()
                if !state.activeAdvancedBadges.isEmpty {
                    Text("已自定义 \(state.activeAdvancedBadges.count) 项")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(t.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(t.accentSoft)
                        .cornerRadius(10)
                }
                Button("恢复默认") {
                    state.resetAdvancedOptions()
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .disabled(state.activeAdvancedBadges.isEmpty)
            }

            // 中间三组卡片并排，零滚动
            HStack(alignment: .top, spacing: 14) {
                // 组 1：设备与卸载策略
                optionCard(title: "设备与卸载策略", icon: "iphone") {
                    optionToggle("强制设备端砸壳", flag: "--on-device", hint: "跳过离线解密，直接在越狱机上砸壳", isOn: $state.onDevice)
                    optionToggle("禁止回退设备", flag: "--no-on-device", hint: "仅离线解密，失败也不连接手机", isOn: $state.noOnDevice)
                    Divider().background(t.line2)
                    optionToggle("砸壳后保留 App", flag: "--no-uninstall", hint: "设备端砸壳结束后不卸载临时安装的 App", isOn: $state.noUninstall)
                    optionToggle("始终卸载 App", flag: "--force-uninstall", hint: "无论之前是否已安装，结束后强制卸载", isOn: $state.forceUninstall)
                }

                // 组 2：包体与校验
                optionCard(title: "包体与校验", icon: "checkmark.shield") {
                    optionToggle("保留 Watch App", flag: "--keep-watch", hint: "不移除 IPA 内的 Apple Watch 伴生应用", isOn: $state.keepWatch)
                    optionToggle("跳过 App 扩展", flag: "--skip-appex", hint: "跳过插件与小组件解密，提速排障", isOn: $state.skipAppex)
                    optionToggle("放宽设备类型", flag: "--patch-device-type", hint: "修补 Info.plist 支持更多设备安装", isOn: $state.patchDeviceType)
                    Divider().background(t.line2)
                    optionToggle("额外逐字节校验", flag: "--extra-verify", hint: "输出前做更严格的解密完整性校验", isOn: $state.extraVerify)
                    optionToggle("跳过校验", flag: "--no-verify", hint: "不校验脱壳结果，速度最快", isOn: $state.noVerify)
                }

                // 组 3：日志与环境
                optionCard(title: "日志与环境", icon: "terminal") {
                    optionToggle("详细日志", flag: "--verbose", hint: "打印详细步骤与调试信息（默认开启）", isOn: $state.verbose)
                    optionToggle("隐藏敏感信息", flag: "--redact", hint: "脱敏账号邮箱、路径等隐私字段", isOn: $state.redact)

                    Divider().background(t.line2)

                    labeledInput("商店地区 (--storefront)", placeholder: "US / 143441（默认 US）", text: $state.storefront)
                    labeledInput("指定版本 ID (--external-version-id)", placeholder: "留空下载最新版", text: $state.versionId)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("配置目录 (--root-dir)").font(.caption2).foregroundColor(t.muted)
                            Spacer()
                            if state.rootDir != "~/.ipadecrypt" {
                                Button("恢复默认") { state.rootDir = "~/.ipadecrypt" }
                                    .font(.system(size: 10))
                                    .buttonStyle(.plain)
                                    .foregroundColor(t.accent)
                            }
                        }
                        TextField("~/.ipadecrypt", text: $state.rootDir)
                            .textFieldStyle(.plain)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(t.fg)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(t.pill)
                            .cornerRadius(6)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            // 底部实时命令预览
            VStack(alignment: .leading, spacing: 4) {
                Text("当前参数命令预览")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(t.muted)
                Text(commandPreview)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(t.accent)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(t.card2)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(t.line))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var commandPreview: String {
        var parts = ["ipadecrypt", "decrypt", state.target.isEmpty ? "<目标应用>" : state.target]
        parts += ["-o", (state.derivedOutputPath() as NSString).abbreviatingWithTildeInPath]
        if state.onDevice { parts.append("--on-device") }
        if state.noOnDevice { parts.append("--no-on-device") }
        if state.noUninstall { parts.append("--no-uninstall") }
        if state.forceUninstall { parts.append("--force-uninstall") }
        if state.keepWatch { parts.append("--keep-watch") }
        if state.skipAppex { parts.append("--skip-appex") }
        if state.extraVerify { parts.append("--extra-verify") }
        if state.noVerify { parts.append("--no-verify") }
        if state.patchDeviceType { parts.append("--patch-device-type") }
        if state.verbose { parts.append("--verbose") }
        if state.redact { parts.append("--redact") }
        if !state.storefront.trimmingCharacters(in: .whitespaces).isEmpty {
            parts += ["--storefront", state.storefront.trimmingCharacters(in: .whitespaces)]
        }
        if !state.versionId.trimmingCharacters(in: .whitespaces).isEmpty {
            parts += ["--external-version-id", state.versionId.trimmingCharacters(in: .whitespaces)]
        }
        let rd = state.rootDir.trimmingCharacters(in: .whitespaces)
        if !rd.isEmpty && rd != "~/.ipadecrypt" {
            parts += ["--root-dir", rd]
        }
        return "$ " + parts.joined(separator: " ")
    }

    private func optionCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(t.fg)
            content()
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(t.card)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(t.line))
    }

    private func optionToggle(_ title: String, flag: String, hint: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundColor(t.fg)
                    Text(flag)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(t.accent)
                }
                Text(hint)
                    .font(.system(size: 10))
                    .foregroundColor(t.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func labeledInput(_ label: String, placeholder: String, text: Binding<String>) -> some View {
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
}
