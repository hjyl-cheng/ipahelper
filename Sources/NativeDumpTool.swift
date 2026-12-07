import Foundation
import Darwin

/// 纯 Swift 原生砸壳工具链（彻底替代 dumptool.py，零 python3 / Xcode CLT 依赖）
final class NativeDumpTool {
    static let shared = NativeDumpTool()

    struct ResultDict {
        let ok: Bool
        let message: String?
        let data: [String: Any]
    }

    private struct DevSSHConfig {
        var host: String
        var port: Int
        var user: String
        var authKind: String
        var password: String
        var keyPath: String
    }

    private let relayLock = NSLock()
    private let unfairdRelay = USBMuxRelay()
    private var unfairdLocalPort: UInt16 = 6347

    private static let defaultCountry = "us"
    private static let fallbackCountries = ["us", "cn", "hk", "tw", "jp", "kr", "sg", "gb", "ca", "au"]
    private static let storefrontToCountry: [String: String] = [
        "143441": "us", "143465": "cn", "143463": "hk", "143470": "tw",
        "143462": "jp", "143466": "kr", "143464": "sg", "143444": "gb",
        "143455": "ca", "143460": "au", "143443": "de", "143442": "fr",
        "143450": "it", "143454": "es", "143452": "nl", "143459": "ch",
        "143456": "se", "143446": "be", "143445": "at", "143447": "fi",
        "143448": "gr", "143449": "ie", "143451": "lu", "143453": "pt",
        "143457": "no", "143458": "dk", "143461": "nz", "143467": "in",
        "143468": "mx", "143469": "ru", "143471": "vn", "143472": "za",
        "143473": "my", "143474": "ph", "143475": "th", "143476": "id",
        "143477": "il", "143478": "pl", "143479": "sa", "143480": "tr",
        "143481": "ae", "143482": "hu", "143483": "cl", "143484": "np",
        "143486": "qa", "143487": "ro", "143489": "cz", "143491": "is",
        "143492": "ua", "143493": "kw", "143494": "hr", "143497": "sk",
        "143499": "si", "143503": "br", "143505": "ar", "143501": "co",
        "143507": "pe", "143515": "mo", "143516": "eg", "143561": "ng"
    ]

    private init() {}

    // MARK: - 路径定位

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

    static var unfairdDebPath: String {
        if let bundled = Bundle.main.path(forResource: "unfaird-rootless", ofType: "deb") {
            return bundled
        }
        return Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("Build/unfaird-rootless.deb").path
    }

    private var configPath: String {
        NSString(string: "~/.ipadecrypt/config.json").expandingTildeInPath
    }

    private var askpassPath: String {
        NSString(string: "~/.ipadecrypt/.askpass").expandingTildeInPath
    }

    // MARK: - SSH / SCP 基础封装（兼容 root 免 sudo 与 mobile sudo）

    private func loadDevConfig() -> DevSSHConfig {
        let fm = FileManager.default
        guard let data = fm.contents(atPath: configPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = json["device"] as? [String: Any] else {
            return DevSSHConfig(host: "127.0.0.1", port: 2222, user: "mobile", authKind: "password", password: "", keyPath: "")
        }
        let auth = d["auth"] as? [String: Any] ?? [:]
        let isUSB = (d["usb"] as? Bool) == true
        let rawHost = (d["host"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let host = isUSB ? "127.0.0.1" : (rawHost.isEmpty ? "127.0.0.1" : rawHost)
        let port = (d["port"] as? Int) ?? (isUSB ? 2222 : 22)
        let rawUser = (d["user"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let user = rawUser.isEmpty ? "mobile" : rawUser
        let kind = (auth["kind"] as? String) ?? "password"
        let pwd = (auth["password"] as? String) ?? ""
        let keyPath = (auth["keyPath"] as? String) ?? ""
        return DevSSHConfig(host: host, port: port, user: user, authKind: kind, password: pwd, keyPath: keyPath)
    }

    private func writeAskpass(_ password: String) {
        let dir = (askpassPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let safe = password.replacingOccurrences(of: "'", with: "'\\''")
        let content = "#!/bin/sh\nprintf '%s\\n' '\(safe)'\n"
        try? content.write(toFile: askpassPath, atomically: true, encoding: .utf8)
        chmod(askpassPath, 0o700)
    }

    private func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func rootShCommand(_ inner: String, dev: DevSSHConfig) -> String {
        let pathPrefix = "export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin; "
        let full = pathPrefix + inner
        if dev.user.lowercased() == "root" {
            // root 用户直接执行，无需 sudo（兼容精简越狱环境）
            return "sh -c \(shellQuote(full))"
        }
        let safePwd = dev.password.replacingOccurrences(of: "'", with: "'\\''")
        return "printf '%s\\n' '\(safePwd)' | sudo -S sh -c \(shellQuote(full)) 2>/dev/null"
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeoutSec: TimeInterval = 120
    ) -> (code: Int32, stdout: String, stderr: String, timedOut: Bool) {
        let task = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        if let env = environment {
            task.environment = env
        }
        task.standardOutput = outPipe
        task.standardError = errPipe
        task.standardInput = FileHandle.nullDevice

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()

        do {
            try task.run()
        } catch {
            return (-1, "", error.localizedDescription, false)
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let waitSem = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in waitSem.signal() }
        let waitRes = waitSem.wait(timeout: .now() + timeoutSec)
        var timedOut = false
        if waitRes == .timedOut {
            timedOut = true
            task.terminate()
            _ = waitSem.wait(timeout: .now() + 2)
        }
        _ = group.wait(timeout: .now() + 3)

        let stdout = String(data: outData, encoding: .utf8) ?? String(decoding: outData, as: UTF8.self)
        let stderr = String(data: errData, encoding: .utf8) ?? String(decoding: errData, as: UTF8.self)
        return (timedOut ? -9 : task.terminationStatus, stdout, stderr, timedOut)
    }

    private func sshEnvironment(dev: DevSSHConfig) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if dev.authKind != "key" {
            writeAskpass(dev.password)
            env["SSH_ASKPASS"] = askpassPath
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = ":0"
        }
        return env
    }

    private func sshAuthArgs(dev: DevSSHConfig) -> [String] {
        var args = [
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", "ConnectTimeout=10"
        ]
        if dev.authKind == "key", !dev.keyPath.isEmpty {
            let expanded = (dev.keyPath as NSString).expandingTildeInPath
            args += ["-i", expanded, "-o", "BatchMode=yes"]
        } else {
            args += ["-o", "PreferredAuthentications=password", "-o", "PubkeyAuthentication=no"]
        }
        return args
    }

    private func runSSH(_ remoteCmd: String, timeoutSec: TimeInterval = 90) -> (code: Int32, stdout: String, stderr: String) {
        let dev = loadDevConfig()
        let env = sshEnvironment(dev: dev)
        let args = sshAuthArgs(dev: dev) + ["-p", "\(dev.port)", "\(dev.user)@\(dev.host)", remoteCmd]
        let r = runProcess(executable: "/usr/bin/ssh", arguments: args, environment: env, timeoutSec: timeoutSec)
        let filteredErr = r.stderr
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty && !$0.contains("Warning:") && !$0.contains("Connection to 127") }
            .joined(separator: "\n")
        return (r.code, r.stdout, r.timedOut ? "SSH 执行超时" : filteredErr)
    }

    private func scpPull(remotePath: String, localPath: String, timeoutSec: TimeInterval = 300) -> (Bool, String) {
        let dev = loadDevConfig()
        let env = sshEnvironment(dev: dev)
        let args = sshAuthArgs(dev: dev) + ["-P", "\(dev.port)", "\(dev.user)@\(dev.host):\(remotePath)", localPath]
        let r = runProcess(executable: "/usr/bin/scp", arguments: args, environment: env, timeoutSec: timeoutSec)
        return (r.code == 0, String((r.timedOut ? "SCP 拉取超时" : r.stderr).prefix(300)))
    }

    private func scpPush(localPath: String, remotePath: String, timeoutSec: TimeInterval = 180) -> (Bool, String) {
        let dev = loadDevConfig()
        let env = sshEnvironment(dev: dev)
        let args = sshAuthArgs(dev: dev) + ["-P", "\(dev.port)", localPath, "\(dev.user)@\(dev.host):\(remotePath)"]
        let r = runProcess(executable: "/usr/bin/scp", arguments: args, environment: env, timeoutSec: timeoutSec)
        return (r.code == 0, String((r.timedOut ? "SCP 推送超时" : r.stderr).prefix(300)))
    }

    // MARK: - unfaird 6347 中继与健康检查

    private func checkHealthOnPort(_ port: UInt16, timeoutSec: TimeInterval = 4) -> (Bool, [String: Any]?, String) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else {
            return (false, nil, "invalid url")
        }
        var req = URLRequest(url: url, timeoutInterval: timeoutSec)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        var parsed: [String: Any]?
        var errMsg = ""

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSec
        cfg.timeoutIntervalForResource = timeoutSec
        let session = URLSession(configuration: cfg)
        session.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err {
                errMsg = err.localizedDescription
                return
            }
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                errMsg = "非 200 响应"
                return
            }
            ok = true
            parsed = obj
        }.resume()
        _ = sem.wait(timeout: .now() + timeoutSec + 1)
        session.invalidateAndCancel()
        return (ok, parsed, errMsg)
    }

    @discardableResult
    private func ensureUnfairdRelay() -> UInt16 {
        relayLock.lock()
        let currentPort = unfairdLocalPort
        let alreadyRunning = unfairdRelay.isRunning
        relayLock.unlock()

        if alreadyRunning && checkHealthOnPort(currentPort, timeoutSec: 3).0 {
            return currentPort
        }
        if checkHealthOnPort(6347, timeoutSec: 2).0 {
            relayLock.lock()
            unfairdLocalPort = 6347
            relayLock.unlock()
            return 6347
        }

        relayLock.lock()
        defer { relayLock.unlock() }
        // deviceID 传 nil：每次 accept 动态连接当前 USB 设备，抗重插设备号漂移
        if let bound = unfairdRelay.start(deviceID: nil, preferredPort: 6347, remotePort: 6347, fallbackAnyPort: true) {
            unfairdLocalPort = bound
            return bound
        }
        return unfairdLocalPort
    }

    func health() -> (ok: Bool, info: [String: Any]?, error: String) {
        let port = ensureUnfairdRelay()
        return checkHealthOnPort(port, timeoutSec: 5)
    }

    // MARK: - 设备端已装 App 枚举 & 提取

    func listInstalledApps() -> ResultDict {
        let script = """
        for d in /var/containers/Bundle/Application/*/; do \
        app=$(ls "$d" 2>/dev/null | grep "\\.app$" | head -1); \
        [ -z "$app" ] && continue; \
        [ -d "$d$app/SC_Info" ] || continue; \
        sz=$(du -sk "$d$app" 2>/dev/null | cut -f1); \
        printf "%s\\t%s\\t%s\\n" "${app%.app}" "$sz" "$d"; done
        """
        let r = runSSH(script, timeoutSec: 60)
        var apps: [[String: String]] = []
        for line in r.stdout.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t").map(String.init)
            if parts.count >= 3, !parts[0].isEmpty {
                apps.append(["name": parts[0], "sizeKB": parts[1], "containerDir": parts[2]])
            }
        }
        apps.sort { ($0["name"] ?? "").lowercased() < ($1["name"] ?? "").lowercased() }
        if apps.isEmpty && r.code != 0 {
            let msg = r.stderr.isEmpty ? "设备上未发现带 SC_Info 的应用（请确认 SSH 已连通）" : String(r.stderr.prefix(200))
            return ResultDict(ok: false, message: "枚举失败: \(msg)", data: [:])
        }
        return ResultDict(ok: true, message: nil, data: ["apps": apps])
    }

    func extractApp(appName: String, destDir: String) -> ResultDict {
        let findCmd = "find /var/containers/Bundle/Application -maxdepth 2 -name \(shellQuote("\(appName).app")) -type d | head -1"
        let r1 = runSSH(findCmd, timeoutSec: 30)
        let appdirRemote = r1.stdout
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last ?? ""
        guard appdirRemote.hasSuffix(".app") else {
            return ResultDict(ok: false, message: "在设备上找不到 \(appName).app（可能已卸载或 SSH 未连上）", data: [:])
        }
        let container = (appdirRemote as NSString).deletingLastPathComponent
        let tag = String(UUID().uuidString.prefix(8)).lowercased()
        let remoteTar = "/var/tmp/_iph_\(tag).tar"
        let dev = loadDevConfig()
        let packInner = "cd \(shellQuote(container)) && tar -cf \(remoteTar) \(shellQuote("\(appName).app")) && chmod 666 \(remoteTar) && ls -l \(remoteTar)"
        let r2 = runSSH(rootShCommand(packInner, dev: dev), timeoutSec: 180)
        if (r2.stdout + r2.stderr).contains("No such file") || r2.code != 0 {
            let msg = String((r2.stderr.isEmpty ? r2.stdout : r2.stderr).prefix(200))
            return ResultDict(ok: false, message: "打包失败: \(msg)", data: [:])
        }

        let fm = FileManager.default
        try? fm.createDirectory(atPath: destDir, withIntermediateDirectories: true)
        let localTar = (destDir as NSString).appendingPathComponent("_\(tag).tar")
        let (pullOK, pullMsg) = scpPull(remotePath: remoteTar, localPath: localTar, timeoutSec: 300)
        _ = runSSH("rm -f \(remoteTar)", timeoutSec: 15)
        guard pullOK else {
            return ResultDict(ok: false, message: "回传失败: \(pullMsg)", data: [:])
        }

        let stageDir = (destDir as NSString).appendingPathComponent("_stage_\(tag)")
        defer {
            try? fm.removeItem(atPath: localTar)
            try? fm.removeItem(atPath: stageDir)
        }
        try? fm.createDirectory(atPath: stageDir, withIntermediateDirectories: true)

        let untar = runProcess(executable: "/usr/bin/tar", arguments: ["-xf", localTar, "-C", stageDir], timeoutSec: 180)
        guard untar.code == 0 else {
            return ResultDict(ok: false, message: "本地解包失败: \(String(untar.stderr.prefix(200)))", data: [:])
        }

        let extractedApp = (stageDir as NSString).appendingPathComponent("\(appName).app")
        guard fm.fileExists(atPath: extractedApp) else {
            return ResultDict(ok: false, message: "本地解包后找不到 \(appName).app", data: [:])
        }
        let payloadDir = (stageDir as NSString).appendingPathComponent("Payload")
        try? fm.createDirectory(atPath: payloadDir, withIntermediateDirectories: true)
        let movedApp = (payloadDir as NSString).appendingPathComponent("\(appName).app")
        do {
            try fm.moveItem(atPath: extractedApp, toPath: movedApp)
        } catch {
            return ResultDict(ok: false, message: "整理 Payload 失败: \(error.localizedDescription)", data: [:])
        }

        let ipaPath = (destDir as NSString).appendingPathComponent("\(appName)-encrypted.ipa")
        try? fm.removeItem(atPath: ipaPath)

        // 使用 macOS 原生 /usr/bin/zip 打包（-1 轻压缩，速度快）
        let zipCmd = "cd \(shellQuote(stageDir)) && /usr/bin/zip -q -1 -r \(shellQuote(ipaPath)) Payload"
        let zipRes = runProcess(executable: "/bin/sh", arguments: ["-c", zipCmd], timeoutSec: 300)
        guard zipRes.code == 0, fm.fileExists(atPath: ipaPath) else {
            return ResultDict(ok: false, message: "压缩 IPA 失败: \(String(zipRes.stderr.prefix(200)))", data: [:])
        }
        let sizeMB = fileSizeMB(ipaPath)
        return ResultDict(ok: true, message: nil, data: ["ipa": ipaPath, "sizeMB": sizeMB])
    }

    // MARK: - 流式上传并调用 unfaird 解密

    private func connectLocalTCP(port: UInt16, timeoutSec: Int) -> Int32? {
        USBMux.ensureSigPipeIgnored()
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        USBMux.setNoSigPipe(fd: fd)
        USBMux.setTimeout(fd: fd, seconds: timeoutSec)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private func readHTTPResponse(fd: Int32) throws -> (status: Int, body: Data) {
        var raw = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        let sep = Data("\r\n\r\n".utf8)
        var headerRange: Range<Data.Index>?

        while headerRange == nil {
            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.recv(fd, base, ptr.count, 0)
            }
            if n > 0 {
                raw.append(contentsOf: buf[0..<n])
                headerRange = raw.range(of: sep)
                if raw.count > 256 * 1024 && headerRange == nil {
                    throw NSError(domain: "IPAHelper", code: 1, userInfo: [NSLocalizedDescriptionKey: "HTTP 响应头异常过大"])
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                throw NSError(domain: "IPAHelper", code: 2, userInfo: [NSLocalizedDescriptionKey: "Remote end closed connection without response"])
            }
        }

        guard let hRange = headerRange else {
            throw NSError(domain: "IPAHelper", code: 2, userInfo: [NSLocalizedDescriptionKey: "响应头不完整"])
        }
        let headStr = String(data: raw[..<hRange.lowerBound], encoding: .utf8) ?? ""
        let lines = headStr.components(separatedBy: "\r\n")
        let statusLine = lines.first ?? ""
        let statusParts = statusLine.split(separator: " ")
        let statusCode = statusParts.count >= 2 ? (Int(statusParts[1]) ?? 0) : 0

        var contentLength: Int?
        var isChunked = false
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
                if key == "content-length" {
                    contentLength = Int(val)
                } else if key == "transfer-encoding" && val.contains("chunked") {
                    isChunked = true
                }
            }
        }

        var body = Data(raw[hRange.upperBound...])
        if let expected = contentLength {
            while body.count < expected {
                let n = buf.withUnsafeMutableBytes { ptr -> Int in
                    guard let base = ptr.baseAddress else { return -1 }
                    return Darwin.recv(fd, base, min(ptr.count, expected - body.count), 0)
                }
                if n > 0 {
                    body.append(contentsOf: buf[0..<n])
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            return (statusCode, body)
        }

        // Connection: close 或 chunked，读到 EOF
        while true {
            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.recv(fd, base, ptr.count, 0)
            }
            if n > 0 {
                body.append(contentsOf: buf[0..<n])
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        if isChunked {
            body = decodeChunked(body)
        }
        return (statusCode, body)
    }

    private func decodeChunked(_ data: Data) -> Data {
        var result = Data()
        var idx = data.startIndex
        let crlf = Data("\r\n".utf8)
        while idx < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: idx..<data.endIndex) else { break }
            let sizeStr = (String(data: data[idx..<lineEnd.lowerBound], encoding: .ascii) ?? "")
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(sizeStr, radix: 16), chunkSize > 0 else { break }
            let dataStart = lineEnd.upperBound
            let dataEnd = dataStart + chunkSize
            guard dataEnd <= data.endIndex else { break }
            result.append(data[dataStart..<dataEnd])
            idx = dataEnd + 2
        }
        return result
    }

    private func uploadAndDecrypt(ipaPath: String, port: UInt16, timeoutSec: Int = 900) throws -> [String: Any] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: ipaPath),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value, fileSize > 0 else {
            throw NSError(domain: "IPAHelper", code: 3, userInfo: [NSLocalizedDescriptionKey: "IPA 文件不存在或为空"])
        }
        guard let fh = FileHandle(forReadingAtPath: ipaPath) else {
            throw NSError(domain: "IPAHelper", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法读取 IPA 文件"])
        }
        defer { try? fh.close() }

        let boundary = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var fname = (ipaPath as NSString).lastPathComponent
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        if !fname.lowercased().hasSuffix(".ipa") {
            fname += ".ipa"
        }

        let partHead = Data((
            "--\(boundary)\r\n" +
            "Content-Disposition: form-data; name=\"ipa\"; filename=\"\(fname)\"\r\n" +
            "Content-Type: application/octet-stream\r\n\r\n"
        ).utf8)
        let partTail = Data("\r\n--\(boundary)--\r\n".utf8)
        let totalLen = Int64(partHead.count) + fileSize + Int64(partTail.count)

        let httpHead = Data((
            "POST /api/v1/decrypt HTTP/1.1\r\n" +
            "Host: 127.0.0.1:\(port)\r\n" +
            "Content-Type: multipart/form-data; boundary=\(boundary)\r\n" +
            "Content-Length: \(totalLen)\r\n" +
            "Connection: close\r\n\r\n"
        ).utf8)

        guard let fd = connectLocalTCP(port: port, timeoutSec: timeoutSec) else {
            throw NSError(domain: "IPAHelper", code: 5, userInfo: [NSLocalizedDescriptionKey: "连接本地中继 127.0.0.1:\(port) 失败"])
        }
        defer { Darwin.close(fd) }

        guard USBMux.sendAll(fd: fd, data: httpHead),
              USBMux.sendAll(fd: fd, data: partHead) else {
            throw NSError(domain: "IPAHelper", code: 6, userInfo: [NSLocalizedDescriptionKey: "发送上传请求头失败"])
        }

        while true {
            let chunk = fh.readData(ofLength: 65536)
            if chunk.isEmpty { break }
            guard USBMux.sendAll(fd: fd, data: chunk) else {
                throw NSError(domain: "IPAHelper", code: 7, userInfo: [NSLocalizedDescriptionKey: "上传 IPA 数据流中断"])
            }
        }

        guard USBMux.sendAll(fd: fd, data: partTail) else {
            throw NSError(domain: "IPAHelper", code: 8, userInfo: [NSLocalizedDescriptionKey: "发送上传结束边界失败"])
        }

        let (status, body) = try readHTTPResponse(fd: fd)
        if status < 200 || status >= 300 {
            var detail = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let reason = obj["reason"] as? String, !reason.isEmpty {
                detail = reason
            }
            throw NSError(domain: "IPAHelper", code: status, userInfo: [
                NSLocalizedDescriptionKey: "HTTP \(status): \(String(detail.prefix(300)))"
            ])
        }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw NSError(domain: "IPAHelper", code: 9, userInfo: [NSLocalizedDescriptionKey: "服务端返回非 JSON 响应"])
        }
        return obj
    }

    private func downloadFile(from url: URL, to localPath: String, timeoutSec: TimeInterval = 900) throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSec
        cfg.timeoutIntervalForResource = timeoutSec
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let sem = DispatchSemaphore(value: 0)
        var capturedError: Error?
        let fm = FileManager.default
        let partPath = localPath + ".part"
        try? fm.removeItem(atPath: partPath)

        session.downloadTask(with: url) { tmpURL, resp, err in
            defer { sem.signal() }
            if let err {
                capturedError = err
                return
            }
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                capturedError = NSError(domain: "IPAHelper", code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"
                ])
                return
            }
            guard let tmpURL else {
                capturedError = NSError(domain: "IPAHelper", code: -1, userInfo: [NSLocalizedDescriptionKey: "空下载响应"])
                return
            }
            do {
                try fm.moveItem(atPath: tmpURL.path, toPath: partPath)
            } catch {
                capturedError = error
            }
        }.resume()
        _ = sem.wait(timeout: .now() + timeoutSec + 5)

        if let err = capturedError {
            try? fm.removeItem(atPath: partPath)
            throw err
        }
        try? fm.removeItem(atPath: localPath)
        try fm.moveItem(atPath: partPath, toPath: localPath)
    }

    func decryptIPA(ipaPath: String, outIPA: String) -> ResultDict {
        let port = ensureUnfairdRelay()
        let h = checkHealthOnPort(port, timeoutSec: 5)
        guard h.0 else {
            return ResultDict(ok: false, message: "设备端 unfaird 服务未运行（可在「设备与初始化」步骤 2 一键安装/修复）: \(h.2)", data: [:])
        }

        let resp: [String: Any]
        do {
            resp = try uploadAndDecrypt(ipaPath: ipaPath, port: port, timeoutSec: 900)
        } catch {
            return ResultDict(ok: false, message: "上传/解密请求失败: \(String(error.localizedDescription.prefix(240)))", data: [:])
        }

        let exitInfo = resp["exit"] as? [String: Any] ?? [:]
        let code = (exitInfo["code"] as? Int) ?? -1
        if code != 0 {
            let stderr = String(((exitInfo["stderr"] as? String) ?? "").suffix(400))
            let stdout = String(((exitInfo["stdout"] as? String) ?? "").suffix(400))
            return ResultDict(ok: false, message: "设备端解密失败 code=\(code): \(stderr) | \(stdout)", data: [:])
        }

        guard let dl = exitInfo["download_url"] as? String, !dl.isEmpty,
              let dlURL = URL(string: "http://127.0.0.1:\(port)\(dl)") else {
            return ResultDict(ok: false, message: "响应缺少 download_url", data: [:])
        }

        let parentDir = (outIPA as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
        do {
            try downloadFile(from: dlURL, to: outIPA, timeoutSec: 900)
        } catch {
            return ResultDict(ok: false, message: "下载成品失败: \(String(error.localizedDescription.prefix(200)))", data: [:])
        }

        let fixedCount = fixResidualCryptID(inIPA: outIPA)
        let sizeMB = fileSizeMB(outIPA)
        return ResultDict(ok: true, message: nil, data: [
            "output": outIPA,
            "sizeMB": sizeMB,
            "cryptidFixed": fixedCount
        ])
    }

    // MARK: - 清 FAT 残留 cryptid（仅在确实修改时才重打包，不膨胀原包体积）

    private func clearCryptIDInMachO(_ data: inout Data) -> Int {
        guard data.count >= 32 else { return 0 }
        func readU32BE(_ off: Int) -> UInt32 {
            data.withUnsafeBytes { $0.load(fromByteOffset: off, as: UInt32.self).bigEndian }
        }
        func readU32LE(_ off: Int) -> UInt32 {
            data.withUnsafeBytes { $0.load(fromByteOffset: off, as: UInt32.self).littleEndian }
        }
        func readU64BE(_ off: Int) -> UInt64 {
            data.withUnsafeBytes { $0.load(fromByteOffset: off, as: UInt64.self).bigEndian }
        }

        let magicBE = readU32BE(0)
        var slices: [(Int, Int)] = []
        if magicBE == 0xCAFEBABE {
            let n = Int(readU32BE(4))
            for i in 0..<min(n, 16) {
                let off = 8 + i * 20
                guard off + 20 <= data.count else { break }
                let fo = Int(readU32BE(off + 8))
                let sz = Int(readU32BE(off + 12))
                slices.append((fo, sz))
            }
        } else if magicBE == 0xCAFEBABF {
            let n = Int(readU32BE(4))
            for i in 0..<min(n, 16) {
                let off = 8 + i * 32
                guard off + 32 <= data.count else { break }
                let fo = Int(readU64BE(off + 8))
                let sz = Int(readU64BE(off + 16))
                slices.append((fo, sz))
            }
        } else if magicBE == 0xCFFAEDFE || magicBE == 0xCEFAEDFE {
            slices.append((0, data.count))
        } else {
            return 0
        }

        var fixed = 0
        for (fo, sz) in slices {
            guard fo >= 0, fo + 32 <= data.count else { continue }
            let smagic = readU32BE(fo)
            let headerSize: Int
            if smagic == 0xCFFAEDFE {
                headerSize = 32
            } else if smagic == 0xCEFAEDFE {
                headerSize = 28
            } else {
                continue
            }
            let ncmds = Int(readU32LE(fo + 16))
            var pos = fo + headerSize
            let limit = min(data.count, fo + sz)
            for _ in 0..<ncmds {
                guard pos + 8 <= limit else { break }
                let cmd = readU32LE(pos)
                let cmdSize = Int(readU32LE(pos + 4))
                guard cmdSize >= 8 else { break }
                if (cmd == 0x21 || cmd == 0x2C), pos + 20 <= limit {
                    let cryptID = readU32LE(pos + 16)
                    if cryptID != 0 {
                        var zero: UInt32 = 0
                        data.replaceSubrange((pos + 16)..<(pos + 20), with: Data(bytes: &zero, count: 4))
                        fixed += 1
                    }
                }
                pos += cmdSize
            }
        }
        return fixed
    }

    private func fixResidualCryptID(inIPA ipaPath: String) -> Int {
        let fm = FileManager.default
        let tmpDir = NSTemporaryDirectory() + "iph_fix_" + UUID().uuidString.prefix(8)
        defer { try? fm.removeItem(atPath: tmpDir) }
        try? fm.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)

        let unzip = runProcess(executable: "/usr/bin/unzip", arguments: ["-q", ipaPath, "-d", tmpDir], timeoutSec: 180)
        guard unzip.code == 0 else { return 0 }

        var totalFixed = 0
        if let enumerator = fm.enumerator(atPath: tmpDir) {
            for case let rel as String in enumerator {
                let full = (tmpDir as NSString).appendingPathComponent(rel)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue else { continue }
                guard let fh = FileHandle(forReadingAtPath: full) else { continue }
                let head = fh.readData(ofLength: 4)
                try? fh.close()
                guard head.count == 4 else { continue }
                let magic = head.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
                if magic == 0xCAFEBABE || magic == 0xCAFEBABF || magic == 0xCFFAEDFE || magic == 0xCEFAEDFE {
                    if var bin = try? Data(contentsOf: URL(fileURLWithPath: full)) {
                        let n = clearCryptIDInMachO(&bin)
                        if n > 0 {
                            try? bin.write(to: URL(fileURLWithPath: full), options: .atomic)
                            totalFixed += n
                        }
                    }
                }
            }
        }

        // 未发现任何残留 cryptid 时，直接保留原 IPA，无需重新打包
        guard totalFixed > 0 else { return 0 }

        let fixedZip = ipaPath + ".fix.ipa"
        try? fm.removeItem(atPath: fixedZip)
        let zipCmd = "cd \(shellQuote(tmpDir)) && /usr/bin/zip -q -1 -r \(shellQuote(fixedZip)) ."
        let z = runProcess(executable: "/bin/sh", arguments: ["-c", zipCmd], timeoutSec: 300)
        if z.code == 0 && fm.fileExists(atPath: fixedZip) {
            try? fm.removeItem(atPath: ipaPath)
            try? fm.moveItem(atPath: fixedZip, toPath: ipaPath)
        } else {
            try? fm.removeItem(atPath: fixedZip)
        }
        return totalFixed
    }

    // MARK: - 本地国家码表 + App ID 解析 + ipatool 下载

    static func normalizeCountry(_ raw: String?) -> String {
        let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return defaultCountry }
        let head = s.split(separator: "-").first.map(String.init)?
            .split(separator: ",").first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if let mapped = storefrontToCountry[head] {
            return mapped
        }
        if head.count == 2, head.allSatisfy({ $0.isLetter && $0.isASCII }) {
            return head.lowercased()
        }
        return defaultCountry
    }

    private func countryCandidates(preferred: String?) -> [String] {
        let first = Self.normalizeCountry(preferred)
        var list = [first]
        for c in Self.fallbackCountries where !list.contains(c) {
            list.append(c)
        }
        return list
    }

    static func extractNumericAppID(_ term: String) -> String? {
        let s = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty && s.allSatisfy(\.isNumber) {
            return s
        }
        if s.lowercased().hasPrefix("id") {
            let rest = String(s.dropFirst(2))
            if !rest.isEmpty && rest.allSatisfy(\.isNumber) { return rest }
        }
        if let range = s.range(of: #"/id(\d+)"#, options: .regularExpression) {
            let matched = String(s[range]).dropFirst(3)
            return String(matched)
        }
        return nil
    }

    private func httpGetJSON(_ urlString: String, timeoutSec: TimeInterval = 15) -> [String: Any]? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeoutSec)
        req.setValue("IPAHelper", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var result: [String: Any]?
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSec
        cfg.timeoutIntervalForResource = timeoutSec
        let session = URLSession(configuration: cfg)
        session.dataTask(with: req) { data, _, _ in
            defer { sem.signal() }
            if let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                result = obj
            }
        }.resume()
        _ = sem.wait(timeout: .now() + timeoutSec + 1)
        session.invalidateAndCancel()
        return result
    }

    func resolveAppID(term: String, country: String? = nil) -> (appId: String?, country: String, bundleId: String?) {
        if let direct = Self.extractNumericAppID(term) {
            return (direct, Self.normalizeCountry(country), nil)
        }
        let qRaw = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = qRaw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? qRaw
        let isBundle = qRaw.contains(".") && !qRaw.contains(" ") && !qRaw.hasPrefix("http")

        for cc in countryCandidates(preferred: country) {
            if isBundle {
                let url = "https://itunes.apple.com/lookup?bundleId=\(q)&country=\(cc)&entity=software"
                if let data = httpGetJSON(url),
                   let results = data["results"] as? [[String: Any]] {
                    for item in results {
                        if let tid = item["trackId"] as? NSNumber {
                            return (tid.stringValue, cc, (item["bundleId"] as? String) ?? qRaw)
                        }
                    }
                }
            } else {
                let url = "https://itunes.apple.com/search?term=\(q)&country=\(cc)&entity=software&limit=8"
                if let data = httpGetJSON(url),
                   var results = (data["results"] as? [[String: Any]])?.filter({ $0["trackId"] != nil }),
                   !results.isEmpty {
                    let t = qRaw.lowercased()
                    results.sort { a, b in
                        func rank(_ r: [String: Any]) -> Int {
                            let bid = ((r["bundleId"] as? String) ?? "").lowercased()
                            let name = ((r["trackName"] as? String) ?? "").lowercased()
                            if bid == t { return 0 }
                            if name == t { return 1 }
                            if name.contains(t) { return 2 }
                            return 3
                        }
                        return rank(a) < rank(b)
                    }
                    if let top = results.first, let tid = top["trackId"] as? NSNumber {
                        return (tid.stringValue, cc, top["bundleId"] as? String)
                    }
                }
            }
        }
        return (nil, Self.normalizeCountry(country), nil)
    }

    func downloadEncryptedIPA(term: String, destDir: String, country: String? = nil) -> ResultDict {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: destDir, withIntermediateDirectories: true)
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = String(trimmed.map { ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") ? $0 : "_" })
        let ipaPath = (destDir as NSString).appendingPathComponent("\(safe).ipa")

        if let attrs = try? fm.attributesOfItem(atPath: ipaPath),
           let sz = (attrs[.size] as? NSNumber)?.int64Value, sz > 1_048_576 {
            return ResultDict(ok: true, message: nil, data: [
                "ipa": ipaPath,
                "cached": true,
                "sizeMB": fileSizeMB(ipaPath)
            ])
        }

        let ipatool = Self.ipatoolPath
        guard fm.isExecutableFile(atPath: ipatool) else {
            return ResultDict(ok: false, message: "未找到内置 ipatool 下载组件", data: [:])
        }

        let resolved = resolveAppID(term: trimmed, country: country)
        let idArgs = resolved.appId != nil
            ? ["--app-id", resolved.appId!]
            : ["--bundle-identifier", trimmed]

        var lastErr = ""
        for attempt in 1...6 {
            try? fm.removeItem(atPath: ipaPath)
            let args = ["--non-interactive", "--format", "json", "download"] + idArgs + ["--purchase", "--output", ipaPath]
            let r = runProcess(executable: ipatool, arguments: args, timeoutSec: 1800)
            let outLines = r.stdout.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let errLines = r.stderr.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

            var parsed: [String: Any] = [:]
            for line in outLines.reversed() {
                if let d = line.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    parsed = obj
                    break
                }
            }

            if (parsed["success"] as? Bool) == true, fm.fileExists(atPath: ipaPath) {
                return ResultDict(ok: true, message: nil, data: [
                    "ipa": ipaPath,
                    "purchased": parsed["purchased"] ?? false,
                    "sizeMB": fileSizeMB(ipaPath),
                    "appId": resolved.appId ?? "",
                    "country": resolved.country,
                    "attempts": attempt
                ])
            }
            if r.timedOut {
                lastErr = "下载超时"
            } else {
                let tail = (outLines.isEmpty ? errLines : outLines).suffix(3).joined(separator: "\n")
                lastErr = (parsed["error"] as? String) ?? (tail.isEmpty ? "exit=\(r.code)" : tail)
            }

            // 识别 Apple 机器同步/登录失效或未置备错误：立即中止无意义重试并重置坏掉的 anisette 缓存
            let lowerErr = lastErr.lowercased()
            if lowerErr.contains("amd-action:") || lowerErr.contains("authentication machine action")
                || lowerErr.contains("password token is expired") || lowerErr.contains("sign-in required")
                || lowerErr.contains("not provisioned") || lowerErr.contains("ipatool auth login") {
                resetIPAToolMachineState(clearAccount: true)
                return ResultDict(
                    ok: false,
                    message: "Apple ID 未登录或机器凭证已过期（\(String(lastErr.prefix(100)))），请前往「设备与初始化」步骤 3 点击「打开终端登录 Apple ID」重新登录",
                    data: ["authExpired": true]
                )
            }

            if attempt < 6 {
                Thread.sleep(forTimeInterval: TimeInterval(min(2 * attempt, 10)))
            }
        }
        return ResultDict(ok: false, message: "下载失败(重试6次): \(String(lastErr.prefix(300)))", data: [:])
    }

    func openShopOnDevice(term: String, country: String? = nil) -> ResultDict {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        var results: [[String: Any]] = []
        var usedCC = Self.normalizeCountry(country)

        for cc in countryCandidates(preferred: country) {
            let url = "https://itunes.apple.com/search?term=\(q)&country=\(cc)&entity=software&limit=8"
            if let data = httpGetJSON(url, timeoutSec: 20),
               let cand = (data["results"] as? [[String: Any]])?.filter({ ($0["trackViewUrl"] as? String) != nil }),
               !cand.isEmpty {
                results = cand
                usedCC = cc
                break
            }
        }
        guard !results.isEmpty else {
            return ResultDict(ok: false, message: "没有搜到 «\(trimmed)» 的应用", data: [:])
        }
        let t = trimmed.lowercased()
        results.sort { a, b in
            func rank(_ r: [String: Any]) -> Int {
                let bid = ((r["bundleId"] as? String) ?? "").lowercased()
                let name = ((r["trackName"] as? String) ?? "").lowercased()
                if bid == t { return 0 }
                if name.contains(t) { return 1 }
                return 2
            }
            return rank(a) < rank(b)
        }
        let top = results[0]
        let view = (top["trackViewUrl"] as? String) ?? ""
        let name = (top["trackName"] as? String) ?? trimmed
        let bundle = (top["bundleId"] as? String) ?? ""
        let trackID = (top["trackId"] as? NSNumber)?.stringValue ?? ""
        let r = runSSH("uiopen \(shellQuote(view)) 2>/dev/null || open \(shellQuote(view))", timeoutSec: 25)
        let opened = (r.code == 0)
        return ResultDict(ok: true, message: opened ? "已在手机上打开 App Store 页面，请点「获取」安装" : "设备打开失败，请手动在手机 App Store 搜索安装", data: [
            "openedOnDevice": opened,
            "name": name,
            "bundleId": bundle,
            "trackId": trackID,
            "country": usedCC
        ])
    }

    // MARK: - 设备端 unfaird 一键安装 & ipatool 账号状态

    func ensureService() -> ResultDict {
        let port = ensureUnfairdRelay()
        let h = checkHealthOnPort(port, timeoutSec: 4)
        if h.0 {
            return ResultDict(ok: true, message: "设备端解密服务已运行", data: ["already": true])
        }
        let deb = Self.unfairdDebPath
        guard FileManager.default.fileExists(atPath: deb) else {
            return ResultDict(ok: false, message: "找不到内置服务安装包 (unfaird-rootless.deb)", data: [:])
        }
        let (pushOK, pushMsg) = scpPush(localPath: deb, remotePath: "/tmp/_unfaird.deb", timeoutSec: 180)
        guard pushOK else {
            return ResultDict(ok: false, message: "推送安装包失败（请先确认步骤 1 的 SSH 已连通且密码正确）: \(pushMsg)", data: [:])
        }
        let dev = loadDevConfig()
        let installInner = """
        dpkg -i /tmp/_unfaird.deb 2>&1; \
        rm -f /tmp/_unfaird.deb; \
        sleep 2; \
        launchctl print system/wiki.qaq.unfaird 2>/dev/null | grep "state = running" || true
        """
        let r = runSSH(rootShCommand(installInner, dev: dev), timeoutSec: 120)
        let port2 = ensureUnfairdRelay()
        let h2 = checkHealthOnPort(port2, timeoutSec: 5)
        if h2.0 {
            return ResultDict(ok: true, message: "设备端解密服务安装并启动成功", data: ["installed": true])
        }
        let detail = String((r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines).suffix(240))
        return ResultDict(ok: false, message: "安装后服务仍未就绪（请确认手机为无根越狱且 SSH/sudo 密码正确）: \(detail)", data: [:])
    }

    private func hasAnisetteProvisioned() -> Bool {
        let r = runProcess(
            executable: "/usr/bin/security",
            arguments: ["find-generic-password", "-s", "ipatool-auth.service", "-a", "anisette-v4"],
            timeoutSec: 5
        )
        return r.code == 0
    }

    func authInfo() -> (loggedIn: Bool, email: String, name: String) {
        let ipatool = Self.ipatoolPath
        guard FileManager.default.isExecutableFile(atPath: ipatool) else {
            return (false, "", "")
        }
        // 必须同时具备有效账号与 anisette-v4 机器置备状态，避免只剩旧 account 时误报已登录
        guard hasAnisetteProvisioned() else {
            return (false, "", "")
        }
        let r = runProcess(executable: ipatool, arguments: ["--non-interactive", "--format", "json", "auth", "info"], timeoutSec: 15)
        let lines = r.stdout.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }
        for line in lines.reversed() {
            if let d = line.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               (obj["success"] as? Bool) == true,
               let email = obj["email"] as? String, !email.isEmpty {
                return (true, email, (obj["name"] as? String) ?? "")
            }
        }
        return (false, "", "")
    }

    /// 清理 macOS 钥匙串里过期的 anisette-v4 / kbsync-v1 及本地 cookies，解决 Apple 返回 AMD-Action:SM 死循环。
    func resetIPAToolMachineState(clearAccount: Bool = false) {
        let keys = clearAccount
            ? ["anisette-v4", "kbsync-v1", "account"]
            : ["anisette-v4", "kbsync-v1"]
        for key in keys {
            _ = runProcess(
                executable: "/usr/bin/security",
                arguments: ["delete-generic-password", "-s", "ipatool-auth.service", "-a", key],
                timeoutSec: 10
            )
        }
        let cookiesPath = NSString(string: "~/.ipatool/cookies").expandingTildeInPath
        try? FileManager.default.removeItem(atPath: cookiesPath)
    }

    func authLogout() -> (ok: Bool, message: String) {
        let ipatool = Self.ipatoolPath
        if FileManager.default.isExecutableFile(atPath: ipatool) {
            _ = runProcess(executable: ipatool, arguments: ["--non-interactive", "--format", "json", "auth", "logout"], timeoutSec: 15)
        }
        resetIPAToolMachineState(clearAccount: true)
        return (true, "已退出 Apple ID 并清理机器凭证缓存")
    }

    // MARK: - 辅助

    private func fileSizeMB(_ path: String) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let bytes = (attrs[.size] as? NSNumber)?.doubleValue else {
            return "?"
        }
        return String(format: "%.1f", bytes / 1_048_576.0)
    }
}
