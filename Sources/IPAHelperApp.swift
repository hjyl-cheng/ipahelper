import SwiftUI

@main
struct IPAHelperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var state = AppState()
    @StateObject private var deviceStore = DeviceStore()
    @StateObject private var usbManager = USBManager()
    @StateObject private var dumpManager = DumpManager()

    private var theme: MagpieTheme { MagpieTheme(dark: state.isDark) }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .environmentObject(deviceStore)
                .environmentObject(usbManager)
                .environmentObject(dumpManager)
                .environment(\.theme, theme)
                .frame(minWidth: 880, idealWidth: 980, minHeight: 590, idealHeight: 650)
                .preferredColorScheme(state.isDark ? .dark : .light)
                .onAppear {
                    NSApp.appearance = NSAppearance(named: state.isDark ? .darkAqua : .aqua)
                    appDelegate.usbManager = usbManager
                    deviceStore.updateRootDir(state.rootDir)
                    usbManager.startPolling(
                        deviceStore: deviceStore,
                        log: { msg, kind in state.appendStatus(msg, kind: kind) },
                        onAutoConnected: {
                            deviceStore.testConnection()
                            dumpManager.checkService()
                            if dumpManager.apps.isEmpty {
                                dumpManager.refresh()
                            }
                        }
                    )
                    dumpManager.checkService()
                    dumpManager.checkIPAToolAuth()
                }
                .onDisappear { usbManager.stopPolling() }
                .onChange(of: state.isDark) { dark in
                    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                }
                .onChange(of: state.rootDir) { newDir in
                    deviceStore.updateRootDir(newDir)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    // 从 Terminal 登录或手机点完「信任」切回窗口时自动刷新状态并尝试重连
                    deviceStore.refreshStatus()
                    usbManager.retryAutoConnectIfNeeded()
                    dumpManager.checkIPAToolAuth()
                    dumpManager.checkService()
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var usbManager: USBManager?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let usb = usbManager {
            MainActor.assumeIsolated {
                usb.cleanupOnTerminate()
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            for window in NSApplication.shared.windows {
                guard window.isVisible || window.canBecomeKey else { continue }
                if let screen = NSScreen.main ?? NSScreen.screens.first {
                    let s = screen.visibleFrame
                    let targetW = min(max(window.frame.size.width, 980), s.width - 40)
                    let targetH = min(max(window.frame.size.height, 650), s.height - 40)
                    window.setFrame(
                        NSRect(
                            x: s.midX - targetW / 2,
                            y: s.midY - targetH / 2,
                            width: targetW,
                            height: targetH
                        ),
                        display: true
                    )
                }
                window.makeKeyAndOrderFront(nil)
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
    }
}
