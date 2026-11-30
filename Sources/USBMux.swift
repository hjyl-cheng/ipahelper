import Foundation
import Darwin

/// 纯 Swift 原生 usbmuxd 协议与端口转发实现（彻底告别 python3 / libimobiledevice 外部依赖）
enum USBMux {
    private static let socketPath = "/var/run/usbmuxd"
    private static let lockdownPort: UInt16 = 62078

    private static let ignoreSigPipeOnce: Void = {
        Darwin.signal(SIGPIPE, SIG_IGN)
    }()

    static func ensureSigPipeIgnored() {
        _ = ignoreSigPipeOnce
    }

    // MARK: - 底层 Socket 读写

    static func setTimeout(fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    static func setNoSigPipe(fd: Int32) {
        var yes: Int32 = 1
        _ = withUnsafePointer(to: &yes) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, ptr, socklen_t(MemoryLayout<Int32>.size))
        }
    }

    static func sendAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            let total = rawBuf.count
            while sent < total {
                let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
                if n > 0 {
                    sent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    static func recvExact(fd: Int32, count: Int) -> Data? {
        guard count >= 0 else { return nil }
        if count == 0 { return Data() }
        var buf = Data(count: count)
        var got = 0
        let ok = buf.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            while got < count {
                let n = Darwin.recv(fd, base.advanced(by: got), count - got, 0)
                if n > 0 {
                    got += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        return ok ? buf : nil
    }

    private static func connectUnixSocket(timeoutSec: Int = 5) -> Int32? {
        ensureSigPipeIgnored()
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        setNoSigPipe(fd: fd)
        setTimeout(fd: fd, seconds: timeoutSec)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                for i in 0..<pathBytes.count {
                    dst[i] = pathBytes[i]
                }
            }
        }
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, addrLen)
            }
        }
        guard rc == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func muxRequest(_ payload: [String: Any], tag: UInt32, timeoutSec: Int = 6) -> ([String: Any], Int32)? {
        var req: [String: Any] = [
            "ClientVersionString": "libimobiledevice",
            "ProgName": "IPAHelper"
        ]
        for (k, v) in payload { req[k] = v }
        guard let body = try? PropertyListSerialization.data(fromPropertyList: req, format: .xml, options: 0) else {
            return nil
        }

        for attempt in 0..<2 {
            guard let fd = connectUnixSocket(timeoutSec: timeoutSec) else {
                if attempt == 0 { Thread.sleep(forTimeInterval: 0.3) }
                continue
            }
            var packet = Data(capacity: 16 + body.count)
            var ln = UInt32(16 + body.count).littleEndian
            var ver = UInt32(1).littleEndian
            var msgType = UInt32(8).littleEndian
            var tg = tag.littleEndian
            withUnsafeBytes(of: &ln) { packet.append(contentsOf: $0) }
            withUnsafeBytes(of: &ver) { packet.append(contentsOf: $0) }
            withUnsafeBytes(of: &msgType) { packet.append(contentsOf: $0) }
            withUnsafeBytes(of: &tg) { packet.append(contentsOf: $0) }
            packet.append(body)

            guard sendAll(fd: fd, data: packet),
                  let head = recvExact(fd: fd, count: 16) else {
                Darwin.close(fd)
                if attempt == 0 { Thread.sleep(forTimeInterval: 0.3) }
                continue
            }
            let respLen = head.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self).littleEndian }
            guard respLen >= 16,
                  let respBody = recvExact(fd: fd, count: Int(respLen) - 16),
                  let plist = try? PropertyListSerialization.propertyList(from: respBody, options: [], format: nil) as? [String: Any] else {
                Darwin.close(fd)
                if attempt == 0 { Thread.sleep(forTimeInterval: 0.3) }
                continue
            }
            return (plist, fd)
        }
        return nil
    }

    // MARK: - 设备枚举与端口直连

    static func formatUDID(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count == 24, !s.contains("-"), s.allSatisfy({ $0.isHexDigit }) {
            let idx = s.index(s.startIndex, offsetBy: 8)
            return "\(s[..<idx])-\(s[idx...])"
        }
        return s
    }

    static func listDevices() -> [USBDevice] {
        guard let (resp, fd) = muxRequest(["MessageType": "ListDevices"], tag: 1, timeoutSec: 5) else {
            return []
        }
        Darwin.close(fd)
        guard let list = resp["DeviceList"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let devID = item["DeviceID"] as? Int else { return nil }
            let props = item["Properties"] as? [String: Any] ?? [:]
            let rawSerial = (props["USBSerialNumber"] as? String) ?? (props["SerialNumber"] as? String) ?? ""
            return USBDevice(
                DeviceID: devID,
                UDID: formatUDID(rawSerial),
                ConnectionType: (props["ConnectionType"] as? String) ?? "USB",
                ProductID: (props["ProductID"] as? Int) ?? 0
            )
        }
    }

    /// 连接到设备指定端口。握手完成后立即清除 socket 超时，确保长耗时隧道不断连。
    static func connectPort(deviceID: Int? = nil, remotePort: UInt16, handshakeTimeoutSec: Int = 6) -> Int32? {
        let targetID: Int
        if let id = deviceID {
            targetID = id
        } else if let first = listDevices().first {
            targetID = first.DeviceID
        } else {
            return nil
        }

        // PortNumber 必须为网络字节序（大端）
        let netPort = Int(remotePort.bigEndian)
        guard let (resp, fd) = muxRequest([
            "MessageType": "Connect",
            "DeviceID": targetID,
            "PortNumber": netPort
        ], tag: 2, timeoutSec: handshakeTimeoutSec) else {
            return nil
        }
        let number = (resp["Number"] as? Int) ?? -1
        guard number == 0 else {
            Darwin.close(fd)
            return nil
        }
        // 移除握手期超时，避免长耗时 SSH / 解密等待期间被中继掐断
        setTimeout(fd: fd, seconds: 0)
        return fd
    }

    // MARK: - Lockdown 信任检测

    private static func lockdownRequest(fd: Int32, req: [String: Any]) -> [String: Any]? {
        guard let body = try? PropertyListSerialization.data(fromPropertyList: req, format: .xml, options: 0) else {
            return nil
        }
        var frame = Data(capacity: 4 + body.count)
        var beLen = UInt32(body.count).bigEndian
        withUnsafeBytes(of: &beLen) { frame.append(contentsOf: $0) }
        frame.append(body)
        guard sendAll(fd: fd, data: frame),
              let head = recvExact(fd: fd, count: 4) else {
            return nil
        }
        let respLen = head.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self).bigEndian }
        guard respLen > 0, respLen < 4 * 1024 * 1024,
              let respBody = recvExact(fd: fd, count: Int(respLen)),
              let plist = try? PropertyListSerialization.propertyList(from: respBody, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return plist
    }

    static func queryTrust(deviceID: Int) -> TrustResult {
        guard let fd = connectPort(deviceID: deviceID, remotePort: lockdownPort, handshakeTimeoutSec: 5) else {
            return TrustResult(
                ok: false,
                trusted: false,
                message: "设备尚未信任此电脑，请在 iPhone 上点「信任」并输入锁屏密码",
                device: nil
            )
        }
        defer { Darwin.close(fd) }
        setTimeout(fd: fd, seconds: 5)

        func getVal(_ key: String) -> String? {
            guard let r = lockdownRequest(fd: fd, req: [
                "Request": "GetValue",
                "Key": key,
                "Label": "IPAHelper"
            ]) else { return nil }
            return r["Value"] as? String
        }

        let name = getVal("DeviceName")
        let version = getVal("ProductVersion")
        let productType = getVal("ProductType")
        let model = getVal("ModelNumber")
        let serial = getVal("SerialNumber")

        if name == nil && version == nil {
            return TrustResult(
                ok: false,
                trusted: false,
                message: "无法读取设备信息，请解锁 iPhone 并点「信任此电脑」",
                device: nil
            )
        }

        let info = DeviceInfo(
            DeviceName: name,
            ProductVersion: version,
            ProductType: productType,
            ModelNumber: model,
            SerialNumber: serial,
            Paired: true
        )
        return TrustResult(ok: true, trusted: true, message: nil, device: info)
    }

    static func waitForTrust(deviceID: Int, timeoutSeconds: Int = 60) -> TrustResult {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        var attempt = 0
        while Date() < deadline {
            attempt += 1
            let r = queryTrust(deviceID: deviceID)
            if r.trusted {
                return TrustResult(
                    ok: true,
                    trusted: true,
                    message: "第 \(attempt) 次尝试成功，设备已信任",
                    device: r.device
                )
            }
            Thread.sleep(forTimeInterval: 1.0)
        }
        return TrustResult(
            ok: false,
            trusted: false,
            message: "等待 \(timeoutSeconds) 秒，设备仍未信任。请解锁屏幕、重新插拔数据线，或在 iPhone 设置 → 通用 → 传输或还原 iPhone → 还原位置与隐私 后重试",
            device: nil
        )
    }
}

/// 进程内原生 TCP <-> usbmux 端口转发器（无子进程、无 pid 文件、无空闲超时断连）
final class USBMuxRelay {
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false
    private(set) var boundPort: UInt16 = 0
    private var fixedDeviceID: Int?
    private var remotePort: UInt16 = 0

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && listenFD >= 0
    }

    /// 启动转发，返回实际绑定的本地端口。
    /// - Parameters:
    ///   - deviceID: 指定设备 ID；传 nil 表示每次连接动态获取当前设备（抗重插设备号漂移）。
    ///   - preferredPort: 优先绑定的本地端口。
    ///   - remotePort: 设备端目标端口。
    ///   - fallbackAnyPort: 为 true 时若首选端口被占直接绑定随机空闲端口；为 false 时顺延 20 个端口。
    func start(
        deviceID: Int?,
        preferredPort: UInt16,
        remotePort: UInt16,
        fallbackAnyPort: Bool = false
    ) -> UInt16? {
        USBMux.ensureSigPipeIgnored()
        stop()

        let portsToTry: [UInt16] = fallbackAnyPort
            ? [preferredPort, 0]
            : (0..<20).map { preferredPort &+ UInt16($0) }

        var srvFD: Int32 = -1
        var actualPort: UInt16 = 0

        for candidate in portsToTry {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var reuse: Int32 = 1
            _ = withUnsafePointer(to: &reuse) { ptr in
                setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, ptr, socklen_t(MemoryLayout<Int32>.size))
            }
            USBMux.setNoSigPipe(fd: fd)

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = candidate.bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bound == 0 && Darwin.listen(fd, 32) == 0 {
                var boundAddr = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.getsockname(fd, sa, &len)
                    }
                }
                srvFD = fd
                actualPort = UInt16(bigEndian: boundAddr.sin_port)
                break
            } else {
                Darwin.close(fd)
            }
        }

        guard srvFD >= 0, actualPort > 0 else { return nil }

        lock.lock()
        self.listenFD = srvFD
        self.boundPort = actualPort
        self.fixedDeviceID = deviceID
        self.remotePort = remotePort
        self.running = true
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop(srvFD: srvFD, fixedDeviceID: deviceID, remotePort: remotePort)
        }
        return actualPort
    }

    func stop() {
        lock.lock()
        running = false
        let fd = listenFD
        listenFD = -1
        boundPort = 0
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    deinit {
        stop()
    }

    private func acceptLoop(srvFD: Int32, fixedDeviceID: Int?, remotePort: UInt16) {
        while isRunning {
            var cliAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cliFD = withUnsafeMutablePointer(to: &cliAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(srvFD, sa, &len)
                }
            }
            if cliFD < 0 {
                if errno == EINTR { continue }
                break
            }
            USBMux.setNoSigPipe(fd: cliFD)
            USBMux.setTimeout(fd: cliFD, seconds: 0)

            DispatchQueue.global(qos: .userInitiated).async {
                guard let muxFD = USBMux.connectPort(deviceID: fixedDeviceID, remotePort: remotePort, handshakeTimeoutSec: 6) else {
                    Darwin.close(cliFD)
                    return
                }
                USBMux.setNoSigPipe(fd: muxFD)
                USBMux.setTimeout(fd: muxFD, seconds: 0)

                let closeLock = NSLock()
                var remaining = 2
                let onHalfDone = {
                    closeLock.lock()
                    remaining -= 1
                    let shouldClose = (remaining == 0)
                    closeLock.unlock()
                    if shouldClose {
                        Darwin.close(cliFD)
                        Darwin.close(muxFD)
                    }
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    Self.pump(from: cliFD, to: muxFD)
                    onHalfDone()
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    Self.pump(from: muxFD, to: cliFD)
                    onHalfDone()
                }
            }
        }
    }

    private static func pump(from src: Int32, to dst: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(src, base, raw.count, 0)
            }
            if n > 0 {
                var offset = 0
                var failed = false
                while offset < n {
                    let w = buffer.withUnsafeBytes { raw -> Int in
                        guard let base = raw.baseAddress else { return -1 }
                        return Darwin.send(dst, base.advanced(by: offset), n - offset, 0)
                    }
                    if w > 0 {
                        offset += w
                    } else if w < 0 && errno == EINTR {
                        continue
                    } else {
                        failed = true
                        break
                    }
                }
                if failed { break }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        Darwin.shutdown(dst, SHUT_WR)
    }
}
