import Cocoa

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// Dock にアイコンを出さず、メニューバーだけに常駐する
app.setActivationPolicy(.accessory)
app.run()
