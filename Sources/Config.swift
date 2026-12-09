import Carbon
import Cocoa

enum HotKeyAction {
    /// ウィンドウ一覧を表示する
    case showList
    /// アクティブなウィンドウを指定番号のデスクトップへ移す
    case moveWindow(desktop: Int)
    /// アクティブなウィンドウを、閉じるボタンを押したときと同じように閉じる(タブがあってもウィンドウごと閉じる)
    case closeWindow
}

struct HotKey {
    /// cmdKey / shiftKey / optionKey / controlKey の組み合わせ
    let modifiers: Int
    /// kVK_*(物理キーの位置。JIS 配列でも英字キーは同じ値)
    let keyCode: Int
    let action: HotKeyAction
}

/// アプリ全体の設定。変更したら build.sh で作り直す
enum Config {
    /// グローバルホットキー。
    /// デスクトップの切り替えは macOS 標準のショートカット(システム設定 → キーボード → キーボードショートカット →
    /// Mission Control)で行うため、ここには含めない
    static let hotKeys: [HotKey] = {
        // デスクトップ1〜9 の順。標準の「デスクトップN へ切り替え」と同じキーを使う
        let moveKeys = [kVK_ANSI_U, kVK_ANSI_I, kVK_ANSI_O, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
                        kVK_ANSI_M, kVK_ANSI_Comma, kVK_ANSI_Period]
        let moveHotKeys = moveKeys.enumerated().map { index, key in
            HotKey(modifiers: optionKey | cmdKey | shiftKey, keyCode: key, action: .moveWindow(desktop: index + 1))
        }
        let listHotKeys = [
            // JIS 配列で \ を入力するキーは2つある(¥ キーと、右 Shift の左の「ろ」キー)ため両方登録する
            HotKey(modifiers: cmdKey | shiftKey, keyCode: kVK_JIS_Yen, action: .showList),
            HotKey(modifiers: cmdKey | shiftKey, keyCode: kVK_JIS_Underscore, action: .showList),
            HotKey(modifiers: optionKey, keyCode: kVK_ANSI_Q, action: .showList),
        ]
        // macOS の「アクティブなウインドウまたは次のウインドウにフォーカスを移動」(Ctrl+F4) はオフにしておく
        let closeHotKey = HotKey(modifiers: controlKey, keyCode: kVK_F4, action: .closeWindow)
        return listHotKeys + moveHotKeys + [closeHotKey]
    }()

    /// 現在のデスクトップのウィンドウを一覧から隠すか
    static let hideCurrentDesktopWindow = false

    /// 一覧から Move / Gather したあと、移したウィンドウをアクティブにするか。
    /// 一覧の下の行から順にアクティブにするため、一番上の行が最前面になる
    static let activateAfterMove = true

    /// 一覧をメインのモニタ(メニューバーのあるモニタ)の中央に出すか。false なら前回閉じた位置に出す
    static let centerOnPrimaryMonitor = true

    /// 一覧の高さ。メインのモニタ(メニューバーを除いた高さ)に対する割合
    static let windowListHeightRatio: CGFloat = 0.8

    /// アクティブなウィンドウのタイトルバーに色を重ね、縁に線を引いて表示するか
    static let showActiveWindowHighlight = true

    /// タイトルバーに重ねる色。下のタイトルバーが透けて見えるよう、半透明にする
    static let activeWindowHighlightColor = NSColor.systemBlue.withAlphaComponent(0.25)

    /// ウィンドウの縁(内側)に引く線の色
    static let activeWindowBorderColor = NSColor.systemBlue.withAlphaComponent(0.8)

    /// ウィンドウの縁に引く線の太さ(pt)。0 なら引かない
    static let activeWindowBorderWidth: CGFloat = 2

    /// デスクトップ切り替え時に番号を画面中央へ一時表示するか
    static let showDesktopNumber = true

    /// 番号の表示時間(秒)
    static let showDesktopNumberDuration: TimeInterval = 0.5

    /// ウィンドウを閉じたり最小化したりして、アクティブなアプリのウィンドウがなくなったとき、
    /// 今のデスクトップで最前面のウィンドウを自動でアクティブにするか
    static let activateTopWhenWindowClosed = true

    /// 新しく開いたウィンドウを自動でアクティブにするアプリ(バンドル ID)。
    /// 裏でウィンドウを開いてアクティブにしないアプリ(xpra など)を指定する
    static let activateNewWindowsOf: Set<String> = ["org.xpra.xpra"]

    /// 切り替え後、切り替え先で、ウィンドウを後ろから前の順に一度ずつアクティブにするアプリ(バンドル ID)。空ならしない。
    /// アプリごとの「最後にアクティブだったウィンドウ」が、切り替え先のものになる。
    /// (Chrome などは、HTML を開くとき、最後にアクティブだったウィンドウに開くため、別のデスクトップのウィンドウが選ばれる)
    /// 最後は、アプリを問わず切り替え先の最前面のウィンドウをアクティブにする
    static let activateAllOnSwitchOf: Set<String> = ["com.google.Chrome"]

    /// 切り替え後、切り替え先で最前面のウィンドウを自動でアクティブにするか。
    /// 切り替える前にアクティブだったアプリのウィンドウが切り替え先にあれば、そのままにする
    static let activateTopOnSwitch = true
}
