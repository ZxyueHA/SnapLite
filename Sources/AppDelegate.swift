import AppKit
import Carbon.HIToolbox
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Keys {
        static let saveToFile = "saveToFile"
        static let copyToClipboard = "copyToClipboard"
        static let saveDirectory = "saveDirectory"
    }

    private var statusItem: NSStatusItem!
    private let hotKeys = HotKeyCenter()
    private let toast = ToastController()
    private var overlay: OverlayController?
    private var isCapturing = false
    private var lastFileURL: URL?

    private let defaults = UserDefaults.standard

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let index = CommandLine.arguments.firstIndex(of: "--selftest") {
            let output = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : "/tmp/snaplite-selftest.png"
            runSelfTest(output: output)
            return
        }

        setupStatusItem()
        registerHotKeys()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "viewfinder",
                                accessibilityDescription: "SnapLite 截图")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "SnapLite 截图 · ⌥⌘A 区域 / ⌥⌘F 全屏 / ⌥⌘W 窗口"
        }

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func registerHotKeys() {
        let modifiers = UInt32(cmdKey | optionKey)
        hotKeys.register(keyCode: UInt32(kVK_ANSI_A), modifiers: modifiers) { [weak self] in
            self?.startCapture(mode: .region)
        }
        hotKeys.register(keyCode: UInt32(kVK_ANSI_F), modifiers: modifiers) { [weak self] in
            self?.startCapture(mode: .fullscreen)
        }
        hotKeys.register(keyCode: UInt32(kVK_ANSI_W), modifiers: modifiers) { [weak self] in
            self?.startCapture(mode: .window)
        }
    }

    // MARK: - 菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(item("区域截图", action: #selector(captureRegion),
                          key: "a", modifiers: [.command, .option]))
        menu.addItem(item("全屏截图", action: #selector(captureFullScreen),
                          key: "f", modifiers: [.command, .option]))
        menu.addItem(item("窗口截图", action: #selector(captureWindow),
                          key: "w", modifiers: [.command, .option]))

        menu.addItem(.separator())

        let saveItem = item("保存到文件", action: #selector(toggleSaveToFile))
        saveItem.state = saveToFile ? .on : .off
        menu.addItem(saveItem)

        let copyItem = item("复制到剪贴板", action: #selector(toggleCopyToClipboard))
        copyItem.state = copyToClipboard ? .on : .off
        menu.addItem(copyItem)

        menu.addItem(item("更改保存文件夹…", action: #selector(chooseSaveDirectory)))
        menu.addItem(item("打开截图文件夹", action: #selector(openSaveDirectory)))

        menu.addItem(.separator())

        if !ScreenCapturer.hasPermission {
            let permission = item("授予屏幕录制权限…", action: #selector(requestPermission))
            permission.attributedTitle = NSAttributedString(
                string: "授予屏幕录制权限…",
                attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
            )
            menu.addItem(permission)
        } else {
            menu.addItem(item("上次截图：\(lastFileURL?.lastPathComponent ?? "无")",
                              action: #selector(openLastCapture)))
        }

        menu.addItem(.separator())
        let quit = item("退出 SnapLite", action: #selector(quit))
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = [.command]
        menu.addItem(quit)
    }

    private func item(_ title: String,
                      action: Selector,
                      key: String = "",
                      modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.keyEquivalentModifierMask = modifiers
        menuItem.target = self
        return menuItem
    }

    // MARK: - 截图流程

    @objc private func captureRegion() { startCapture(mode: .region) }
    @objc private func captureFullScreen() { startCapture(mode: .fullscreen) }
    @objc private func captureWindow() { startCapture(mode: .window) }

    private func startCapture(mode: CaptureMode) {
        guard !isCapturing, overlay == nil else { return }

        isCapturing = true
        toast.dismissNow()
        NSApp.activate(ignoringOtherApps: true)

        Task { @MainActor in
            defer { self.isCapturing = false }
            do {
                let shots = try await self.captureWithPermissionHandling()
                switch mode {
                case .fullscreen:
                    let screen = NSScreen.underMouse() ?? NSScreen.screens[0]
                    let shot = shots.first(where: { $0.displayID == screen.displayID }) ?? shots[0]
                    self.finishCapture(image: shot.image, screen: screen)
                case .region, .window:
                    self.presentOverlay(mode: mode, shots: shots)
                }
            } catch CaptureError.noPermission {
                self.showPermissionHelp()
            } catch {
                self.showError(error.localizedDescription)
            }
        }
    }

    /// 首屏截图；若因权限失败则拉系统授权弹窗，并在用户授权后自动接着截图
    private func captureWithPermissionHandling() async throws -> [ScreenShot] {
        do {
            return try await ScreenCapturer.captureAllScreens()
        } catch {
            guard !ScreenCapturer.hasPermission else { throw error }
            _ = ScreenCapturer.requestPermission()   // 首次会弹出系统授权窗口

            // macOS：授权后当前进程需要重新申请一次权限才拿得到画面，这里自动轮询重试
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if let shots = try? await ScreenCapturer.captureAllScreens() {
                    return shots
                }
            }
            throw CaptureError.noPermission
        }
    }

    private func presentOverlay(mode: CaptureMode, shots: [ScreenShot]) {
        let controller = OverlayController(mode: mode, shots: shots) { [weak self] image, screen in
            guard let self else { return }
            self.overlay = nil
            if let image, let screen {
                self.finishCapture(image: image, screen: screen)
            }
        }
        overlay = controller
        controller.show()
    }

    private func finishCapture(image: CGImage, screen: NSScreen) {
        NSSound(named: "Grab")?.play()
        lastFileURL = nil

        var fileURL: URL?
        if saveToFile {
            do {
                fileURL = try savePNG(image)
            } catch {
                showError("保存截图失败：\(error.localizedDescription)")
            }
        }

        if copyToClipboard {
            copyToPasteboard(image, fileURL: fileURL)
        }

        if saveToFile || copyToClipboard {
            lastFileURL = fileURL
        }

        let caption: String
        if copyToClipboard && saveToFile && fileURL != nil {
            caption = "已复制并保存 · 点击查看"
        } else if copyToClipboard {
            caption = "已复制到剪贴板"
        } else if fileURL != nil {
            caption = "已保存 · 点击查看"
        } else {
            caption = "截图完成"
        }

        toast.show(image: image, caption: caption, on: screen, tapURL: fileURL)
    }

    // MARK: - 保存 / 剪贴板

    private var saveToFile: Bool {
        defaults.object(forKey: Keys.saveToFile) == nil ? true : defaults.bool(forKey: Keys.saveToFile)
    }

    private var copyToClipboard: Bool {
        defaults.object(forKey: Keys.copyToClipboard) == nil
            ? true : defaults.bool(forKey: Keys.copyToClipboard)
    }

    private func screenshotsDirectory() -> URL {
        if let path = defaults.string(forKey: Keys.saveDirectory), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/SnapLite", isDirectory: true)
    }

    private func savePNG(_ image: CGImage) throws -> URL {
        let directory = screenshotsDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = formatter.string(from: Date())

        var url = directory.appendingPathComponent("Shot_\(stamp).png")
        var suffix = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("Shot_\(stamp)-\(suffix).png")
            suffix += 1
        }

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else {
            throw CaptureError.failed("无法创建 PNG 文件")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.failed("PNG 写入失败")
        }
        return url
    }

    private func copyToPasteboard(_ image: CGImage, fileURL: URL?) {
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = NSSize(width: CGFloat(image.width), height: CGFloat(image.height))

        let item = NSPasteboardItem()
        if let png = bitmap.representation(using: .png, properties: [:]) {
            item.setData(png, forType: .png)
        }
        if let tiff = bitmap.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        if let fileURL {
            item.setString(fileURL.absoluteString, forType: .fileURL)
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    // MARK: - 菜单动作

    @objc private func toggleSaveToFile() {
        defaults.set(!saveToFile, forKey: Keys.saveToFile)
    }

    @objc private func toggleCopyToClipboard() {
        defaults.set(!copyToClipboard, forKey: Keys.copyToClipboard)
    }

    @objc private func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = "选择截图的保存位置"
        panel.directoryURL = screenshotsDirectory()

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: Keys.saveDirectory)
        }
    }

    @objc private func openSaveDirectory() {
        let directory = screenshotsDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    @objc private func openLastCapture() {
        guard let lastFileURL else {
            openSaveDirectory()
            return
        }
        NSWorkspace.shared.open(lastFileURL)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - 权限 / 提示

    @objc private func requestPermission() {
        _ = ScreenCapturer.requestPermission()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if ScreenCapturer.hasPermission {
                self.showRestartAlert()
            } else {
                self.showPermissionAlert()
            }
        }
    }

    /// 权限不可用时的引导：已放行但进程未生效 → 一键重启；否则引导去系统设置
    private func showPermissionHelp() {
        if ScreenCapturer.hasPermission {
            showRestartAlert()
        } else {
            showPermissionAlert()
        }
    }

    private func showRestartAlert() {
        let alert = NSAlert()
        alert.messageText = "屏幕录制权限已开启"
        alert.informativeText = "macOS 需要重启应用后才会把画面权限交给 SnapLite。点击「重启应用」即可生效。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "重启应用")
        alert.addButton(withTitle: "稍后")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            restartApp()
        }
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText = "请在“系统设置 › 隐私与安全性 › 屏幕与系统音频录制”中勾选 SnapLite。\n\n如果已经勾选，请点「重启应用」让权限生效（这是 macOS 对屏幕录制权限的要求，不是应用本身的限制）。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "重启应用")
        alert.addButton(withTitle: "稍后")

        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        case .alertSecondButtonReturn:
            restartApp()
        default:
            break
        }
    }

    /// 利用 shell 在退出后重新拉起同一份 App
    private func restartApp() {
        let path = Bundle.main.bundleURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.8; /usr/bin/open -n \"\(path)\""]
        try? process.run()
        NSApp.terminate(nil)
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "截图失败"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - 自检（用于构建后的自动化验证）

    private func runSelfTest(output: String) {
        Task { @MainActor in
            do {
                let shots = try await ScreenCapturer.captureAllScreens()
                guard let first = shots.first else { throw CaptureError.noDisplay }
                let bitmap = NSBitmapImageRep(cgImage: first.image)
                guard let png = bitmap.representation(using: .png, properties: [:]),
                      FileManager.default.createFile(atPath: output, contents: png) else {
                    throw CaptureError.failed("无法写入自检输出")
                }
                print("SELFTEST_OK \(first.image.width)x\(first.image.height) -> \(output)")
            } catch {
                print("SELFTEST_FAIL \(error.localizedDescription)")
            }
            NSApp.terminate(nil)
        }
    }
}
