#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p build/AppMixer.app/Contents/MacOS
xcrun clang -arch arm64 -mmacosx-version-min=26.0 -isysroot "$SDK" -std=c11 -O2 -Wall -Wextra -Wno-unused-parameter -c Sources/AudioDSP.c -o build/AudioDSP.o
xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 -sdk "$SDK" -O -g -import-objc-header Sources/Bridging.h Sources/Localization.swift Sources/VolumePercent.swift Sources/MixerPanelSearch.swift Sources/ProcessOutputActivity.swift Sources/VolumeEditing.swift Sources/VolumeScenes.swift Sources/PinnedOrder.swift Sources/RouteNotice.swift Sources/AudioCore.swift Sources/AudioController.swift Sources/MixerModel.swift Sources/VolumeSceneViews.swift Sources/MixerHoverFeedback.swift Sources/SystemOutputModel.swift Sources/SystemOutputHAL.swift Sources/SystemOutputView.swift Sources/AppMixer.swift build/AudioDSP.o -framework CoreAudio -framework AppKit -framework SwiftUI -o build/AppMixer.app/Contents/MacOS/AppMixer
cp Info.plist build/AppMixer.app/Contents/Info.plist
mkdir -p build/AppMixer.app/Contents/Resources
for catalog in Resources/*.xcstrings; do
  xcrun xcstringstool compile "$catalog" --output-directory build/AppMixer.app/Contents/Resources
done
codesign --force --sign - --identifier local.appmixer.prototype build/AppMixer.app
codesign --verify --strict build/AppMixer.app
printf 'Built %s/build/AppMixer.app\n' "$ROOT"
