# AppAudioRouterMC

Menu bar app that plays the audio of the apps you pick on a chosen speaker (e.g. Bluetooth),
while every other app keeps using the Mac's normal output. Requires macOS 14.4+.

## Features
- **Per-app routing:** tick any app to send its audio to the speaker; everything else stays on the Mac.
- **Any app:** lists every app with a Dock icon that uses audio, with its icon. Helper processes
  (browsers, Spotify, Slack and other Electron/Chromium apps) are grouped under their app.
- **Tidy app list:** ticked and recently played apps on top; the rest fold under "More apps".
- **Live "playing" indicator:** a green waveform shows which apps are playing right now.
- **Any output device:** pick the speaker from a list, Bluetooth devices first.
- **Device volume sliders:** one for the speaker and one for the Mac output, kept in sync with
  the volume keys and Control Center.
- **Per-app volume:** every app playing right now gets its own slider under the output it plays on.
- **Smart volume keys:** when only the speaker is playing, the keyboard volume keys control the
  speaker, with an on-screen volume popup showing the speaker's name; if anything plays on the
  Mac, the Mac always wins. Can be turned off.
- **Seamless switching:** adding or removing apps, or changing speaker, never blips audio onto the Mac.
- **Automatic recovery:** follows apps opening and closing and the speaker connecting and
  disconnecting; if the speaker goes away, apps fall back to the Mac.
- **Remembers your setup:** selected apps, speaker and volumes are saved between launches.
- **Open at login:** starts automatically when you log in (on by default, switch in the menu).
- **Clean exit:** quitting returns all audio to the Mac's normal output.

## Build and run
    ./build.sh
    open "build/Audio Router MC.app"

## Permissions
- **System Audio Recording** (required): to capture the apps' audio.
  System Settings > Privacy & Security > Screen & System Audio Recording.
- **Accessibility** (optional): only for the smart volume keys.
  System Settings > Privacy & Security > Accessibility.

## How it works
Core Audio process taps on the selected apps' processes (muted on the normal output),
fed into a private aggregate device whose output is the chosen speaker.

### Per-app volume
- Speaker apps: each has its own tap, mixed with its own gain.
- Mac apps: left untouched at 100%. Below 100% the app is captured and replayed
  on the Mac output at that level (macOS has no built-in per-app volume).

### Volume keys
A Quartz event tap sees the volume keys before macOS. If only the speaker is playing, the app
takes the key, changes the speaker volume and shows its own volume popup (macOS can't be asked
to show its popup for another device);
otherwise the key goes to macOS as usual.

## Notes
- Apps appear in the list once they have used audio since they were opened.
- Routing is per app, not per tab. Safari shares its audio process with other WebKit apps (e.g. Mail), so those move with it.
- Browsers keep their audio output open a few seconds after pausing, so the waveform lingers briefly.
- The build is ad-hoc signed, so macOS may ask for permissions again after a rebuild. If the volume
  keys stop working after an update, remove the app from Accessibility and add it again.

## Ideas for next
- [ ] Closed apps that are ticked: show their real icon, dimmed, with a "Not open" label.
- [ ] Output picker: show a disconnected speaker as "Echo Spot-9BT (not connected)" instead of blank.
- [ ] Speaker per app: send different apps to different speakers at the same time.
- [ ] Install step in `build.sh` that copies the app to `/Applications`.
- [ ] Mute by clicking the speaker icon next to a volume slider.
- [ ] Dim the menu bar icon when routing is off or the speaker is disconnected.
- [ ] Settings window: a real window (opened from a "Settings…" link in the panel) for less common options, so the menu bar panel stays short. It could also hold the "Volume keys follow speaker" and "Open at login" switches. Build it as a plain `NSWindow`, not a SwiftUI `Settings` scene, so it never opens by itself at login.
