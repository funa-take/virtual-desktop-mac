import Cocoa

struct WindowInfo {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    /// 主モニタの左上を原点とする位置と大きさ(Accessibility API の AXPosition / AXSize と同じ座標系)
    let frame: CGRect
    /// 属するデスクトップ番号。2つ以上あれば、Dock で「すべてのデスクトップ」に割り当てたアプリのウィンドウ
    let desktops: [Int]
    /// デスクトップの中での前面の順(小さいほど前面)。複数のデスクトップに属するものは表示中のデスクトップでの順。
    /// 最小化したウィンドウは nil
    let zOrder: Int?
}

enum Windows {
    /// アクティブなアプリでフォーカスされているウィンドウ
    static func focusedWindowID() -> CGWindowID? {
        focusedWindow().flatMap(SkyLight.windowID(of:))
    }

    /// アクティブなウィンドウの閉じるボタンを押す。押したら true。
    /// 閉じるボタンが取れないウィンドウ(タイトルバーをアプリ自身が描くもの、フルスクリーンなど)では何もせず false
    static func closeFocusedWindow() -> Bool {
        var button: CFTypeRef?
        guard let window = focusedWindow(),
              AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button) == .success,
              let button, CFGetTypeID(button) == AXUIElementGetTypeID() else { return false }
        AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
        return true
    }

    /// アクティブなアプリでフォーカスされているウィンドウの Accessibility API の要素
    static func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                             kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return (focused as! AXUIElement)
    }

    static func hasTitle(_ element: AXUIElement) -> Bool {
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
        return (title as? String)?.isEmpty == false
    }

    /// 画面に表示されているか。閉じたウィンドウと最小化したウィンドウは false
    static func isOnScreen(_ windowID: CGWindowID) -> Bool {
        let infos = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] ?? []
        return infos.first?[kCGWindowIsOnscreen as String] as? Bool == true
    }

    /// ウィンドウの位置と大きさ(主モニタの左上を原点とする座標系)。最小化したウィンドウは nil
    static func frame(of element: AXUIElement) -> CGRect? {
        var minimized: CFTypeRef?, position: CFTypeRef?, size: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized)
        guard minimized as? Bool != true,
              AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// ウィンドウ ID に対応する Accessibility API の要素。表示していないデスクトップの(最小化していない)ウィンドウは nil
    static func axElement(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &windows)
        return (windows as? [AXUIElement])?.first { SkyLight.windowID(of: $0) == windowID }
    }

    /// 対象のウィンドウ(Dock に出る通常のアプリの、タイトルのある通常レイヤーのもの)を全デスクトップ分返す。並びは決まっていない。
    /// フルスクリーンのウィンドウはデスクトップ番号を持たないため除く。
    /// 枠線描画などの常駐ツールが作る透明なウィンドウを除くため、アプリの種類で絞り込む。
    /// タイトルのないウィンドウはアプリの内部用で、Accessibility API から操作できないものがあるため除く
    static func list() -> [WindowInfo] {
        let (spaceIDs, currentSpace) = Desktop.spaces()

        // デスクトップごとの並びから、属するデスクトップと前面の順を求める。
        // 複数のデスクトップに属するウィンドウの順を表示中のデスクトップのものにするため、表示中のデスクトップから見る
        var desktops: [CGWindowID: [Int]] = [:]
        var zOrder: [CGWindowID: Int] = [:]
        let numbered = spaceIDs.enumerated().map { (number: $0.offset + 1, space: $0.element) }
        let currentFirst = numbered.filter { $0.space == currentSpace } + numbered.filter { $0.space != currentSpace }
        for (number, space) in currentFirst {
            for (index, id) in SkyLight.windows(inSpace: space).enumerated() {
                desktops[id, default: []].append(number)
                if zOrder[id] == nil { zOrder[id] = index }
            }
        }

        let infos = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return infos.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let title = info[kCGWindowName as String] as? String, !title.isEmpty,
                  NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular else { return nil }
            // 最小化したウィンドウはデスクトップごとの並びに入らないため、属するデスクトップを個別に問い合わせる
            let numbers = desktops[id] ?? SkyLight.spaces(ofWindow: id).compactMap { spaceIDs.firstIndex(of: $0) }.map { $0 + 1 }
            if numbers.isEmpty { return nil }
            return WindowInfo(id: id, pid: pid,
                               appName: info[kCGWindowOwnerName as String] as? String ?? "",
                               title: title,
                               frame: (info[kCGWindowBounds as String] as? NSDictionary)
                                   .flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero,
                               desktops: numbers.sorted(),
                               zOrder: zOrder[id])
        }
    }
}
