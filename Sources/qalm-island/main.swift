import AppKit

// The Island-only app: the Island, its sensors and the calendar activity, nothing else.
let app = NSApplication.shared
let delegate = IslandAppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
MainMenu.install(on: app, delegate: delegate)
app.run()
