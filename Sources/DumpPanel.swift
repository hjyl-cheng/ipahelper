import SwiftUI

struct DumpPanel: View {
    @EnvironmentObject var dump: DumpManager
    @EnvironmentObject var usb: USBManager
    @EnvironmentObject var store: DeviceStore
    @EnvironmentObject var state: AppState
    @Environment(\.theme) var t

    @Binding var query: String

    private var missingSteps: [String] {
        dump.missingSetupSteps(usb: usb, store: store)
    }

    private var setupReady: Bool {
        missingSteps.isEmpty
    }

    private func log(_ msg: String, _ kind: LogLine.Kind) { state.appendStatus(msg, kind: kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "lock.open.fill").foregroundColor(t.green)
                Text("砸壳").font(.subheadline.weight(.semibold)).foregroundColor(t.fg)
                Spacer()
                serviceBadge
            }

            Text("输入应用名或 Bundle ID（手机上已装的会直接列出）。未安装时点下方按钮会自动在手机打开商店页，你点一下「获取」，装好即自动开始。")
                .font(.caption2).foregroundColor(t.muted)
                .fixedSize(horizontal: false, vertical: true)

            // 查询 / 选择
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption).foregroundColor(t.muted)
                TextField("名称或 Bundle ID，如：古籍 / com.imeanru.gujia", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit { submit() }
                if dump.apps.contains(where: { matches($0.name) }) || !query.isEmpty {
                    Button { submit() } label: { Image(systemName: "checkmark.circle") }
                        .buttonStyle(.plain).foregroundColor(dump.selected != nil && selectedMatchesQuery() ? t.green : t.muted)
                        .help("设为当前目标")
                }
                if !dump.apps.isEmpty {
                    Menu {
                        ForEach(dump.apps) { app in
                            Button("\(app.name)\(sizeSuffix(app))") {
                                dump.selected = app
                                query = app.name
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(dump.selected?.name ?? "\(dump.apps.count) 个已装")
                                .lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        .font(.caption2).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(dump.selected != nil ? t.sel : t.pill)
                        .cornerRadius(6)
                    }
                    .disabled(dump.busy)
                    Button { dump.refresh() } label: { Image(systemName: "arrow.clockwise").font(.caption2) }
                        .buttonStyle(.plain).foregroundColor(t.muted).disabled(dump.busy)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(t.pill)
            .cornerRadius(7)

            // 未完成 1→2→3 初始化时的门禁提示条
            if !setupReady {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption)
                        .foregroundColor(t.amber)
                    Text("请先完成初始化（缺少：\(missingSteps.joined(separator: " · "))）")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(t.amber)
                        .lineLimit(2)
                    Spacer()
                    Button("去完成 1→2→3") {
                        state.activeTab = .device
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(t.amber)
                    .controlSize(.small)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(t.amber.opacity(0.12))
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(t.amber.opacity(0.35)))
            }

            // 唯一的按钮（必须完成 1→2→3 才可点击）
            Button {
                submit()
            } label: {
                HStack(spacing: 6) {
                    if dump.busy { ProgressView().controlSize(.small) }
                    Image(systemName: setupReady ? (dump.selected != nil ? "hammer.fill" : "square.and.arrow.down.on.square") : "lock.fill")
                    Text(setupReady ? dump.buttonTitle(for: query) : "完成初始化 1→2→3 后方可砸壳")
                        .fontWeight(.medium)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(buttonColor).controlSize(.large)
            .disabled(!setupReady || !dump.canRun(query: query))

            // 状态行
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(dump.phase).font(.caption2).foregroundColor(t.fg2)
                if !dump.lastMessage.isEmpty {
                    Text("· \(dump.lastMessage)").font(.caption2).foregroundColor(t.muted).lineLimit(1)
                }
                Spacer()
            }

            if !dump.lastOutput.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(t.green).font(.caption2)
                    Text(dump.lastOutput)
                        .font(.caption2).foregroundColor(t.green).textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("打开") {
                        NSWorkspace.shared.open(URL(fileURLWithPath:
                            (dump.lastOutput as NSString).deletingLastPathComponent))
                    }.font(.caption2)
                }
            }
        }
        .padding(12)
        .background(t.card)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(t.line))
        .onAppear {
            dump.checkService()
            if dump.apps.isEmpty { dump.refresh() }
        }
    }

    // MARK: helpers

    private func submit() {
        guard setupReady else {
            state.activeTab = .device
            return
        }
        guard dump.canRun(query: query) else { return }
        let region = state.storefront.trimmingCharacters(in: .whitespaces)
        dump.runUnified(query: query, country: region.isEmpty ? "us" : region, log: log)
    }

    private func matches(_ name: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return !q.isEmpty && name.lowercased().contains(q)
    }

    private func selectedMatchesQuery() -> Bool {
        guard let s = dump.selected else { return false }
        return matches(s.name) || query.lowercased().contains(".")
    }

    private func sizeSuffix(_ app: DumpApp) -> String {
        guard let n = Int(app.sizeKB), n > 0 else { return "" }
        return " · \(n / 1024)MB"
    }

    private var buttonColor: Color {
        if !setupReady { return t.muted }
        if dump.busy { return t.accent.opacity(0.85) }
        return dump.selected != nil ? t.accent : t.amber
    }

    @ViewBuilder private var serviceBadge: some View {
        switch dump.serviceState {
        case 1:
            Label("服务在线", systemImage: "server.rack").font(.caption2).foregroundColor(t.green)
        case 0:
            Button("修复服务") { dump.ensureService(log: log) }
                .font(.caption2).tint(t.amber).disabled(dump.busy)
        default:
            Text("").font(.caption2)
        }
    }

    private var statusColor: Color {
        dump.busy ? t.amber : (dump.lastOutput.isEmpty ? t.muted : t.green)
    }
}
