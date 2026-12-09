import Cocoa

/// ディスプレイが一時的に消えて戻ったあと(KVM の切り替えなど)、ウィンドウを元のディスプレイの元の位置と大きさへ戻す。
/// 主モニタが消えると macOS は座標の原点を移してウィンドウを残りのディスプレイへ集め、戻ったときに元のディスプレイへ
/// 戻さないため、ウィンドウの位置をディスプレイからの相対位置で記録しておく。
final class WindowLayout {
    private struct Placement {
        /// ディスプレイの UUID
        let display: String
        /// ディスプレイの左上からの位置と大きさ
        let frame: CGRect
    }

    private static let interval: TimeInterval = 2
    /// ディスプレイがそろってから戻すまでの待ち時間。macOS がウィンドウを動かし終えるのを待つ
    private static let settleTime: TimeInterval = 2
    /// ディスプレイが欠けた状態がこれだけ続いたら、外されたとみなして今の構成を基準にする
    private static let missingTimeout: TimeInterval = 30

    /// 記録したときのディスプレイ(UUID)の組み合わせ
    private var baseline: Set<String> = []
    private var placements: [CGWindowID: Placement] = [:]
    /// 元の位置へ戻せていないウィンドウ。戻すまで記録を上書きしない
    private var pending: Set<CGWindowID> = []
    private var missingSince: Date?
    /// スリープ中か。スリープしている時間は、ディスプレイが欠けている時間に数えない
    private var asleep = false
    private var restoreNotBefore: Date?
    private var timer: Timer?

    func start() {
        baseline = Set(Self.displays().keys)
        check()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            self?.check() }
        // ディスプレイが消えている時間が確認の間隔より短くても見逃さないよう、構成が変わったらすぐ確認する
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.check()
        }
        // 他のデスクトップで戻せていないウィンドウを、そのデスクトップへ切り替えたらすぐ戻す
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.check()
        }
        // 蓋を閉じてスリープすると内蔵ディスプレイが欠けるが、外されたわけではないため、
        // スリープしていた時間を数えず、目覚めた時点から数え直す
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.asleep = true
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            asleep = false
            if missingSince != nil { missingSince = Date() }
            check()
        }
    }

    /// ディスプレイの構成を確かめ、戻せていないウィンドウのうち表示中のデスクトップにあるものを戻し、位置を記録する
    func check() {
        let displays = Self.displays()
        let current = Set(displays.keys)

        if !current.isSuperset(of: baseline) {
            // macOS が欠けたディスプレイのウィンドウを動かすため、この間は記録しない
            let since = missingSince ?? Date()
            missingSince = since
            if !asleep, Date().timeIntervalSince(since) >= Self.missingTimeout {
                // 外されたディスプレイの記録は戻す先がないため捨てる
                baseline = current
                placements = [:]
                pending = []
                missingSince = nil
            }
            return
        }

        if missingSince != nil {
            missingSince = nil
            pending = Set(placements.keys)
            restoreNotBefore = Date().addingTimeInterval(Self.settleTime)
        }
        if let restoreNotBefore, Date() < restoreNotBefore { return }
        restoreNotBefore = nil
        // ディスプレイが増えたときは、待たずに今の構成を基準にする
        baseline = current

        let windows = Windows.list()
        restore(windows, displays: displays)
        record(windows, displays: displays)
    }

    /// 表示中のデスクトップにあるウィンドウだけを戻し、他のデスクトップのものは表示されてから戻す
    private func restore(_ windows: [WindowInfo], displays: [String: CGRect]) {
        pending.formIntersection(windows.map(\.id))
        for window in windows where pending.contains(window.id) {
            guard let placement = placements[window.id], let display = displays[placement.display] else {
                pending.remove(window.id)
                continue
            }
            let target = placement.frame.offsetBy(dx: display.minX, dy: display.minY)
            if window.frame != target {
                guard let element = Windows.axElement(pid: window.pid, windowID: window.id) else { continue }
                Self.setFrame(element, target)
            }
            pending.remove(window.id)
        }
    }

    private func record(_ windows: [WindowInfo], displays: [String: CGRect]) {
        var next: [CGWindowID: Placement] = [:]
        for window in windows {
            if pending.contains(window.id) {
                next[window.id] = placements[window.id]
                continue
            }
            // ウィンドウの中心があるディスプレイに属するとみなす
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            guard let (uuid, bounds) = displays.first(where: { $0.value.contains(center) }) else { continue }
            next[window.id] = Placement(display: uuid, frame: window.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY))
            placements = next
        }
    }

    private static func setFrame(_ element: AXUIElement, _ frame: CGRect) {
        var origin = frame.origin
        var size = frame.size
        let sizeValue = AXValueCreate(.cgSize, &size)!
        // 2つのディスプレイにまたがっている間は大きさの変更が無視されるため、今いるディスプレイの上で大きさを合わせてから移す。
        // 小さいディスプレイから大きいウィンドウを戻すときは、最初の変更が今いるディスプレイに収まる大きさに縮められるため、
        // 移したあとにもう一度合わせる
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
    }

    /// 接続中のディスプレイの UUID と、主モニタの左上を原点とする位置と大きさ
    private static func displays() -> [String: CGRect] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        var result: [String: CGRect] = [:]
        for id in ids {
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { continue }
            result[CFUUIDCreateString(nil, uuid) as String] = CGDisplayBounds(id)
        }
        return result
    }
}
