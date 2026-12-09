import Cocoa

/// アクティブなウィンドウのタイトルバーに半透明の色を重ね、縁の内側に線を引いて、どのウィンドウがアクティブかを分かるようにする。
/// 描く範囲はウィンドウのあるディスプレイの内側に切り詰めるため、隣のディスプレイにはみ出さない
final class ActiveWindowHighlight {
    /// 閉じるボタンがないウィンドウでは、標準的なタイトルバー(閉じるボタンの中心が上端から 14pt)とみなす
    private static let defaultCloseButtonCenter: CGFloat = 14

    private struct Shape: Equatable {
        /// アクティブなウィンドウの範囲(画面の左下を原点とする AppKit の座標系)
        let window: CGRect
        let titleBarHeight: CGFloat
        let cornerRadius: CGFloat
        /// window をディスプレイの範囲で切り詰めたもの。この範囲に描く
        let visible: CGRect
    }

    /// タイトルバーの塗りと縁の線を描く。形の一部が切り詰められて範囲の外に出ていても、内側だけを描く
    private final class ShapeView: NSView {
        /// このビューの座標系でのウィンドウの範囲
        var windowRect: CGRect = .zero
        var titleBarHeight: CGFloat = 0
        var cornerRadius: CGFloat = 0

        override func draw(_ dirtyRect: NSRect) {
            let titleBar = CGRect(x: windowRect.minX, y: windowRect.maxY - titleBarHeight,
                                   width: windowRect.width, height: titleBarHeight)
            Config.activeWindowHighlightColor.setFill()
            Self.topRoundedPath(titleBar, radius: cornerRadius).fill()

            let width = Config.activeWindowBorderWidth
            guard width > 0 else { return }
            // 線の中心を内側へ半分ずらし、線の全体がウィンドウの内側に収まるようにする
            let inset = windowRect.insetBy(dx: width / 2, dy: width / 2)
            let radius = max(cornerRadius - width / 2, 0)
            let border = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)
            border.lineWidth = width
            Config.activeWindowBorderColor.setStroke()
            border.stroke()
        }

        /// 上の2つの角だけを丸めた四角
        private static func topRoundedPath(_ rect: CGRect, radius: CGFloat) -> NSBezierPath {
            let r = min(radius, rect.width / 2, rect.height)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.minX, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - r))
            path.appendArc(withCenter: NSPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: 0, endAngle: 90)
            path.line(to: NSPoint(x: rect.minX + r, y: rect.maxY))
            path.appendArc(withCenter: NSPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: 90, endAngle: 180)
            path.close()
            return path
        }
    }

    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
    private let view = ShapeView()
    private var shown: Shape?

    init() {
        panel.level = .floating
        panel.isOpaque = false
        panel.hasShadow = false
        panel.backgroundColor = .clear
        // クリックを下のウィンドウへ通す
        panel.ignoresMouseEvents = true
        // どのデスクトップでも、フルスクリーンのアプリの上でも出す
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = view
    }

    /// アクティブなウィンドウに合わせて描き直す。形が変わったときだけ描き直す。nil なら隠す
    func update(focused window: AXUIElement?) {
        let shape = window.flatMap(shape(of:))
        if shape == shown { return }
        shown = shape
        guard let shape else {
            panel.orderOut(nil)
            return
        }
        panel.setFrame(shape.visible, display: false)
        view.windowRect = shape.window.offsetBy(dx: -shape.visible.minX, dy: -shape.visible.minY)
        view.titleBarHeight = shape.titleBarHeight
        view.cornerRadius = shape.cornerRadius
        view.needsDisplay = true
        panel.orderFrontRegardless()
    }

    /// ウィンドウに重ねる形。重ねられないウィンドウ(最小化しているものなど)なら nil
    private func shape(of window: AXUIElement) -> Shape? {
        guard let frame = Windows.frame(of: window), let primary = NSScreen.screens.first else { return nil }

        // タイトルバーの高さと角の丸みは読めないため、閉じるボタンの位置から推し量る。
        // 閉じるボタンはタイトルバー(ツールバーと一体のものを含む)の縦の中央にあり、
        // タイトルバーが高いウィンドウほど角の丸みも大きい
        var button: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button)
        let buttonFrame = button.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? Windows.frame(of: $0 as! AXUIElement) : nil }
        let center = buttonFrame.map { $0.midY - frame.minY } ?? Self.defaultCloseButtonCenter

        // Accessibility API は主モニタの左上が原点で下向き、AppKit は主モニタの左下が原点で上向き
        let flipped = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        // ウィンドウの中心があるディスプレイの範囲に切り詰める
        let point = CGPoint(x: flipped.midX, y: flipped.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return nil }
        let visible = flipped.intersection(screen.frame)
        if visible.isEmpty { return nil }
        return Shape(window: flipped, titleBarHeight: min(center * 2, frame.height), cornerRadius: center,
                     visible: visible)
    }
}
