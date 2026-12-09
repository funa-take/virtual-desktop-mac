import Carbon

struct HotKeyRegistrationError: Error {
    let keyCode: UInt32
    let modifiers: UInt32
    /// RegisterEventHotKey の戻り値。-9878 (eventHotKeyExistsErr) は他のアプリが同じキーを登録済み
    let status: OSStatus
}

/// グローバルホットキーの登録と呼び出し。Carbon の RegisterEventHotKey は権限なしで使える
final class HotKeys {
    private var handlers: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1

    init() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let hotKeys = Unmanaged<HotKeys>.fromOpaque(userData!).takeUnretainedValue()
            hotKeys.handlers[hotKeyID.id]?()
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    /// keyCode は kVK_*、modifiers は cmdKey / shiftKey / optionKey / controlKey の組み合わせ
    func register(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) throws {
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        // signature は登録元の識別用で、任意の4文字
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x5644_4D43), id: id),
                                          GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else {
            throw HotKeyRegistrationError(keyCode: keyCode, modifiers: modifiers, status: status)
        }
        handlers[id] = handler
    }
}
