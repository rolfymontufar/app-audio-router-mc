import AppKit
import Combine
import SwiftUI

/// Owns the menu bar icon and the panel it opens.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: RouterModel!
    private var statusItem: NSStatusItem!
    private var panel: MenuPanelController!
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = RouterModel()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)

        panel = MenuPanelController(rootView: MenuContent(model: model))
        panel.onShow = { [weak self] in self?.model.menuOpened() }

        model.$isRouting
            .receive(on: RunLoop.main)
            .sink { [weak self] routing in
                let image = NSImage(systemSymbolName: routing ? "hifispeaker.fill" : "hifispeaker",
                                    accessibilityDescription: "AppAudioRouterMC")
                image?.isTemplate = true
                self?.statusItem.button?.image = image
            }
            .store(in: &cancellables)
    }

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        panel.isVisible ? panel.hide() : panel.show(below: button)
    }
}

/// A borderless panel attached right under the menu bar icon, with rounded corners,
/// a short fade, and closing on a click outside or Escape.
final class MenuPanelController {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    var onShow: (() -> Void)?
    var isVisible: Bool { panel.isVisible && panel.alphaValue > 0 }

    private let panel: Panel
    private let hosting: NSHostingController<AnyView>
    private var sizeObservation: NSKeyValueObservation?
    private var monitors: [Any] = []
    private weak var anchor: NSStatusBarButton?

    private static let cornerRadius: CGFloat = 16
    private static let gapBelowMenuBar: CGFloat = 4

    init<Content: View>(rootView: Content) {
        hosting = NSHostingController(rootView: AnyView(rootView))
        hosting.sizingOptions = [.preferredContentSize]

        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400),
                      styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = Self.makeBackground(containing: hosting.view)

        // Content grows and shrinks (sliders appear, "More apps" opens): keep the top pinned.
        sizeObservation = hosting.observe(\.preferredContentSize, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.layout() }
        }
    }

    private static func makeBackground(containing content: NSView) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            // Clip to the rounded shape so nothing paints the panel's square corners;
            // otherwise the window shadow traces a dark square around the glass.
            let container = NSView()
            container.wantsLayer = true
            container.layer?.backgroundColor = NSColor.clear.cgColor
            container.layer?.cornerRadius = cornerRadius
            container.layer?.cornerCurve = .continuous
            container.layer?.masksToBounds = true
            glass.frame = container.bounds
            glass.autoresizingMask = [.width, .height]
            container.addSubview(glass)
            return container
        }
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = cornerRadius
        blur.layer?.masksToBounds = true
        content.frame = blur.bounds
        content.autoresizingMask = [.width, .height]
        blur.addSubview(content)
        return blur
    }

    func show(below button: NSStatusBarButton) {
        anchor = button
        onShow?()
        layout()
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }, completionHandler: { [weak panel] in
            // The shadow follows the drawn content; recompute it once that content is visible.
            panel?.invalidateShadow()
        })
        button.highlight(true)
        installMonitors()
    }

    func hide() {
        removeMonitors()
        anchor?.highlight(false)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            if panel?.alphaValue == 0 { panel?.orderOut(nil) }
        })
    }

    private func layout() {
        guard let button = anchor, let buttonWindow = button.window else { return }
        var size = hosting.preferredContentSize
        if size.width < 1 || size.height < 1 { size = hosting.view.fittingSize }

        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        var x = buttonRect.midX - size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        let y = buttonRect.minY - size.height - Self.gapBelowMenuBar
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.displayIfNeeded()
        panel.invalidateShadow()
    }

    private func installMonitors() {
        removeMonitors()
        // Clicks in other apps or on the desktop close the panel.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            self?.hide()
        }) { monitors.append(monitor) }
        // Escape closes it.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == 53 { self?.hide(); return nil }
            return event
        }) { monitors.append(monitor) }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}
