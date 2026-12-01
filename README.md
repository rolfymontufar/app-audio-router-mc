# AppAudioRouterMC

Menu bar app that plays the audio of the apps you pick on a chosen speaker (e.g. Bluetooth),
while every other app keeps using the Mac's normal output. Requires macOS 14.4+.

## Build and run
    ./build.sh
    open build/AppAudioRouterMC.app

On first use macOS asks for "System Audio Recording" permission. Allow it
(System Settings > Privacy & Security > Screen & System Audio Recording).

## How it works
Core Audio process tap on the selected apps' processes (helpers included) (muted on the normal output),
fed into a private aggregate device whose output is the chosen speaker.

## Per-app volume
Every app playing right now gets its own slider under the output it plays on.
- Speaker apps: each has its own tap, mixed with its own gain.
- Mac apps: left untouched at 100%. Below 100% the app is captured and replayed
  on the Mac output at that level (macOS has no built-in per-app volume).

## Notes
- Apps (with a Dock icon) appear in the list once they have used audio. A green waveform means they are playing now.
- Routing is per app, not per tab. Safari shares its audio process with other WebKit apps (e.g. Mail), so those move with it.
- The build is ad-hoc signed, so macOS may ask for permission again after a rebuild.
- Quitting the app returns the apps' audio to the Mac's normal output.
