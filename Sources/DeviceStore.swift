import Foundation
import Darwin

/// 设备配置 —— 直接读写 ipadecrypt 的 config.json 中 device 字段。
/// 字段与引擎源码 internal/config/config.go 的 Device / DeviceAuth 结构一一对应：
///   host / port / user / usb / udid
///   auth: { kind: password|key, password, keyPath, keyPassphrase }
struct DeviceConfig: Codable {
    var host: String?
    var port: Int?
    var user: String?
    var usb: Bool?
    var udid: String?
    var auth: Auth?

    struct Auth: Codable {
        var kind: String?          // "password" | "key"
        var password: String?
        var keyPath: String?
        var keyPassphrase: String?

        enum CodingKeys: String, CodingKey {
            case kind, password, keyPath, keyPassphrase
        }
    }

    enum CodingKeys: String, CodingKey {
        case host, port, user, usb, udid, auth
    }

    static func `default`() -> DeviceConfig {
        var d = DeviceConfig()
        d.host = ""
        d.port = 22
        d.user = "mobile"
        d.usb = false
        d.udid = ""
        d.auth = Auth(kind: "password", password: "", keyPath: "~/.ssh/id_ed25519", keyPassphrase: "")
        return d
    }

    var isConfigured: Bool {
        if usb == true { return true }
        return !(host?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
    }

    var summary: String {
        if usb == true {
            return "USB · 127.0.0.1:\(port ?? 2222) · \(user ?? "mobile")"
        }
        return "\(host ?? "未设置"):\(port ?? 22) · \(user ?? "mobile")"
    }
}

/// 负责把设备配置持久化到引擎配置文件，并检测凭证与连接状态
@MainActor
final class DeviceStore: ObservableObject {
    @Published var device: DeviceConfig
    @Published var configPath: String
    @Published var hasCredential = false
    @Published var hasAppleAccount = false
    @Published var appleEmail: String = ""
    @Published var lastMessage: String = ""
    @Published var lastMessageIsError = false
    @Published var isTestingConnection = false
    @Published var sshVerified = false

    private let fm = FileManager.default

    init(rootDir: String = "~/.ipadecrypt") {
        let expanded = (rootDir as NSString).expandingTildeInPath
        self.configPath = (expanded as NSString).appendingPathComponent("config.json")
        self.device = DeviceConfig.default()
        load()
        refreshStatus()
    }

    /// 联动高级设置里的配置目录
    func updateRootDir(_ rootDir: String) {
        let trimmed = rootDir.trimmingCharacters(in: .whitespaces)
        let base = trimmed.isEmpty ? "~/.ipadecrypt" : trimmed
        let expanded = (base as NSString).expandingTildeInPath
        let nextPath = (expanded as NSString).appendingPathComponent("config.json")
        guard nextPath != configPath else { return }
        configPath = nextPath
        device = DeviceConfig.default()
        load()
        refreshStatus()
    }

    /// 从 config.json 读 device 字段（不碰其它字段）
    func load() {
        guard let data = fm.contents(atPath: configPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dev = json["device"] as? [String: Any] else { return }
        var d = DeviceConfig.default()
        d.host = dev["host"] as? String ?? ""
        d.port = dev["port"] as? Int ?? ((dev["usb"] as? Bool == true) ? 2222 : 22)
        d.user = dev["user"] as? String ?? "mobile"
        d.usb = dev["usb"] as? Bool ?? false
        d.udid = dev["udid"] as? String ?? ""
        if let a = dev["auth"] as? [String: Any] {
            d.auth = DeviceConfig.Auth(
                kind: a["kind"] as? String ?? "password",
                password: a["password"] as? String ?? "",
                keyPath: a["keyPath"] as? String ?? "~/.ssh/id_ed25519",
                keyPassphrase: a["keyPassphrase"] as? String ?? ""
            )
        }
        device = d
    }

    /// 将 24 位无连字符的新款 iPhone UDID 规范为 8-16 格式（如 00008030-001D24EA01EB802E）
    static func normalizeUDID(_ raw: String?) -> String {
        let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count == 24, !s.contains("-"), s.allSatisfy({ $0.isHexDigit }) {
            let idx = s.index(s.startIndex, offsetBy: 8)
            return "\(s[..<idx])-\(s[idx...])"
        }
        return s
    }

    /// 把 device 字段写回 config.json；如果文件尚不存在就创建一个带 version 的最小骨架
    func save() {
        var json: [String: Any] = [:]
        if let data = fm.contents(atPath: configPath),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = obj
        } else {
            let dir = (configPath as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            json = ["version": 2]
        }
        let normalizedUDID = Self.normalizeUDID(device.udid)
        if !normalizedUDID.isEmpty {
            device.udid = normalizedUDID
        }
        var dev: [String: Any] = [:]
        if let h = device.host, !h.isEmpty { dev["host"] = h }
        if let p = device.port, p != 0 { dev["port"] = p }
        if let u = device.user, !u.isEmpty { dev["user"] = u }
        if device.usb == true {
            dev["usb"] = true
            if !normalizedUDID.isEmpty { dev["udid"] = normalizedUDID }
        }
        if let a = device.auth {
            var auth: [String: Any] = [:]
            if let k = a.kind, !k.isEmpty { auth["kind"] = k }
            if let pw = a.password, !pw.isEmpty { auth["password"] = pw }
            if a.kind == "key" {
                if let kp = a.keyPath, !kp.isEmpty { auth["keyPath"] = kp }
                if let kpp = a.keyPassphrase, !kpp.isEmpty { auth["keyPassphrase"] = kpp }
            }
            if !auth.isEmpty { dev["auth"] = auth }
        }
        json["device"] = dev
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: configPath), options: .atomic)
            lastMessageIsError = false
            lastMessage = "设备配置已保存"
        }
        refreshStatus()
    }

    /// 检测凭证与账号是否已就位
    func refreshStatus() {
        let root = (configPath as NSString).deletingLastPathComponent
        let credDir = (root as NSString).appendingPathComponent("credentials")
        let files = (try? fm.contentsOfDirectory(atPath: credDir)) ?? []
        hasCredential = files.contains { $0.hasSuffix(".bin") || $0.hasSuffix(".key") || $0.contains("cred") }
        if let data = fm.contents(atPath: configPath),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let apple = json["apple"] as? [String: Any],
           let email = apple["email"] as? String, !email.isEmpty {
            hasAppleAccount = true
            appleEmail = email
        } else {
            hasAppleAccount = false
            appleEmail = ""
        }
    }

    /// 保存配置并立即测试 SSH 连通性
    func saveAndTest() {
        save()
        testConnection()
    }

    /// 异步测试 TCP 连通性（支持 Wi-Fi 与 USB 本地转发端口，不阻塞主线程）
    func testConnection() {
        let isUSB = device.usb == true
        let targetHost = isUSB ? "127.0.0.1" : (device.host?.trimmingCharacters(in: .whitespaces) ?? "")
        let targetPort = device.port ?? (isUSB ? 2222 : 22)
        guard !targetHost.isEmpty else {
            lastMessageIsError = true
            lastMessage = "请先填写设备 IP 或主机名"
            return
        }

        isTestingConnection = true
        lastMessageIsError = false
        lastMessage = "正在探测 \(targetHost):\(targetPort)…"

        Task { [weak self] in
            // 真 SSH 探测：连上后读服务器 banner（SSH-2.0-...），读得到才算 sshd 真的活着。
            // 旧版用 nc -z 只测 TCP 端口，转发进程活着就会误报"已连接"，实际手机 sshd 可能已死。
            let result: (ok: Bool, banner: String?, errMsg: String?) = await Task.detached {
                let sock = socket(AF_INET, SOCK_STREAM, 0)
                guard sock >= 0 else { return (false, nil, "无法创建 socket") }
                var addr = sockaddr_in()
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = in_port_t(UInt16(targetPort).bigEndian)
                let hostPtr = targetHost.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
                guard hostPtr == 1 else {
                    close(sock)
                    return (false, nil, "主机名解析失败（仅支持 IP）")
                }
                var timeout = timeval(tv_sec: 3, tv_usec: 0)
                withUnsafePointer(to: &timeout) { ptr in
                    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
                }
                let connected = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        connect(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                    }
                }
                guard connected else {
                    close(sock); return (false, nil, "TCP 连接失败")
                }
                var buf = [CChar](repeating: 0, count: 256)
                let n = recv(sock, &buf, 255, 0)
                close(sock)
                if n > 0 {
                    let banner = String(cString: buf)
                    return (banner.hasPrefix("SSH-"), banner.trimmingCharacters(in: .newlines), nil)
                }
                return (false, nil, "端口开着但无 SSH 响应（sshd 可能已崩溃，请重新越狱）")
            }.value

            guard let self else { return }
            self.isTestingConnection = false
            if let errMsg = result.errMsg {
                self.sshVerified = false
                self.lastMessageIsError = true
                self.lastMessage = "✗ 测试失败: \(errMsg)"
            } else if result.ok {
                self.sshVerified = true
                self.lastMessageIsError = false
                self.lastMessage = "✓ SSH 在线: \(result.banner ?? "SSH-2.0")"
            } else {
                self.sshVerified = false
                self.lastMessageIsError = true
                self.lastMessage = "✗ \(targetHost):\(targetPort) 无 SSH 响应，请重新越狱"
            }
        }
    }

    /// 清空本机设备配置（不影响 Apple 账号和凭证）
    func clearDevice() {
        device = DeviceConfig.default()
        var json: [String: Any] = [:]
        if let data = fm.contents(atPath: configPath),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = obj
        }
        json.removeValue(forKey: "device")
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: configPath), options: .atomic)
        }
        sshVerified = false
        lastMessageIsError = false
        lastMessage = "设备配置已清除"
        refreshStatus()
    }
}
