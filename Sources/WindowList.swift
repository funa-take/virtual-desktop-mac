import Carbon
import Cocoa

/// 全デスクトップのウィンドウ一覧画面
final class WindowList: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private struct Row {
        let window: WindowInfo
        /// nil はすべてのデスクトップに出ているウィンドウ(ピン留めしたもの、Dock で「すべてのデスクトップ」に割り当てたアプリのもの)
        let desktop: Int?
        let icon: NSImage?
        /// WS 列の表示
        var desktopText: String { desktop.map(String.init) ?? "*" }
        /// 絞り込みの対象(タイトルとアプリ名、小文字)
        let searchText: String
    }

    private static let font = NSFont.systemFont(ofSize: 15)

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 480),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private var allRows: [Row] = []
    private var rows: [Row] = []
    /// 一覧から Move / Gather でウィンドウを移したあとに呼ぶ
    var onWindowsMoved: (() -> Void)?
    /// 一覧を閉じたが、どのウィンドウもアクティブにしなかった(Esc、Exit ボタン、ピン留めの解除だけ)ときに呼ぶ
    var onNothingActivated: (() -> Void)?
    private var keyMonitor: Any?
    /// 複数のウィンドウを順にアクティブにする間は、一覧からフォーカスが外れても閉じない
    private var suppressClose = false

    private let pins: WindowPins

    init(pins: WindowPins) {
        self.pins = pins
        super.init()

        panel.level = .floating
        panel.isReleasedWhenClosed = false
        // 開いたときに、前回表示したデスクトップへ戻らず表示中のデスクトップに出す
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.delegate = self

        searchField.placeholderString = "[1-9 or *] keywords"
        searchField.font = Self.font
        searchField.delegate = self

        let columns: [(id: String, title: String, width: CGFloat)] = [("desktop", "WS", 32), ("icon", "", 20), ("title", "Name", 600)]
        for column in columns {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.id))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableView.addTableColumn(tableColumn)
        }
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.allowsMultipleSelection = true
        tableView.rowHeight = 26
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(tableClicked)

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true

        let hint = NSTextField(labelWithString: """
            [Enter / M / Ctrl+M]: Move Selected Windows Here    [G / Ctrl+G]: Gather Windows
            [Click / A / Ctrl+A]: Activate Selected Window    [P / Ctrl+P]: (Un)Pin Selected Windows
            [Shift]: Keep List Open
            """)
        let exitButton = NSButton(title: "Exit", target: self, action: #selector(exitButtonClicked))
        let moveButton = NSButton(title: "Move", target: self, action: #selector(moveButtonClicked))
        let buttons = NSStackView(views: [exitButton, moveButton])

        let stack = NSStackView(views: [searchField, scrollView, hint, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        for view in [searchField, scrollView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
        }
        panel.contentView = stack
    }

    func show() {
        reload()
        searchField.stringValue = ""
        applyFilter()
        selectRow(0)

        if let screen = NSScreen.screens.first {
            // 高さはメインのモニタに対する割合で決める。小さいモニタでも画面に収まる
            let height = (screen.visibleFrame.height * Config.windowListHeightRatio).rounded()
            let top = panel.frame.maxY
            panel.setContentSize(NSSize(width: panel.contentLayoutRect.width, height: height))
            panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: top))
        }
        if Config.centerOnPrimaryMonitor, let screen = NSScreen.screens.first {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        }

        bringToFront()
        panel.makeFirstResponder(searchField)
    }

    private func close() {
        panel.orderOut(nil)
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func cancel() {
        close()
        onNothingActivated?()
    }

    private func bringToFront() {
        // メニューバー常駐アプリは自分からアクティブにならないと、キー入力を受けられない
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        // 他のアプリにアクティブが移ったあとは NSApp.activate() が無視されるため、ウィンドウサーバーに直接頼む
        if !NSApp.isActive {
            SkyLight.makeFrontWindow(pid: getpid(), windowID: CGWindowID(panel.windowNumber))
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handleKeyDown(event) == true ? nil : event
            }
        }
    }

    private func reload() {
        let current = Desktop.current
        panel.title = "Window List — Current Desktop: \(current.map(String.init) ?? "-")"

        var icons: [pid_t: NSImage] = [:]
        let rows = Windows.list().compactMap { window -> Row? in
            let desktop = window.desktops.count == 1 && !pins.isPinned(window.id) ? window.desktops[0] : nil
            if Config.hideCurrentDesktopWindow, let desktop, desktop == current { return nil }
            if icons[window.pid] == nil {
                icons[window.pid] = NSRunningApplication(processIdentifier: window.pid)?.icon
            }
            return Row(window: window, desktop: desktop, icon: icons[window.pid],
                       searchText: "\(window.title) \(window.appName)".lowercased())
        }
        // デスクトップ番号の順に並べ、各デスクトップの中は前面の順で、最小化したウィンドウはその後ろに並べる。
        // 複数のデスクトップに属するウィンドウは、どのデスクトップの並びにも入れられないため最後に並べる。
        // 順が同じ行(最小化したウィンドウどうし)は取得した順を保つ
        func sortKey(_ row: Row, _ index: Int) -> (Int, Int, Int) {
            (row.desktop ?? Int.max, row.window.zOrder ?? Int.max, index)
        }
        allRows = rows.enumerated()
            .sorted { sortKey($0.element, $0.offset) < sortKey($1.element, $1.offset) }
            .map(\.element)
    }

    /// 検索語の先頭が数字ならそのデスクトップ、* なら複数のデスクトップに属するウィンドウに絞り込み、
    /// 残りの語はすべて含むものに絞る
    private func applyFilter() {
        var tokens = searchField.stringValue.lowercased().split(separator: " ").map(String.init)
        var desktopToken: String?
        if let first = tokens.first, first == "*" || Int(first) != nil {
            desktopToken = first
            tokens.removeFirst()
        }
        rows = allRows.filter { row in
            (desktopToken == nil || row.desktopText == desktopToken) && tokens.allSatisfy { row.searchText.contains($0) }
        }
        tableView.reloadData()
    }

    private func selectRow(_ index: Int) {
        guard !rows.isEmpty else { return }
        let clamped = min(max(index, 0), rows.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: clamped), byExtendingSelection: false)
        tableView.scrollRowToVisible(clamped)
    }

    private func moveSelection(by delta: Int) {
        let current = tableView.selectedRowIndexes.last ?? 0
        selectRow(current + delta)
    }

    private var rowsPerPage: Int {
        max(Int(tableView.visibleRect.height / tableView.rowHeight) - 1, 1)
    }

    // MARK: - 操作

    /// 文字キーは検索語の入力に使うため、検索欄にフォーカスがあるときは Ctrl を併用したときだけ操作として扱う
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keepOpen = flags.contains(.shift)
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            move(keepOpen: keepOpen)
            return true
        case kVK_Escape:
            cancel()
            return true
        default:
            break
        }

        let inSearchField = panel.firstResponder === searchField.currentEditor()
        guard !inSearchField || flags.contains(.control) else { return false }
        switch Int(event.keyCode) {
        case kVK_ANSI_M: move(keepOpen: keepOpen)
        case kVK_ANSI_A: activateSelected()
        case kVK_ANSI_G: gather()
        case kVK_ANSI_P: togglePin(keepOpen: keepOpen)
        default: return false
        }
        return true
    }

    @objc private func tableClicked() {
        // Cmd / Shift を押しながらのクリックは複数選択の操作として残す
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard tableView.clickedRow >= 0, flags.isDisjoint(with: [.command, .shift]) else { return }
        activate(rows[tableView.clickedRow])
    }

    @objc private func exitButtonClicked() {
        cancel()
    }

    @objc private func moveButtonClicked() {
        move(keepOpen: false)
    }

    private func activateSelected() {
        guard let index = tableView.selectedRowIndexes.first else { return }
        activate(rows[index])
    }

    private func activate(_ row: Row) {
        close()
        do {
            try Desktop.activate(window: row.window)
        } catch {
            NSLog("ウィンドウをアクティブにできなかった: \(error)")
        }
    }

    /// 選択中のウィンドウを現在のデスクトップへ移す
    private func move(keepOpen: Bool) {
        bringHere(tableView.selectedRowIndexes.map { rows[$0] }, keepOpen: keepOpen)
    }

    /// 一覧に表示中の全ウィンドウを現在のデスクトップへ集める
    private func gather() {
        bringHere(rows, keepOpen: false)
    }

    private func bringHere(_ targets: [Row], keepOpen: Bool) {
        guard let current = Desktop.current, !targets.isEmpty else { return }

        if !keepOpen { close() }
        suppressClose = true
        // すべてのデスクトップに出ているウィンドウはすでに表示中のデスクトップにあるため、移さずにアクティブにだけする
        let toMove = targets.filter { $0.desktop != nil }.map(\.window.id)
        if !toMove.isEmpty {
            do {
                try Desktop.move(windows: toMove, to: current)
            } catch {
                NSLog("ウィンドウを移動できなかった: \(error)")
            }
            onWindowsMoved?()
        }

        finish(activating: Config.activateAfterMove ? targets.map(\.window) : [], keepOpen: keepOpen)
    }

    /// 選択中のウィンドウのピン留めを付けたり外したりする。付けたウィンドウは表示中のデスクトップへ移る
    private func togglePin(keepOpen: Bool) {
        let windows = tableView.selectedRowIndexes.map { rows[$0].window }
        if windows.isEmpty { return }

        if !keepOpen { close() }
        suppressClose = true
        for window in windows {
            pins.toggle(window)
        }
        let pinned = windows.filter { pins.isPinned($0.id) }
        finish(activating: Config.activateAfterMove ? pinned : [], keepOpen: keepOpen)
    }

    /// 操作のあと、ウィンドウをアクティブにして、一覧を閉じずに続けるなら作り直す。
    /// アクティブにするウィンドウがなく一覧も閉じるなら、VDMac がアクティブのまま残らないよう onNothingActivated を呼ぶ
    private func finish(activating windows: [WindowInfo], keepOpen: Bool) {
        // 一覧の下から順にアクティブにし、一番上の行を最前面にする
        for window in windows.reversed() {
            do {
                try Desktop.activate(window: window)
            } catch {
                NSLog("ウィンドウをアクティブにできなかった: \(error)")
            }
        }

        guard keepOpen else {
            suppressClose = false
            if windows.isEmpty { onNothingActivated?() }
            return
        }

        // アクティブ化による前面の順の変化と、一覧からフォーカスが外れた通知は遅れて届くため、
        // 少し待ってから一覧を作り直し、フォーカスを戻してから閉じる抑止を解く
        let selected = tableView.selectedRowIndexes.first ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
            reload()
            applyFilter()
            selectRow(selected)
            bringToFront()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in suppressClose = false }
        }
    }

    // MARK: - NSSearchFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        applyFilter()
        selectRow(0)
    }

    /// 検索欄にフォーカスがあるまま、一覧の選択を動かせるようにする
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): moveSelection(by: -rowsPerPage)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): moveSelection(by: rowsPerPage)
        default: return false
        }
        return true
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        if !suppressClose { close() }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        switch tableColumn?.identifier.rawValue {
        case "icon":
            let imageView = NSImageView()
            imageView.image = item.icon
            return imageView
        case "desktop":
            let label = NSTextField(labelWithString: item.desktopText)
            label.font = Self.font
            label.alignment = .right
            return label
        default:
            let label = NSTextField(labelWithString: item.window.title)
            label.font = Self.font
            label.lineBreakMode = .byTruncatingTail
            return label
        }
    }
}
