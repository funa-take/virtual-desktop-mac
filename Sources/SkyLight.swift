import Cocoa
import MachO

/// macOS の非公開関数の呼び出し。
/// 関数が見つからない場合(macOS の更新で削除・改名された場合)は、最初に使った時点でプロセスを終了する。
enum SkyLight {
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    private static let hiServices = dlopen(
        "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices",
        RTLD_NOW)

    private static func symbol<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as type: T.Type) -> T {
        guard let pointer = dlsym(handle, name) else { fatalError("非公開関数 \(name) が見つからない") }
        return unsafeBitCast(pointer, to: type)
    }

    private static let SLSMainConnectionID = symbol(
        skyLight, "SLSMainConnectionID", as: (@convention(c) () -> Int32).self)
    private static let SLSCopyManagedDisplaySpaces = symbol(
        skyLight, "SLSCopyManagedDisplaySpaces", as: (@convention(c) (Int32) -> Unmanaged<CFArray>?).self)
    private static let SLSCopySpacesForWindows = symbol(
        skyLight, "SLSCopySpacesForWindows", as: (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?).self)
    private static let SLSCopyWindowsWithOptionsAndTags = symbol(
        skyLight, "SLSCopyWindowsWithOptionsAndTags",
        as: (@convention(c) (Int32, UInt32, CFArray, UInt32, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>)
            -> Unmanaged<CFArray>?).self)

    private static let _SLPSSetFrontProcessWithOptions = symbol(
        skyLight, "_SLPSSetFrontProcessWithOptions",
        as: (@convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> CGError).self)
    private static let SLPSPostEventRecordTo = symbol(
        skyLight, "SLPSPostEventRecordTo",
        as: (@convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) ->
            CGError).self)
    private static let GetProcessForPID = symbol(
        hiServices, "GetProcessForPID",
        as: (@convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus).self)
    private static let _AXUIElementGetWindow = symbol(
        hiServices, "_AXUIElementGetWindow",
        as: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)

    private static let connection = SLSMainConnectionID()

    /// ディスプレイごとの Space 情報("Spaces" に各 Space の "id64" と "type"、"Current Space" に表示中の Space)
    static func managedDisplaySpaces() -> [[String: Any]] {
        SLSCopyManagedDisplaySpaces(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
    }

    /// ウィンドウが属する Space ID。ウィンドウが存在しない場合は空
    static func spaces(ofWindow windowID: CGWindowID) -> [UInt64] {
        // 0x7 = 通常・フルスクリーン・システムの全種類の Space
        SLSCopySpacesForWindows(connection, 0x7, [windowID] as CFArray)?.takeRetainedValue() as? [UInt64]
            ?? []
    }

    /// Space にあるウィンドウ ID を前面にあるものから順に返す。表示していない Space でも前面の順になる
    static func windows(inSpace spaceID: UInt64) -> [CGWindowID] {
        var setTags: UInt64 = 0
        var clearTags: UInt64 = 0
        // owner 0 と options 0x2 で、他のプロセスのウィンドウも含める
        return SLSCopyWindowsWithOptionsAndTags(connection, 0, [spaceID] as CFArray, 0x2, &setTags, &clearTags)?
            .takeRetainedValue() as? [CGWindowID] ?? []
    }

    /// ウィンドウを Space へ移す要求を出す。反映は非同期で、移ったかどうかは返さない
    static func requestMove(windows windowIDs: [CGWindowID], toSpace spaceID: UInt64) {
        let windows = windowIDs.map { NSNumber(value: Int32(bitPattern: $0)) } as CFArray
        let operation = initMoveOperation(allocMoveOperation(moveOperationClass, allocSelector)!,
                                           initMoveSelector, windows, spaceID)!
        _ = performBridgedOperation(operation)
    }

    /// 指定ウィンドウをアプリの最前面かつキーウィンドウにする。表示中のデスクトップは切り替えない
    static func makeFrontWindow(pid: pid_t, windowID: CGWindowID) {
        var psn = ProcessSerialNumber()
        _ = GetProcessForPID(pid, &psn)
        // 0x200 = kCPSUserGenerated
        _ = _SLPSSetFrontProcessWithOptions(&psn, windowID, 0x200)

        // ウィンドウサーバーへ「キーウィンドウにする」イベントを直接送る(yabai と同じバイト列)
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: windowID) { for (i, b) in $0.enumerated() { bytes[0x3c + i] = b } }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = SLPSPostEventRecordTo(&psn, &bytes)
        bytes[0x08] = 0x02
        _ = SLPSPostEventRecordTo(&psn, &bytes)
    }

    /// Accessibility API のウィンドウ要素に対応する CGWindowID
    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var windowID: CGWindowID = 0
        return _AXUIElementGetWindow(element, &windowID) == .success ? windowID : nil
    }

    // MARK: - ウィンドウ移動の内部処理

    // 公開されている SLSMoveWindowsToManagedSpace などは他アプリのウィンドウに効かないため、この内部処理を使う。
    // 公開シンボルではないため dlsym では引けず、SkyLight のシンボル表を走査して探す
    private static let performBridgedOperation = unsafeBitCast(
        findLocalSymbol(
            "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation"),
        to: (@convention(c) (UnsafeMutableRawPointer) -> Int64).self)

    private static let moveOperationClass: AnyClass = {
        _ = skyLight
        guard let cls = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") else {
            fatalError("非公開クラス SLSBridgedMoveWindowsToManagedSpaceOperation が見つからない")
        }
        return cls
    }()
    private static let allocSelector = NSSelectorFromString("alloc")
    private static let initMoveSelector = NSSelectorFromString("initWithWindows:spaceID:")
    private static let allocMoveOperation = unsafeBitCast(
        method_getImplementation(class_getClassMethod(moveOperationClass, allocSelector)!),
        to: (@convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?).self)
    private static let initMoveOperation = unsafeBitCast(
        method_getImplementation(class_getInstanceMethod(moveOperationClass, initMoveSelector)!),
        to: (@convention(c) (UnsafeMutableRawPointer, Selector, CFArray, UInt64) ->
            UnsafeMutableRawPointer?).self)

    private static func findLocalSymbol(_ name: String) -> UnsafeRawPointer {
        _ = skyLight
        for i in 0..<_dyld_image_count() {
            guard let imageName = _dyld_get_image_name(i), String(cString: imageName).hasSuffix("/SkyLight"),
                  let header = _dyld_get_image_header(i), header.pointee.magic == MH_MAGIC_64 else { continue }
            let slide = _dyld_get_image_vmaddr_slide(i)
            var linkedit: segment_command_64?
            var symtab: symtab_command?
            var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
            for _ in 0..<header.pointee.ncmds {
                let loadCommand = command.load(as: load_command.self)
                if loadCommand.cmd == LC_SEGMENT_64 {
                    let segment = command.load(as: segment_command_64.self)
                    let segmentName = withUnsafeBytes(of: segment.segname) {
                        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                    }
                    if segmentName == SEG_LINKEDIT { linkedit = segment }
                } else if loadCommand.cmd == LC_SYMTAB {
                    symtab = command.load(as: symtab_command.self)
                }
                command = command.advanced(by: Int(loadCommand.cmdsize))
            }
            guard let linkedit, let symtab else { break }
            let base = Int(linkedit.vmaddr) + slide - Int(linkedit.fileoff)
            let symbols = UnsafePointer<nlist_64>(bitPattern: base + Int(symtab.symoff))!
            let strings = UnsafePointer<CChar>(bitPattern: base + Int(symtab.stroff))!
            for j in 0..<Int(symtab.nsyms) {
                let entry = symbols[j]
                if entry.n_un.n_strx != 0, entry.n_value != 0, strcmp(strings + Int(entry.n_un.n_strx), name) == 0 {
                    return UnsafeRawPointer(bitPattern: Int(entry.n_value) + slide)!
                }
            }
            break
        }
        fatalError("非公開関数 \(name) が見つからない")
    }
}
