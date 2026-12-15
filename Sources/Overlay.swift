import AppKit
import CoreGraphics

enum CaptureMode {
    case region
    case window
    case fullscreen
}

final class OverlayWindow: NSWindow {
    var onCancel: (() -> Void)?

    init(contentRect: NSRect, styleMask: NSWindow.StyleMask) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: .buffered, defer: false)
        // 必须关掉：close() 时 AppKit 会额外发一次 release，
        // 与 ARC 的强引用叠加会造成过度释放，随后在事件循环清空自动释放池时崩溃。
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

final class OverlayView: NSView {
    let shot: ScreenShot
    let mode: CaptureMode
    var onFinish: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private lazy var backgroundImage = NSImage(
        cgImage: shot.image,
        size: NSSize(width: shot.screenFrame.width, height: shot.screenFrame.height)
    )

    private var startPoint: CGPoint?
    private var selectionRect: CGRect = .zero
    private var hoverRect: CGRect = .zero
    private var hoverOwner: String = ""
    private var isDragging = false
    private var trackingAreaRef: NSTrackingArea?

    init(shot: ScreenShot, mode: CaptureMode) {
        self.shot = shot
        self.mode = mode
        super.init(frame: CGRect(origin: .zero, size: shot.screenFrame.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: mode == .window ? .pointingHand : .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        backgroundImage.draw(in: bounds)

        NSColor.black.withAlphaComponent(0.45).setFill()
        bounds.fill()

        let hole: CGRect = (mode == .window) ? hoverRect : selectionRect
        if !hole.isEmpty {
            context.saveGState()
            NSBezierPath(rect: hole).addClip()
            backgroundImage.draw(in: bounds)
            context.restoreGState()
            drawBorder(hole)
        }

        if mode == .region, selectionRect.width >= 1, selectionRect.height >= 1 {
            let pixelWidth = Int((selectionRect.width * shot.scale).rounded())
            let pixelHeight = Int((selectionRect.height * shot.scale).rounded())
            drawPill("\(pixelWidth) × \(pixelHeight)",
                     below: selectionRect,
                     anchor: CGPoint(x: selectionRect.maxX, y: selectionRect.maxY),
                     alignRight: true)
        }

        if mode == .window, !hoverRect.isEmpty, !hoverOwner.isEmpty {
            drawPill(hoverOwner, below: hoverRect, anchor: hoverRect.origin)
        }

        if selectionRect.isEmpty && hoverRect.isEmpty {
            drawHint()
        }
    }

    private func drawBorder(_ rect: CGRect) {
        let path = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        path.lineWidth = 1
        NSColor.black.withAlphaComponent(0.55).setStroke()
        path.stroke()
        NSColor.white.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func drawHint() {
        let text = mode == .window ? "点击选择窗口 · Esc 取消" : "拖动选择区域 · Esc 取消"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let rect = CGRect(x: (bounds.width - textSize.width - 28) / 2,
                          y: 72,
                          width: textSize.width + 28,
                          height: textSize.height + 12)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 0.1, alpha: 0.75).setFill()
        path.fill()
        (text as NSString).draw(at: CGPoint(x: rect.minX + 14, y: rect.minY + 6),
                                withAttributes: attributes)
    }

    private func drawPill(_ text: String,
                          below rect: CGRect,
                          anchor: CGPoint,
                          alignRight: Bool = false) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let pillWidth = textSize.width + 16
        let pillHeight = textSize.height + 8

        var x = alignRight ? anchor.x - pillWidth : anchor.x
        var y = anchor.y + 8
        if y + pillHeight > bounds.height - 8 { y = rect.minY - pillHeight - 8 }
        x = max(8, min(x, bounds.width - pillWidth - 8))
        y = max(8, min(y, bounds.height - pillHeight - 8))

        let pill = CGRect(x: x, y: y, width: pillWidth, height: pillHeight)
        let path = NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6)
        NSColor(calibratedWhite: 0.1, alpha: 0.85).setFill()
        path.fill()
        (text as NSString).draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 4),
                                withAttributes: attributes)
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = clamp(convert(event.locationInWindow, from: nil))

        if mode == .window {
            updateHover(at: point)
            if !hoverRect.isEmpty {
                onFinish?(pixelRect(for: hoverRect))
            } else {
                NSSound.beep()
            }
            return
        }

        startPoint = point
        selectionRect = CGRect(origin: point, size: .zero)
        isDragging = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .region, isDragging, let startPoint else { return }
        let current = clamp(convert(event.locationInWindow, from: nil))
        selectionRect = CGRect(x: min(startPoint.x, current.x),
                               y: min(startPoint.y, current.y),
                               width: abs(current.x - startPoint.x),
                               height: abs(current.y - startPoint.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .region, isDragging else { return }
        isDragging = false
        if selectionRect.width >= 3, selectionRect.height >= 3 {
            onFinish?(pixelRect(for: selectionRect))
        } else {
            onCancel?()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard mode == .window else { return }
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    // MARK: - 窗口拾取

    private func updateHover(at point: CGPoint) {
        guard let info = windowInfo(at: point) else {
            if !hoverRect.isEmpty {
                hoverRect = .zero
                hoverOwner = ""
                needsDisplay = true
            }
            return
        }
        let rect = viewRect(fromCG: info.rect)
        if rect != hoverRect || info.owner != hoverOwner {
            hoverRect = rect
            hoverOwner = info.owner
            needsDisplay = true
        }
    }

    private func windowInfo(at viewPoint: CGPoint) -> (rect: CGRect, owner: String)? {
        // AppKit 屏幕坐标 -> CG 全局坐标（原点在主屏左上角）
        let globalPoint = CGPoint(x: shot.screenFrame.minX + viewPoint.x,
                                  y: cgTopOrigin + viewPoint.y)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]]
        else { return nil }

        let myPID = Int(ProcessInfo.processInfo.processIdentifier)
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? Int, pid != myPID else { continue }
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            guard cgRect.width >= 16, cgRect.height >= 16, cgRect.contains(globalPoint) else { continue }
            let owner = (info[kCGWindowOwnerName as String] as? String) ?? "窗口"
            return (cgRect, owner)
        }
        return nil
    }

    /// 当前屏幕顶部在 CG 全局坐标里的 y
    private var cgTopOrigin: CGFloat {
        NSScreen.mainScreenHeight - shot.screenFrame.maxY
    }

    private func viewRect(fromCG rect: CGRect) -> CGRect {
        CGRect(x: rect.minX - shot.screenFrame.minX,
               y: rect.minY - cgTopOrigin,
               width: rect.width,
               height: rect.height)
    }

    // MARK: - 工具

    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(point.x, bounds.width)),
                y: max(0, min(point.y, bounds.height)))
    }

    /// 视图坐标（原点左上）-> 图片像素坐标
    private func pixelRect(for rect: CGRect) -> CGRect {
        let scale = shot.scale
        return CGRect(x: rect.minX * scale,
                      y: rect.minY * scale,
                      width: rect.width * scale,
                      height: rect.height * scale)
    }
}

@MainActor
final class OverlayController {
    private let shots: [ScreenShot]
    private let mode: CaptureMode
    private let completion: (CGImage?, NSScreen?) -> Void
    private var windows: [OverlayWindow] = []
    private var isDone = false

    init(mode: CaptureMode, shots: [ScreenShot], completion: @escaping (CGImage?, NSScreen?) -> Void) {
        self.mode = mode
        self.shots = shots
        self.completion = completion
    }

    func show() {
        // LSUIElement（accessory）应用经 LaunchServices 启动后，NSApp.activate 会被系统忽略，
        // 覆盖层拿不到键盘焦点（Esc 失效）。先临时切回常规应用策略，用完再恢复。
        NSApp.setActivationPolicy(.regular)

        for shot in shots {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == shot.displayID })
            else { continue }

            let window = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless])
            window.setFrame(screen.frame, display: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isMovable = false
            window.animationBehavior = .none
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                         .stationary, .ignoresCycle]

            let view = OverlayView(shot: shot, mode: mode)
            view.onFinish = { [weak self] pixelRect in
                self?.finish(pixelRect: pixelRect, shot: shot, screen: screen)
            }
            view.onCancel = { [weak self] in self?.cancel() }
            window.contentView = view
            window.onCancel = { [weak self] in self?.cancel() }

            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            windows.append(window)
        }

        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKey()
    }

    private func finish(pixelRect: CGRect, shot: ScreenShot, screen: NSScreen) {
        guard !isDone else { return }
        isDone = true
        closeAll()

        guard let image = shot.crop(pixelRect: pixelRect) else {
            NSSound.beep()
            DispatchQueue.main.async { self.completion(nil, screen) }
            return
        }
        DispatchQueue.main.async { self.completion(image, screen) }
    }

    private func cancel() {
        guard !isDone else { return }
        isDone = true
        closeAll()
        DispatchQueue.main.async { self.completion(nil, nil) }
    }

    private func closeAll() {
        // 关键：不能在窗口自己的鼠标事件里同步 close，否则 AppKit 事件循环
        // 结束释放自动释放池时会重复释放窗口对象导致崩溃。
        let closing = windows
        windows.removeAll()
        for window in closing {
            window.orderOut(nil)
            window.ignoresMouseEvents = true
        }
        DispatchQueue.main.async {
            for window in closing {
                window.makeFirstResponder(nil)
                window.close()
            }
            // 覆盖层结束，恢复菜单栏应用形态（不显示 Dock 图标）
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
