import SwiftUI

@main
struct AppAudioRouterMCApp: App {
    @StateObject private var model = RouterModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(systemName: model.isRouting ? "hifispeaker.fill" : "hifispeaker")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuContent: View {
    @ObservedObject var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Route app audio", isOn: $model.enabled)
                .toggleStyle(.switch)
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Apps to send to the speaker").font(.caption).foregroundStyle(.secondary)
                if model.apps.isEmpty {
                    Text("No apps using audio yet. Play something and it will show up here.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(model.apps) { app in
                        AppRow(app: app, isOn: Binding(
                            get: { model.selectedApps.contains(app.bundleID) },
                            set: { _ in model.toggle(app) }
                        ))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Play on").font(.caption).foregroundStyle(.secondary)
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
                VStack(alignment: .leading, spacing: 6) {
                    Text("Volume").font(.caption).foregroundStyle(.secondary)
                    if let speaker = model.speakerVolume {
                        VolumeRow(icon: "hifispeaker.fill", control: speaker, set: model.setSpeakerVolume)
                        AppVolumeRows(model: model, apps: model.playingApps(onSpeaker: true))
                    }
                    if let mac = model.macVolume {
                        VolumeRow(icon: "laptopcomputer", control: mac, set: model.setMacVolume)
                        AppVolumeRows(model: model, apps: model.playingApps(onSpeaker: false))
                    }
                }
            }

            // Only shown when something needs attention; while routing, the sliders say it all.
            if !model.isRouting {
                Text(model.status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            VolumeKeysRow(model: model)

            Divider()

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { model.menuOpened() }
    }
}

struct VolumeRow: View {
    let icon: String
    let control: VolumeControl
    let set: (Float) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(control.name).font(.callout).lineLimit(1)
            HStack {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
                Slider(value: Binding(get: { control.value }, set: set), in: 0...1)
                Text("\(Int((control.value * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 36, alignment: .trailing)
            }
        }
    }
}

struct AppRow: View {
    let app: AudioApp
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 6) {
                if let path = app.path {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                        .resizable().frame(width: 16, height: 16)
                }
                Text(app.name).lineLimit(1)
                if app.isPlaying {
                    Image(systemName: "waveform").font(.caption).foregroundStyle(.green)
                        .help("Playing audio")
                }
            }
        }
    }
}

/// One slider per app playing on that output, indented under the device slider.
struct AppVolumeRows: View {
    @ObservedObject var model: RouterModel
    let apps: [AudioApp]

    var body: some View {
        ForEach(apps) { app in
            HStack(spacing: 6) {
                if let path = app.path {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                        .resizable().frame(width: 14, height: 14)
                }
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

/// One compact line: keyboard icon, short label, small switch.
struct VolumeKeysRow: View {
    @ObservedObject var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text("Volume keys follow speaker")
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Toggle("", isOn: $model.volumeKeysFollowSpeaker)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
            .help("When only the speaker is playing, the volume keys control the speaker. If anything plays on the Mac, they control the Mac.")

            if model.volumeKeysFollowSpeaker && !model.volumeKeysAllowed {
                Button("Allow in Accessibility settings…") { model.openAccessibilitySettings() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .padding(.leading, 26)
            }
        }
    }
}
