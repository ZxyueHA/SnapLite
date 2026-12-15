import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// 一张屏幕的原始截图
struct ScreenShot {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect       // AppKit 屏幕坐标（原点左下）
    let image: CGImage

    /// 截图物理像素 / 逻辑点
    var scale: CGFloat {
        guard screenFrame.width > 0 else { return 1 }
        return CGFloat(image.width) / screenFrame.width
    }

    /// 按像素矩形裁剪（原点在屏幕左上角，y 向下）
    func crop(pixelRect: CGRect) -> CGImage? {
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = pixelRect.intersection(imageBounds).integral
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        return image.cropping(to: rect)
    }
}

enum CaptureError: LocalizedError {
    case noPermission
    case noDisplay
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noPermission: return "没有屏幕录制权限"
        case .noDisplay:    return "找不到可截取的显示器"
        case .failed(let message): return message
        }
    }
}

enum ScreenCapturer {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    /// 以原生分辨率并行截取所有屏幕，用于之后的区域预览与裁剪
    static func captureAllScreens() async throws -> [ScreenShot] {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false,
                                                                           onScreenWindowsOnly: true)
        } catch {
            throw map(error)
        }
        var shots: [ScreenShot] = []
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID,
                  let display = content.displays.first(where: { $0.displayID == displayID })
            else { continue }

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let pointScale = CGFloat(filter.pointPixelScale)
            let rect = filter.contentRect

            let configuration = SCStreamConfiguration()
            configuration.width = Int((rect.width * pointScale).rounded())
            configuration.height = Int((rect.height * pointScale).rounded())
            configuration.showsCursor = false
            configuration.captureResolution = .best
            configuration.scalesToFit = false

            let image: CGImage
            do {
                image = try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                   configuration: configuration)
            } catch {
                throw map(error)
            }
            shots.append(ScreenShot(displayID: displayID,
                                    screenFrame: screen.frame,
                                    image: image))
        }
        guard !shots.isEmpty else { throw CaptureError.noDisplay }
        return shots
    }

    /// 把 ScreenCaptureKit 的“用户拒绝”错误映射成权限错误，便于上层给出针对性提示
    private static func map(_ error: Error) -> CaptureError {
        let nsError = error as NSError
        if nsError.code == -3801 {
            return .noPermission
        }
        return .failed("截取屏幕失败：\(error.localizedDescription)")
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func underMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return screens.first(where: { $0.frame.contains(location) }) ?? main ?? screens.first
    }

    /// 主屏高度，用于 CG 全局坐标（原点左上）与 AppKit 坐标互转
    static var mainScreenHeight: CGFloat {
        (screens.first(where: { $0.frame.origin == .zero }) ?? screens.first)?.frame.height ?? 0
    }
}
