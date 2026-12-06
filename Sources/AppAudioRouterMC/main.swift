import AppKit

// Plain AppKit entry point. A SwiftUI `App` needs at least one scene, and its placeholder
// Settings scene would pop up as an empty window when macOS launches or reopens the app.
// The menu bar icon and its panel live in AppDelegate (MenuPanel.swift).
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
