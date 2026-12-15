import AppKit
import Carbon.HIToolbox

/// 基于 Carbon 的全局快捷键（系统自带，无需辅助功能权限，也不引入第三方库）
final class HotKeyCenter {
    private var eventHandler: EventHandlerRef?
    private var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return noErr }
            var hotKeyID = EventHotKeyID(signature: 0, id: 0)
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            if status == noErr {
                Unmanaged<HotKeyCenter>.fromOpaque(userData)
                    .takeUnretainedValue()
                    .fire(hotKeyID.id)
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    deinit {
        for ref in refs { UnregisterEventHotKey(ref) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) -> Bool {
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        // 'SNAP'
        let hotKeyID = EventHotKeyID(signature: OSType(0x534E_4150), id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            NSLog("SnapLite: 快捷键注册失败 (keyCode \(keyCode), status \(status))")
            return false
        }
        actions[id] = action
        refs.append(ref)
        return true
    }

    fileprivate func fire(_ id: UInt32) {
        actions[id]?()
    }
}