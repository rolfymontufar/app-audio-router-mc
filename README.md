# BrowserAudioRouter

Menu bar app that plays the audio of the apps you pick on a chosen speaker (e.g. Bluetooth),
while every other app keeps using the Mac's normal output. Requires macOS 14.4+.

## Build and run
    ./build.sh
    open build/BrowserAudioRouter.app

On first use macOS asks for "System Audio Recording" permission. Allow it
(System Settings > Privacy & Security > Screen & System Audio Recording).

## How it works
Core Audio process tap on the selected apps' processes (helpers included) (muted on the normal output),
fed into a private aggregate device whose output is the chosen speaker.

## Notes
- Apps (with a Dock icon) appear in the list once they have used audio. A green waveform means they are playing now.
- Routing is per app, not per tab. Safari shares its audio process with other WebKit apps (e.g. Mail), so those move with it.
- The build is ad-hoc signed, so macOS may ask for permission again after a rebuild.
- Quitting the app returns the apps' audio to the Mac's normal output.
