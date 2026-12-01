#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP=build/AppAudioRouterMC.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/AppAudioRouterMC "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"

echo "Built $APP"
