import Foundation
import Combine

struct USBDevice: Codable, Identifiable, Equatable {
    var id: Int { DeviceID }
    let DeviceID: Int
    let UDID: String
    let ConnectionType: String
    let ProductID: Int
}

struct TrustResult: Codable {
    let ok: Bool
    let trusted: Bool
    let message: String?
    let device: DeviceInfo?
}

struct DeviceInfo: Codable {
    let DeviceName: String?
    let ProductVersion: String?
    let ProductType: String?
    let ModelNumber: String?
    let SerialNumber: String?
    let Paired: Bool?
}

@MainActor
final class USBManager: ObservableObject {
    @Published var devices: [USBDevice] = []
    @Published var trustState: String = "未检测"
    @Published var deviceName: String = ""
    @Published var iosVersion: String = ""
    @Published var proxyRunning = false
    @Published var lastMessage: String = ""
    @Published var autoConnectBusy = false

    private var pollTimer: Timer?
    private var isRefreshing = false
    private let sshRelay = USBMuxRelay()
    private weak var boundDeviceStore: DeviceStore?
    private var autoLogHandler: ((String, LogLine.Kind) -> Void)?
    private var onAutoConnectedHandler: (() -> Void)?
    private var userStoppedProxy = false
    private var lastAutoAttemptedDeviceID: Int?

    func startPolling(
        deviceStore: DeviceStore? = nil,
        log: ((String, LogLine.Kind) -> Void)? = nil,
        onAutoConnected: (() -> Void)? = nil
    ) {
        if let deviceStore { boundDeviceStore = deviceStore }
        if let log { autoLogHandler = log }
        if let onAutoConnected { onAutoConnectedHandler = onAutoConnected }
        stopPolling()
        refreshDevices()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.refreshDevices() }
        }
    }

    /// 窗口重新激活时（如刚在手机上点完「信任」）若尚未连上则立即重试一次自动连接
    func retryAutoConnectIfNeeded() {
        if !proxyRunning && !userStoppedProxy && trustState == "待信任" {
            lastAutoAttemptedDeviceID = nil
        }
        refreshDevices()
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: 后台异步设备枚举（纯 Swift 原生 usbmuxd，发现设备自动连接）
    func refreshDevices() {
        guard !isRefreshing else { return }
        isRefreshing = true

        Task { [weak self] in
            let parsed: [USBDevice] = await Task.detached {
                USBMux.listDevices()
            }.value

            guard let self else { return }
            self.isRefreshing = false
            if self.devices != parsed {
                self.devices = parsed
                if parsed.isEmpty {
                    self.trustState = "未检测"
                    self.deviceName = ""
                    self.iosVersion = ""
                    self.lastAutoAttemptedDeviceID = nil
                    self.userStoppedProxy = false
                }
            }
            if !self.sshRelay.isRunning && self.proxyRunning {
                self.proxyRunning = false
            }

            // 检测到已插入 USB 设备且未建立转发时，自动尝试连接（同一设备仅自动尝试一次）
            if let dev = parsed.first,
               !self.proxyRunning,
               !self.autoConnectBusy,
               !self.userStoppedProxy,
               self.lastAutoAttemptedDeviceID != dev.DeviceID,
               let store = self.boundDeviceStore {
                self.lastAutoAttemptedDeviceID = dev.DeviceID
                self.autoConnect(
                    deviceStore: store,
                    log: self.autoLogHandler ?? { _, _ in },
                    onConnected: self.onAutoConnectedHandler
                )
            }
        }
    }

    // MARK: 信任检测
    func checkTrust() {
        guard let dev = devices.first else {
            trustState = "未检测到 USB 设备"
            lastMessage = "请先通过数据线将 iPhone 连接到 Mac"
            return
        }
        autoConnectBusy = true
        trustState = "检测中…"
        let devId = dev.DeviceID

        Task { [weak self] in
            let parsed = await Task.detached {
                USBMux.queryTrust(deviceID: devId)
            }.value

            guard let self else { return }
            self.autoConnectBusy = false
            if parsed.trusted {
                self.trustState = "已信任"
                self.deviceName = parsed.device?.DeviceName ?? ""
                self.iosVersion = parsed.device?.ProductVersion ?? ""
                self.lastMessage = "设备已信任，可以开启端口转发"
            } else {
                self.trustState = "待信任"
                self.lastMessage = parsed.message ?? "请在 iPhone 上点「信任此电脑」"
            }
        }
    }

    // MARK: 一键自动连接
    func autoConnect(
        deviceStore: DeviceStore,
        log: @escaping (String, LogLine.Kind) -> Void,
        onConnected: (() -> Void)? = nil
    ) {
        guard let dev = devices.first else {
            trustState = "未检测到 USB 设备"
            lastMessage = "请先将 iPhone 连接到 Mac"
            log("未检测到 USB 设备", .error)
            return
        }
        userStoppedProxy = false
        lastAutoAttemptedDeviceID = dev.DeviceID
        autoConnectBusy = true
        log("检测到 USB 设备 ID=\(dev.DeviceID) UDID=\(dev.UDID)", .normal)
        trustState = "检查信任状态…"
        let localPort = deviceStore.device.port ?? 2222
        let usePort = UInt16((localPort == 22 || localPort <= 0 || localPort > 65535) ? 2222 : localPort)
        let relay = sshRelay

        Task { [weak self] in
            let trust = await Task.detached {
                USBMux.queryTrust(deviceID: dev.DeviceID)
            }.value

            guard let self else { return }
            if trust.trusted {
                self.trustState = "已信任"
                self.deviceName = trust.device?.DeviceName ?? ""
                self.iosVersion = trust.device?.ProductVersion ?? ""
                log("设备已信任: \(self.deviceName) iOS \(self.iosVersion)", .success)
            } else {
                self.trustState = "待信任"
                let m = trust.message ?? "请在 iPhone 上点「信任」并输入锁屏密码"
                self.lastMessage = m
                log(m, .warning)
                self.autoConnectBusy = false
                return
            }

            // deviceID 传 nil：支持手机重插后自动跟随最新设备号
            let boundPort: UInt16? = await Task.detached {
                relay.start(deviceID: nil, preferredPort: usePort, remotePort: 22, fallbackAnyPort: false)
            }.value

            self.autoConnectBusy = false
            if let actualPort = boundPort {
                self.proxyRunning = true
                deviceStore.device.host = "127.0.0.1"
                deviceStore.device.port = Int(actualPort)
                if (deviceStore.device.user ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                    deviceStore.device.user = "mobile"
                }
                deviceStore.device.usb = false
                deviceStore.device.udid = dev.UDID
                deviceStore.save()
                self.lastMessage = "已自动连接：127.0.0.1:\(actualPort) → 设备:22"
                log("USB 端口转发已自动启动 127.0.0.1:\(actualPort) -> device:22", .success)
                (onConnected ?? self.onAutoConnectedHandler)?()
            } else {
                self.proxyRunning = false
                self.lastMessage = "端口转发启动失败：本地端口均被占用"
                log(self.lastMessage, .error)
            }
        }
    }

    // MARK: 等待信任
    func waitForTrust(seconds: Int = 60, log: @escaping (String, LogLine.Kind) -> Void) {
        guard let dev = devices.first else {
            lastMessage = "未检测到 USB 设备"
            log("未检测到 USB 设备", .error)
            return
        }
        autoConnectBusy = true
        trustState = "等待信任…"
        lastMessage = "正在等待信任弹窗，请解锁 iPhone 并点击「信任此电脑」"
        log("开始等待设备信任（\(seconds) 秒），请解锁 iPhone 屏幕", .warning)

        Task { [weak self] in
            let p = await Task.detached {
                USBMux.waitForTrust(deviceID: dev.DeviceID, timeoutSeconds: seconds)
            }.value

            guard let self else { return }
            self.autoConnectBusy = false
            self.lastMessage = p.message ?? ""
            if p.trusted {
                self.trustState = "已信任"
                self.deviceName = p.device?.DeviceName ?? self.deviceName
                self.iosVersion = p.device?.ProductVersion ?? self.iosVersion
                log(self.lastMessage, .success)
            } else {
                self.trustState = "待信任"
                log(self.lastMessage, .warning)
            }
        }
    }

    func stopProxy() {
        userStoppedProxy = true
        sshRelay.stop()
        proxyRunning = false
        lastMessage = "端口转发已停止"
    }

    /// 供 App 退出时同步清理转发
    func cleanupOnTerminate() {
        stopPolling()
        sshRelay.stop()
        proxyRunning = false
    }
}
