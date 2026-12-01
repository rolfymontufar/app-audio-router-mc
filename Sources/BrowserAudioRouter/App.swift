import SwiftUI

@main
struct BrowserAudioRouterApp: App {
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
            Toggle("Route browser audio", isOn: $model.enabled)
                .toggleStyle(.switch)
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Browsers").font(.caption).foregroundStyle(.secondary)
                ForEach(Browser.allCases) { browser in
                    Toggle(browser.displayName, isOn: Binding(
                        get: { model.browsers.contains(browser) },
                        set: { _ in model.toggle(browser) }
                    ))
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
                    }
                    if let mac = model.macVolume {
                        VolumeRow(icon: "laptopcomputer", control: mac, set: model.setMacVolume)
                    }
                }
            }

            Text(model.status)
                .font(.callout)
                .foregroundStyle(model.isRouting ? .green : .secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { model.reloadVolumes() }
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
