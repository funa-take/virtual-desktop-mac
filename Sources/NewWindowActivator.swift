import Cocoa

/// 指定したアプリ(Config.activateNewWindowsOf)で新しく開いたウィンドウを、アクティブにする。
/// xpra のように、裏でウィンドウを開いてアクティブにしないアプリのためのもの。
/// Accessibility API の「ウィンドウができた」通知で動くため、定期的な確認はしない
final class NewWindowActivator {
    /// できたウィンドウがタイトルを持つまで待つ上限と、確かめる間隔
    private static let titleTimeout: TimeInterval = 1
    private static let titleRetryInterval: TimeInterval = 0.1
    /// 起動した直後のアプリは Accessibility API に答えられず、通知の登録に失敗するため、やり直す間隔と回数
    private static let registerRetryInterval: TimeInterval = 1
    private static let registerRetryCount = 30

    /// 対象のアプリ(pid)ごとの通知の登録
    private var observers: [pid_t: AXObserver] = [:]

    func start() {
        for app in NSWorkspace.shared.runningApplications { observe(app) }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] in
            if let app = $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.observe(app) }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] in
            if let app = $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.unobserve(app.processIdentifier)
            }
        }
    }

    private func observe(_ app: NSRunningApplication, retriesLeft: Int = registerRetryCount) {
        guard let bundleID = app.bundleIdentifier, Config.activateNewWindowsOf.contains(bundleID),
              !app.isTerminated, observers[app.processIdentifier] == nil else { return }
        var observer: AXObserver?
        let created = AXObserverCreate(app.processIdentifier, { _, element, _, refcon in
            guard let refcon else { return }
            Unmanaged<NewWindowActivator>.fromOpaque(refcon).takeUnretainedValue().windowCreated(element)
        }, &observer)
        guard created == .success, let observer,
              AXObserverAddNotification(observer, AXUIElementCreateApplication(app.processIdentifier),
                                         kAXWindowCreatedNotification as CFString,
                                         Unmanaged.passUnretained(self).toOpaque()) == .success else {
            if retriesLeft > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.registerRetryInterval) { [weak self] in
                    self?.observe(app, retriesLeft: retriesLeft - 1)
                }
            } else {
                NSLog("新しく開いたウィンドウの通知を登録できなかった: \(bundleID)")
            }
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[app.processIdentifier] = observer
    }

    private func unobserve(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func windowCreated(_ element: AXUIElement) {
        guard let windowID = SkyLight.windowID(of: element) else { return }
        activate(windowID, deadline: Date().addingTimeInterval(Self.titleTimeout))
    }

    /// できた直後はタイトルがなく、アクティブにする対象(Windows.list)に入らないことがあるため、入るまで待つ
    private func activate(_ windowID: CGWindowID, deadline: Date) {
        if let window = Windows.list().first(where: { $0.id == windowID }) {
            do {
                try Desktop.activate(window: window)
            } catch {
                NSLog("新しく開いたウィンドウをアクティブにできなかった: \(error)")
            }
            return
        }
        guard Date() < deadline else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.titleRetryInterval) { [weak self] in
            self?.activate(windowID, deadline: deadline)
        }
    }
}
