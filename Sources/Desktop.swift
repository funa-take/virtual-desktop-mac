import Cocoa

enum DesktopError: Error {
    /// 「デスクトップNへ切り替え」のショートカットが macOS の設定で割り当てられていない
    case shortcutNotAssigned(desktop: Int)
    /// 切り替えのキー入力を送ったが、時間内にデスクトップが切り替わらなかった
    case switchNotConfirmed(desktop: Int)
    /// 移動を要求したが、時間内にウィンドウが移動先に現れなかった
    case moveNotConfirmed(windows: [CGWindowID], desktop: Int)
    case noSuchDesktop(Int)
}

/// デスクトップ番号(1始まり)を使った操作。
/// 番号は macOS の「デスクトップN へ切り替え」の N と一致させるため、フルスクリーンの Space は数えない。
/// 複数ディスプレイには対応しない(1枚目のディスプレイの Space だけを数える)。
enum Desktop {
    private static let confirmTimeout: TimeInterval = 1.5

    /// デスクトップ番号順の Space ID と、表示中の Space ID
    static func spaces() -> (ids: [UInt64], current: UInt64?) {
        guard let display = SkyLight.managedDisplaySpaces().first else { return ([], nil) }
        // type 0 = 通常のデスクトップ(4 はフルスクリーン)
        let ids = (display["Spaces"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? Int == 0 }
            .compactMap { $0["id64"] as? UInt64 }
        let current = (display["Current Space"] as? [String: Any])?["id64"] as? UInt64
        return (ids, current)
    }

    static var count: Int { spaces().ids.count }

    /// 表示中のデスクトップ番号。フルスクリーンの Space を表示中なら nil
    static var current: Int? {
        let (ids, current) = spaces()
        return current.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 }
    }

    /// ウィンドウのあるデスクトップ番号。フルスクリーンや複数デスクトップに属するウィンドウは nil
    static func number(ofWindow windowID: CGWindowID) -> Int? {
        let windowSpaces = SkyLight.spaces(ofWindow: windowID)
        guard windowSpaces.count == 1 else { return nil }
        return spaces().ids.firstIndex(of: windowSpaces[0]).map { $0 + 1 }
    }

    /// macOS 標準の「デスクトップN へ切り替え」ショートカットのキー入力を送り、切り替わるまで待つ
    /// VDMac がデスクトップを切り替えている最中か。切り替えを知らせる通知が、切り替えた側の処理より先に動かないようにする
    private(set) static var isSwitching = false

    static func switchTo(_ number: Int) throws {
        isSwitching = true
        defer { isSwitching = false }
        guard number >= 1, number <= count else { throw DesktopError.noSuchDesktop(number) }
        if current == number { return }

        // symbolic hotkey 118〜126 が「デスクトップ1〜9 へ切り替え」
        let hotkeys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys")
        guard let entry = hotkeys?[String(117 + number)] as? [String: Any],
              entry["enabled"] as? Bool == true,
              let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [Int],
              parameters.count == 3 else {
            throw DesktopError.shortcutNotAssigned(desktop: number)
        }
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(parameters[1]), keyDown: keyDown)!
            event.flags = CGEventFlags(rawValue: UInt64(parameters[2]))
            event.post(tap: .cghidEventTap)
        }

        guard waitUntil({ current == number }) else { throw DesktopError.switchNotConfirmed(desktop: number) }
    }

    /// ウィンドウを指定デスクトップへ移し、全ウィンドウが移るまで待つ
    static func move(windows windowIDs: [CGWindowID], to number: Int) throws {
        let ids = spaces().ids
        guard number >= 1, number <= ids.count else { throw DesktopError.noSuchDesktop(number) }
        let target = ids[number - 1]
        SkyLight.requestMove(windows: windowIDs, toSpace: target)
        guard waitUntil({ windowIDs.allSatisfy { SkyLight.spaces(ofWindow: $0) == [target] } }) else {
            throw DesktopError.moveNotConfirmed(windows: windowIDs, desktop: number)
        }
    }

    /// ウィンドウのあるデスクトップへ切り替え、最小化していれば解き、そのウィンドウを最前面にしてアクティブにする
    static func activate(window: WindowInfo) throws {
        let windowID = window.id
        let pid = window.pid
        if let number = number(ofWindow: windowID) {
            try switchTo(number)
        }

        // Accessibility API は、表示していないデスクトップの(最小化していない)ウィンドウを返さないため、切り替えたあとに探す
        let element = Windows.axElement(pid: pid, windowID: windowID)
        // 最小化を解くのは切り替えたあと。ウィンドウは元のデスクトップに戻るため、表示中のデスクトップにそのまま出る
        if let element {
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized)
            if minimized as? Bool == true {
                AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
        SkyLight.makeFrontWindow(pid: pid, windowID: windowID)
        if let element {
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }
    }

    private static func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(confirmTimeout)
        while !condition() {
            if Date() > deadline { return false }
            // 待つ間もメインスレッドのイベント処理を止めない
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        }
        return true
    }
}
