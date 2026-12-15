import AppKit

// SnapLite / 轻截 —— 一个极小的 macOS 截图工具
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}