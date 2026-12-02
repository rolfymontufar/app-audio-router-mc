import SwiftUI

@main
struct AppAudioRouterMCApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The menu bar icon and its panel live in AppDelegate (MenuPanel.swift).
        Settings { EmptyView() }
    }
}

struct MenuContent: View {
    @ObservedObject var model: RouterModel
    @State private var showMoreApps = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            Card(title: "Apps", padding: 4) {
                if model.apps.isEmpty {
                    Text("No apps using audio yet. Play something and it will show up here.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(6)
                } else {
                    ForEach(model.mainApps) { appRow($0) }
                    let more = model.moreApps
                    if !more.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { showMoreApps.toggle() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .rotationEffect(.degrees(showMoreApps ? 90 : 0))
                                Text("More apps (\(more.count))")
                                Spacer()
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if showMoreApps { ForEach(more) { appRow($0) } }
                    }
                }
            }

            Card(title: "Output") {
                Picker("Play on", selection: $model.selectedDeviceUID) {
                    Text("Choose a speaker").tag(String?.none)
                    ForEach(model.devices) { device in
                        Text(device.isBluetooth ? "\(device.name) (Bluetooth)" : device.name)
                            .tag(Optional(device.uid))
                    }
                }
                .labelsHidden()
            }

            if model.speakerVolume != nil || model.macVolume != nil {
                Card(title: "Volume") {
                    if let speaker = model.speakerVolume {
                        VolumeRow(icon: "hifispeaker.fill", control: speaker, set: model.setSpeakerVolume)
                        AppVolumeRows(model: model, apps: model.playingApps(onSpeaker: true))
                    }
                    if model.speakerVolume != nil && model.macVolume != nil {
                        Divider().padding(.vertical, 2)
                    }
                    if let mac = model.macVolume {
                        VolumeRow(icon: "laptopcomputer", control: mac, set: model.setMacVolume)
                        AppVolumeRows(model: model, apps: model.playingApps(onSpeaker: false))
                    }
                }
            }

            Card {
                SettingsRows(model: model)
            }

            HStack {
                Text("v\(version)").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.borderless)
                    .font(.callout)
                    .keyboardShortcut("q")
            }
            .padding(.horizontal, 2)
        }
        .padding(12)
        .frame(width: 310)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(model.isRouting ? Color.accentColor : Color.secondary.opacity(0.35))
                Image(systemName: "hifispeaker.2.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text("Audio Router MC").font(.headline)
                // Only when something needs attention; while routing, the sliders say it all.
                if !model.isRouting {
                    Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Toggle("", isOn: $model.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(.horizontal, 2)
    }

    private func appRow(_ app: AudioApp) -> some View {
        AppRow(app: app, isOn: model.selectedApps.contains(app.bundleID)) { model.toggle(app) }
    }
}

/// A titled section on a soft rounded background.
struct Card<Content: View>: View {
    var title: String? = nil
    var padding: CGFloat = 10
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 6) { content }
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
        }
    }
}

struct AppIcon: View {
    let path: String?
    var size: CGFloat = 16

    var body: some View {
        if let path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: size * 0.8))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

struct VolumeRow: View {
    let icon: String
    let control: VolumeControl
    let set: (Float) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(control.name).font(.callout.weight(.medium)).lineLimit(1)
            HStack {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
                Slider(value: Binding(get: { control.value }, set: set), in: 0...1)
                Text("\(Int((control.value * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
    }
}

/// The whole row is clickable, with a hover highlight. Ticked apps get a speaker badge.
struct AppRow: View {
    let app: AudioApp
    let isOn: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
            AppIcon(path: app.path)
            Text(app.name).lineLimit(1)
            if app.isPlaying {
                Image(systemName: "waveform").font(.caption).foregroundStyle(.green)
                    .help("Playing audio")
            }
            Spacer(minLength: 4)
            if isOn {
                Image(systemName: "hifispeaker.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Plays on the speaker")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? Color.primary.opacity(0.08) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: toggle)
    }
}

/// One slider per app playing on that output, indented under the device slider.
struct AppVolumeRows: View {
    @ObservedObject var model: RouterModel
    let apps: [AudioApp]

    var body: some View {
        ForEach(apps) { app in
            HStack(spacing: 6) {
                AppIcon(path: app.path, size: 14)
                Text(app.name).font(.caption).lineLimit(1).frame(width: 95, alignment: .leading)
                Slider(value: Binding(get: { model.volume(of: app) }, set: { model.setVolume($0, of: app) }), in: 0...1)
                    .controlSize(.small)
                Text("\(Int((model.volume(of: app) * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 36, alignment: .trailing)
            }
            .padding(.leading, 24)
        }
    }
}

/// One compact line: icon, short label, small switch.
struct SettingRow: View {
    let icon: String
    let title: String
    let help: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title)
                .font(.callout)
                .lineLimit(1)
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .help(help)
    }
}

/// A small link under a setting, for a permission that still needs approving.
struct SettingFixLink: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.link)
            .font(.caption)
            .padding(.leading, 26)
    }
}

struct SettingsRows: View {
    @ObservedObject var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingRow(
                icon: "keyboard",
                title: "Volume keys follow speaker",
                help: "When only the speaker is playing, the volume keys control the speaker. If anything plays on the Mac, they control the Mac.",
                isOn: $model.volumeKeysFollowSpeaker
            )
            if model.volumeKeysFollowSpeaker && !model.volumeKeysAllowed {
                SettingFixLink(title: "Allow in Accessibility settings…") { model.openAccessibilitySettings() }
            }

            SettingRow(
                icon: "power",
                title: "Open at login",
                help: "Start Audio Router MC automatically when you log in to your Mac.",
                isOn: $model.openAtLogin
            )
            if model.openAtLogin && model.loginItemNeedsApproval {
                SettingFixLink(title: "Approve in Login Items settings…") { model.openLoginItemsSettings() }
            }
        }
    }
}
