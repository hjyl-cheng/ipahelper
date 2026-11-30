import SwiftUI

struct SearchPanel: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var dump: DumpManager
    @EnvironmentObject var usb: USBManager
    @EnvironmentObject var store: DeviceStore
    @Environment(\.theme) var t

    private var setupReady: Bool {
        dump.isSetupComplete(usb: usb, store: store)
    }
    @State private var keyword = ""
    @State private var country = "us"
    @State private var results: [AppStoreSearch.Result] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var selectedID: Int?
    @State private var hasSearched = false

    private let countries = [
        ("us", "美国"), ("cn", "大陆"), ("hk", "香港"), ("tw", "台湾"),
        ("jp", "日本"), ("kr", "韩国"), ("sg", "新加坡"), ("gb", "英国")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 顶部标题
            HStack(spacing: 8) {
                Label("应用商店搜索", systemImage: "storefront")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(t.fg)
                Spacer()
                if hasSearched && !results.isEmpty {
                    Text("\(results.count) 个结果")
                        .font(.caption2)
                        .foregroundColor(t.muted)
                    Button("清空") {
                        keyword = ""
                        results = []
                        errorMessage = nil
                        hasSearched = false
                    }
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundColor(t.accent)
                }
            }

            // 搜索栏
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundColor(t.muted)
                    TextField("搜索 App 名称，回车查找…", text: $keyword)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundColor(t.fg)
                        .onSubmit { performSearch() }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                            results = []
                            errorMessage = nil
                            hasSearched = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundColor(t.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(t.pill)
                .cornerRadius(7)

                Picker("", selection: $country) {
                    ForEach(countries, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden()
                .frame(width: 68)
                .pickerStyle(.menu)

                Button {
                    performSearch()
                } label: {
                    if isSearching {
                        ProgressView().controlSize(.small).frame(width: 34)
                    } else {
                        Text("搜索").font(.caption.weight(.medium)).frame(width: 34)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(t.accent)
                .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
            }

            if let err = errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(t.amber)
                    Text(err).font(.caption).foregroundColor(t.muted)
                }
                .padding(.horizontal, 4)
            }

            // 主体内容：仅列表内部滚动，固定撑满左栏高度
            if !results.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(results) { app in
                            AppResultRow(
                                app: app,
                                isSelected: selectedID == app.trackId,
                                isBusy: !setupReady || state.isRunning || dump.busy,
                                onSelect: { fillTarget(app) },
                                onQuickDecrypt: { startImmediate(app) }
                            )
                            .contextMenu {
                                Button("填入目标框") { fillTarget(app) }
                                Button("立即下载并砸壳") { startImmediate(app) }
                                    .disabled(!setupReady || state.isRunning || dump.busy)
                                Divider()
                                Button("复制 Bundle ID") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(app.bundleId ?? "\(app.trackId)", forType: .string)
                                }
                                if let url = URL(string: "https://apps.apple.com/app/id\(app.trackId)") {
                                    Button("在浏览器打开 App Store") { NSWorkspace.shared.open(url) }
                                }
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(t.card2)
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(t.line2))
            } else {
                emptyQuickView
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(t.card)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(t.line))
    }

    // MARK: 未搜索时的快捷视图（最近记录 + 常用应用）
    private var emptyQuickView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !state.recentTargets.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("最近砸壳记录")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(t.muted)

                        ForEach(state.recentTargets) { item in
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.caption)
                                    .foregroundColor(t.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.displayName ?? item.target)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(t.fg)
                                        .lineLimit(1)
                                    if item.displayName != nil {
                                        Text(item.target)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(t.muted)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Button("填入") {
                                    state.target = item.target
                                }
                                .font(.caption2)
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("砸壳") {
                                    guard setupReady else { state.activeTab = .device; return }
                                    dump.runUnified(query: item.target, country: country, log: { msg, kind in state.appendStatus(msg, kind: kind) })
                                }
                                .font(.caption2)
                                .buttonStyle(.borderedProminent)
                                .tint(t.accent)
                                .controlSize(.small)
                                .disabled(!setupReady || state.isRunning || dump.busy)
                                .help(setupReady ? "直接下载并砸壳" : "请先在「设备与初始化」完成步骤 1 → 2 → 3")

                                Button {
                                    state.removeRecent(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9))
                                        .foregroundColor(t.faint)
                                }
                                .buttonStyle(.plain)
                                .help("移除此记录")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(t.pill.opacity(0.65))
                            .cornerRadius(7)
                        }
                    }
                }

                if state.recentTargets.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 22))
                            .foregroundColor(t.faint)
                        Text("输入应用名称或关键词，回车搜索 App Store")
                            .font(.caption)
                            .foregroundColor(t.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }

                HStack(spacing: 6) {
                    Image(systemName: "lightbulb")
                        .foregroundColor(t.amber)
                    Text("提示：搜索默认美区且走 Apple 公开接口，单击填入右侧，完成初始化 1→2→3 后可直接点「砸壳」。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption2)
                .foregroundColor(t.muted)
                .padding(.top, 2)
            }
            .padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(t.card2)
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(t.line2))
    }

    private func performSearch() {
        let q = keyword.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        isSearching = true
        hasSearched = true
        errorMessage = nil
        results = []
        Task {
            do {
                let found = try await AppStoreSearch.search(term: q, country: country)
                await MainActor.run {
                    results = found
                    if found.isEmpty { errorMessage = "没有找到匹配的应用，试试切换地区或更换关键词" }
                    isSearching = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isSearching = false
                }
            }
        }
    }

    private func fillTarget(_ app: AppStoreSearch.Result) {
        selectedID = app.trackId
        state.target = app.bundleId ?? "\(app.trackId)"
    }

    private func startImmediate(_ app: AppStoreSearch.Result) {
        guard setupReady else {
            state.activeTab = .device
            return
        }
        selectedID = app.trackId
        let id = app.bundleId ?? "\(app.trackId)"
        dump.runUnified(query: id, country: country, log: { msg, kind in state.appendStatus(msg, kind: kind) })
    }
}

/// 单条搜索结果行（单击填入，右侧按钮或双击直接开始砸壳）
struct AppResultRow: View {
    let app: AppStoreSearch.Result
    let isSelected: Bool
    let isBusy: Bool
    let onSelect: () -> Void
    let onQuickDecrypt: () -> Void

    @Environment(\.theme) var t
    @StateObject private var iconCache = IconCache.shared
    @State private var icon: NSImage?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if let img = icon {
                    Image(nsImage: img)
                        .resizable()
                        .frame(width: 38, height: 38)
                        .cornerRadius(8)
                } else {
                    Image(systemName: "app.dashed")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 38, height: 38)
                        .foregroundColor(t.faint)
                        .onAppear { loadIcon() }
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(app.trackName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(t.fg)
                        .lineLimit(1)
                    if let v = app.version {
                        Text("v\(v)")
                            .font(.system(size: 10))
                            .foregroundColor(t.muted)
                    }
                }
                Text(app.bundleId ?? "ID: \(app.trackId)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(t.accent)
                    .lineLimit(1)
                Text(app.artistName)
                    .font(.system(size: 10))
                    .foregroundColor(t.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("砸壳") {
                onQuickDecrypt()
            }
            .font(.caption2.weight(.medium))
            .buttonStyle(.borderedProminent)
            .tint(t.accent)
            .controlSize(.small)
            .disabled(isBusy)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 7)
        .background(isSelected ? t.sel : (isHovered ? t.pill.opacity(0.6) : Color.clear))
        .cornerRadius(7)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) {
            if !isBusy { onQuickDecrypt() } else { onSelect() }
        }
        .onTapGesture { onSelect() }
    }

    private func loadIcon() {
        guard let u = app.artworkUrl60 else { return }
        let url = AppStoreSearch.biggerIcon(from: u)
        Task {
            let img = await iconCache.load(urlString: url)
            await MainActor.run { icon = img }
        }
    }
}
