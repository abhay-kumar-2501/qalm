import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
MainMenu.install(on: app, delegate: delegate)
app.run()
