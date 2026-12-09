import Cocoa

/// ピン留めしたウィンドウを、デスクトップを切り替えるたびに切り替え先へ移し、すべてのデスクトップに出ているようにする。
/// macOS はウィンドウ単位で「すべてのデスクトップに表示」を他のアプリのウィンドウに設定できないため、移動で代わりにする。
/// ピン留めはメモリにだけ持つため、VDMac を終了すると解ける(ウィンドウはその時点のデスクトップに残る)。
final class WindowPins {
    /// ピン留めしたウィンドウと、ピン留めしたときのデスクトップ番号(解除したときに戻す先)
    private var origins: [CGWindowID: Int] = [:]

    func isPinned(_ windowID: CGWindowID) -> Bool {
        origins[windowID] != nil
    }

    /// ピン留めしていなければピン留めして表示中のデスクトップへ移し、していれば解除して元のデスクトップへ戻す。
    /// 複数のデスクトップに属するウィンドウ(Dock で「すべてのデスクトップ」に割り当てたもの)は対象外
    func toggle(_ window: WindowInfo) {
        let destination: Int
        if let origin = origins.removeValue(forKey: window.id) {
            destination = origin
        } else if window.desktops.count == 1, let current = Desktop.current {
            origins[window.id] = window.desktops[0]
            destination = current
        } else {
            return
        }

        if window.desktops == [destination] { return }
        do {
            try Desktop.move(windows: [window.id], to: destination)
        } catch {
            NSLog("ピン留めを付け外ししたウィンドウを移せなかった: \(error)")
        }
    }

    /// ピン留めしたウィンドウを、表示中のデスクトップへ移す。デスクトップを切り替えたときに呼ぶ
    func followCurrentDesktop() {
        guard !origins.isEmpty, let current = Desktop.current else { return }
        let windows = Windows.list()
        // 閉じたウィンドウはピン留めから外す
        let existing = Set(windows.map(\.id))
        origins = origins.filter { existing.contains($0.key) }
        let toMove = windows.filter { origins[$0.id] != nil && $0.desktops != [current] }.map(\.id)
        if toMove.isEmpty { return }
        do {
            try Desktop.move(windows: toMove, to: current)
        } catch {
            NSLog("ピン留めしたウィンドウを移せなかった: \(error)")
        }
    }
}
