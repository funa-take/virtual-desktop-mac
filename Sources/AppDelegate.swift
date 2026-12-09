import Carbon
import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// アクティブなウィンドウを確かめる間隔。強調表示は、ウィンドウの移動や大きさの変更に、この時間だけ遅れて付いていく
    private static let focusCheckInterval: TimeInterval = 0.1

    private var statusItem: NSStatusItem!
    private let accessibilityItem = NSMenuItem()
    private let screenCaptureItem = NSMenuItem()
    private let osd = DesktopNumberOSD()
    private let hotKeys = HotKeys()
    private lazy var windowList = WindowList(pins: windowPins)
    private let windowLayout = WindowLayout()
    private let activeWindowHighlight = ActiveWindowHighlight()
    private let windowPins = WindowPins()
    private let newWindowActivator = NewWindowActivator()
    /// 最後にフォーカスされていた、タイトルのあるウィンドウ(アプリは問わない)
    private var lastFocusedWindowID: CGWindowID?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(NSMenuItem(title: "ウィンドウ一覧を表示", action: #selector(showWindowList), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(accessibilityItem)
        menu.addItem(screenCaptureItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        requestPermissions()
        registerHotKeys()
        windowLayout.start()
        newWindowActivator.start()
        // ディスプレイが消えている間に動かされたウィンドウを移してきたときは、2秒ごとの確認を待たずに元の位置へ戻す
        windowList.onWindowsMoved = { [weak self] in self?.windowLayout.check() }
        // 一覧を閉じると VDMac がアクティブになり、どのウィンドウもアクティブにせずに閉じるとそのまま残るため、
        // 最前面のウィンドウをアクティブにする
        windowList.onNothingActivated = { [weak self] in self?.activateTopWindow(keepingFrontApp: false) }
        if Config.activateTopWhenWindowClosed || Config.showActiveWindowHighlight {
            checkFocusedWindow()
            Timer.scheduledTimer(withTimeInterval: Self.focusCheckInterval, repeats: true) { [weak self] _ in
                self?.checkFocusedWindow()
            }
            // アプリを切り替えたときは、次の確認を待たずに強調表示を移す
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.checkFocusedWindow()
            }
        }

        updateStatusIcon(Desktop.current)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    func menuWillOpen(_ menu: NSMenu) {
        accessibilityItem.title = "アクセシビリティ: \(AXIsProcessTrusted() ? "許可済み" : "未許可")"
        screenCaptureItem.title = "画面収録: \(CGPreflightScreenCaptureAccess() ? "許可済み" : "未許可")"
    }

    // 未許可の権限だけ、macOS の許可ダイアログを出す
    private func requestPermissions() {
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
    }

    private func registerHotKeys() {
        for hotKey in Config.hotKeys {
            do {
                try hotKeys.register(keyCode: UInt32(hotKey.keyCode), modifiers: UInt32(hotKey.modifiers))
                { [weak self] in
                    self?.perform(hotKey)
                }
            } catch {
                NSLog("ホットキーを登録できなかった: \(error)")
            }
        }
    }

    private func perform(_ hotKey: HotKey) {
        switch hotKey.action {
        case .showList:
            windowList.show()
        case .moveWindow(let desktop):
            moveFocusedWindow(to: desktop)
        case .closeWindow:
            // 閉じるボタンが取れないウィンドウは、アプリ自身が同じキーで閉じられるよう、キーをそのまま渡す
            if !Windows.closeFocusedWindow() {
                forwardToFrontApp(hotKey)
            }
        }
    }

    /// ホットキーと同じキー入力を、前面のアプリにだけ送る。
    /// プロセスへ直接届けるため、VDMac のホットキーとしては受け取り直さない
    private func forwardToFrontApp(_ hotKey: HotKey) {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let modifierFlags: [(Int, CGEventFlags)] = [
            (controlKey, .maskControl), (cmdKey, .maskCommand), (optionKey, .maskAlternate), (shiftKey, .maskShift),
        ]
        let flags = CGEventFlags(modifierFlags.filter { hotKey.modifiers & $0.0 != 0 }.map(\.1))
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(hotKey.keyCode), keyDown: keyDown)!
            event.flags = flags
            event.postToPid(pid)
        }
    }

    @objc private func showWindowList() {
        windowList.show()
    }

    /// 表示中のデスクトップはそのままにし、移したあとは残ったウィンドウのうち最前面のものをアクティブにする
    private func moveFocusedWindow(to desktop: Int) {
        guard let windowID = Windows.focusedWindowID(), Desktop.number(ofWindow: windowID) != desktop else { return }
        do {
            try Desktop.move(windows: [windowID], to: desktop)
        } catch {
            NSLog("ウィンドウを移動できなかった: \(error)")
            return
        }
        activateTopWindow(keepingFrontApp: false)
    }

    // ショートカット・トラックパッド・Mission Control のどれで切り替えても届く
    @objc private func activeSpaceDidChange(_ notification: Notification) {
        let number = Desktop.current
        updateStatusIcon(number)
        guard let number else { return }
        // 最前面のウィンドウをアクティブにする前に移し、ピン留めしたウィンドウも候補に入れる
        windowPins.followCurrentDesktop()
        if Config.showDesktopNumber {
            osd.show(number, duration: Config.showDesktopNumberDuration)
        }
        if !Config.activateAllOnSwitchOf.isEmpty {
            // VDMac が切り替えているとき(一覧から選んだとき)は、選んだウィンドウが最後にアクティブになるよう、何もしない
            if !Desktop.isSwitching { activateWindowsInOrder() }
        } else if Config.activateTopOnSwitch {
            activateTopWindow(keepingFrontApp: true)
        }
    }

    /// 表示中のデスクトップで、対象のアプリのウィンドウを後ろから前の順に一度ずつアクティブにし、
    /// 最後に、アプリを問わず最前面のウィンドウをアクティブにする
    private func activateWindowsInOrder() {
        guard let current = Desktop.current else { return }
        let windows = Windows.list()
            .filter { $0.desktops.contains(current) && $0.zOrder != nil }
            .sorted { $0.zOrder! > $1.zOrder! }
        let targets = windows.filter { window in
            NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier
                .map(Config.activateAllOnSwitchOf.contains) == true
        }
        for window in targets + windows.suffix(1) {
            // 途中で別のデスクトップへ切り替えられたら、引き戻さずにやめる(切り替え先の通知が、改めて処理する)
            guard Desktop.current == current else { return }
            do {
                try Desktop.activate(window: window)
            } catch {
                NSLog("切り替え先のウィンドウをアクティブにできなかった: \(error)")
            }
        }
    }

    /// フルスクリーンの Space を表示中など、番号がないときは "-" を出す
    private func updateStatusIcon(_ number: Int?) {
        guard let button = statusItem.button else { return }
        if let number, let url = Bundle.main.url(forResource: String(number), withExtension: "ico", subdirectory: "icons"),
           let image = NSImage(contentsOf: url) {
            image.size = NSSize(width: 18, height: 18)
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = number.map(String.init) ?? "-"
        }
    }

    /// アクティブなアプリでフォーカスされているウィンドウを1回だけ問い合わせ、強調表示と、閉じたときの処理の両方に使う
    private func checkFocusedWindow() {
        // VDMac 自身(ウィンドウ一覧)は対象にしない
        let app = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        let window = app == nil ? nil : Windows.focusedWindow()
        if Config.activateTopWhenWindowClosed {
            activateTopIfWindowClosed(appIsActive: app != nil, focused: window)
        }
        if Config.showActiveWindowHighlight {
            activeWindowHighlight.update(focused: window)
        }
    }

    /// フォーカスされていたウィンドウが閉じられたり最小化されたりして、アクティブなアプリのウィンドウがなくなったら、
    /// 最前面のウィンドウをアクティブにする。
    /// macOS はウィンドウを閉じてもアプリをアクティブのまま残し、アプリを終了すると Finder(デスクトップ)を
    /// アクティブにすることがあるため、そのままだとどのウィンドウもアクティブにならない。
    /// フォーカスがタイトルのないウィンドウ(Finder のデスクトップなど)に移っただけで、元のウィンドウが画面に残っているときは動かない。
    /// appIsActive: VDMac 以外のアプリがアクティブか
    private func activateTopIfWindowClosed(appIsActive: Bool, focused window: AXUIElement?) {
        guard appIsActive else {
            lastFocusedWindowID = nil
            return
        }
        if let window, let windowID = SkyLight.windowID(of: window), Windows.hasTitle(window) {
            lastFocusedWindowID = windowID
            return
        }
        guard let last = lastFocusedWindowID, !Windows.isOnScreen(last) else { return }
        lastFocusedWindowID = nil
        activateTopWindow(keepingFrontApp: false)
    }

    /// keepingFrontApp: アクティブなアプリのウィンドウが表示中のデスクトップにあれば、何もしない。
    /// 一覧から選んだウィンドウへ切り替えた場合に、別のウィンドウにアクティブを奪われないようにするため
    private func activateTopWindow(keepingFrontApp: Bool) {
        guard let current = Desktop.current else { return }
        let windows = Windows.list()
            .filter { $0.desktops.contains(current) && $0.zOrder != nil }
            .sorted { $0.zOrder! < $1.zOrder! }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if keepingFrontApp, windows.contains(where: { $0.pid == frontPID }) { return }
        guard let top = windows.first else { return }
        do {
            try Desktop.activate(window: top)
        } catch {
            NSLog("切り替え先の最前面ウィンドウをアクティブにできなかった: \(error)")
        }
    }
}
