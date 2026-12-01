# BrowserAudioRouter

Menu bar app that plays Brave / Chrome audio on a chosen speaker (e.g. Bluetooth),
while every other app keeps using the Mac's normal output. Requires macOS 14.4+.

## Build and run
    ./build.sh
    open build/BrowserAudioRouter.app

On first use macOS asks for "System Audio Recording" permission. Allow it
(System Settings > Privacy & Security > Screen & System Audio Recording).

## How it works
Core Audio process tap on the browser's processes (muted on the normal output),
fed into a private aggregate device whose output is the chosen speaker.

## Notes
- Routing is per browser, not per tab.
- The build is ad-hoc signed, so macOS may ask for permission again after a rebuild.
- Quitting the app returns the browser audio to the Mac's normal output.
