import AppKit

private final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ToastView: NSView {
    let image: NSImage
    let caption: String
    var onTap: (() -> Void)?

    private let padding: CGFloat = 8
    private let captionHeight: CGFloat = 20

    init(image: NSImage, caption: String) {
        self.image = image
        self.caption = caption
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let imageRect = CGRect(x: padding,
                               y: padding,
                               width: bounds.width - padding * 2,
                               height: bounds.height - padding * 2 - captionHeight)
        let path = NSBezierPath(roundedRect: imageRect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        image.draw(in: imageRect)
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.25).setStroke()
        path.lineWidth = 1
        path.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85)
        ]
        let textSize = (caption as NSString).size(withAttributes: attributes)
        let textOrigin = CGPoint(x: (bounds.width - textSize.width) / 2,
                                 y: imageRect.maxY + 3)
        (caption as NSString).draw(at: textOrigin, withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }
}

/// 右下角的小预览浮层，点击可打开文件
@MainActor
final class ToastController {
    private var panel: ToastPanel?
    private var hideWorkItem: DispatchWorkItem?

    func show(image: CGImage, caption: String, on screen: NSScreen, tapURL: URL?) {
        dismissNow()

        let maxImageSize = CGSize(width: 260, height: 180)
        let pixelSize = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        let ratio = min(1, min(maxImageSize.width / pixelSize.width,
                                maxImageSize.height / pixelSize.height))
        let imageSize = CGSize(width: max(48, pixelSize.width * ratio),
                               height: max(32, pixelSize.height * ratio))

        let padding: CGFloat = 8
        let captionHeight: CGFloat = 20
        let contentSize = CGSize(width: imageSize.width + padding * 2,
                                 height: imageSize.height + padding * 2 + captionHeight)

        let visibleFrame = screen.visibleFrame
        let origin = CGPoint(x: visibleFrame.maxX - contentSize.width - 24,
                             y: visibleFrame.minY + 24)

        let panel = ToastPanel(contentRect: CGRect(origin: origin, size: contentSize),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered,
                               defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                    .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let container = NSView(frame: CGRect(origin: .zero, size: contentSize))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 0.96).cgColor
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true

        let nsImage = NSImage(cgImage: image, size: imageSize)
        let view = ToastView(image: nsImage, caption: caption)
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        view.onTap = { [weak self] in
            if let tapURL {
                NSWorkspace.shared.open(tapURL)
            }
            self?.dismissNow()
        }
        container.addSubview(view)
        panel.contentView = container

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }

        self.panel = panel

        let workItem = DispatchWorkItem { [weak self] in self?.dismiss(animated: true) }
        hideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: workItem)
    }

    func dismissNow() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private func dismiss(animated: Bool) {
        guard let panel else { return }
        hideWorkItem?.cancel()
        hideWorkItem = nil
        self.panel = nil

        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: {
                panel.orderOut(nil)
                panel.close()
            })
        } else {
            panel.orderOut(nil)
            panel.close()
        }
    }
}