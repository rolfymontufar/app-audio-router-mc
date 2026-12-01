import AppKit
import SwiftUI

/// A small on-screen volume popup, shown when the volume keys change the speaker
/// (macOS doesn't show its own popup for keys the app takes).
final class VolumeHUD {
    private final class State: ObservableObject {
        @Published var name = ""
        @Published var value: Float = 0
        @Published var muted = false
    }

    private let state = State()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(name: String, value: Float, muted: Bool) {
        state.name = name
        state.value = value
        state.muted = muted

        let panel = self.panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak panel] in
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.35
                panel?.animator().alphaValue = 0
            }, completionHandler: { [weak panel] in
                if panel?.alphaValue == 0 { panel?.orderOut(nil) }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private static let size = NSSize(width: 330, height: 76)

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.size))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 22
        blur.layer?.masksToBounds = true

        let content = NSHostingView(rootView: HUDContent(state: state))
        content.frame = blur.bounds
        content.autoresizingMask = [.width, .height]
        blur.addSubview(content)
        panel.contentView = blur
        return panel
    }

    /// Top right, just under the menu bar, like the system volume popup.
    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let origin = NSPoint(x: visible.maxX - Self.size.width - 12,
                             y: visible.maxY - Self.size.height - 8)
        panel.setFrameOrigin(origin)
    }

    private struct HUDContent: View {
        @ObservedObject var state: State

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 10) {
                    Image(systemName: state.muted ? "speaker.slash.fill" : "speaker.fill")
                        .frame(width: 16)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.primary.opacity(0.2))
                            Capsule().fill(.primary.opacity(state.muted ? 0.35 : 0.9))
                                .frame(width: geo.size.width * CGFloat(state.value))
                        }
                    }
                    .frame(height: 6)
                    Image(systemName: "speaker.wave.3.fill")
                }
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .animation(.easeOut(duration: 0.12), value: state.value)
        }
    }
}
