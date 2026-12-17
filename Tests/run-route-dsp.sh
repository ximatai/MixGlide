#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
sdk="$(xcrun --sdk macosx --show-sdk-path)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

swift_sources=(Sources/BetaHandoff.swift Sources/AudioManagementPolicy.swift Sources/AudioCore.swift Sources/MeterSpectrum.swift Sources/WebKitHost.swift Sources/OutputProfile.swift Sources/RouteRecovery.swift Sources/AudioController.swift Sources/MeterMonitors.swift Sources/SystemOutputModel.swift Sources/ManagedApp.swift Sources/MixerModel.swift Sources/MixerAppLauncher.swift Sources/MixerPreferencesStore.swift Sources/DeviceVolumeMemory.swift Sources/AudioRouteBackend.swift Tests/ControllerChecks.swift Sources/SpectrumLayout.swift Sources/MixGlideMark.swift Sources/ThemeColor.swift Sources/MixerAppearance.swift Sources/RouteNotice.swift Sources/PinnedOrder.swift Sources/AppIdentityClassifier.swift Sources/VolumeEditing.swift Sources/VolumeScenes.swift Sources/VolumePercent.swift Sources/ProcessOutputActivity.swift Tests/RouteAndDSPChecks.swift)
if [[ -f Sources/Localization.swift ]]; then
    swift_sources+=(Sources/Localization.swift)
fi

xcrun clang -arch arm64 -mmacosx-version-min=26.0 -isysroot "$sdk" -std=c11 -O2 \
    -Wall -Wextra -Wno-unused-parameter -c Sources/AudioDSP.c -o "$test_dir/AudioDSP.o"
xcrun swiftc -swift-version 6 -D LOCAL_BETA -target arm64-apple-macosx26.0 -sdk "$sdk" -O \
    -import-objc-header Sources/Bridging.h "${swift_sources[@]}" "$test_dir/AudioDSP.o" \
    -framework CoreAudio -framework AppKit -o "$test_dir/route-dsp-checks"
"$test_dir/route-dsp-checks"

xcrun clang -arch arm64 -mmacosx-version-min=26.0 -isysroot "$sdk" -std=c11 -O2 -Wall -Wextra \
    Tests/DSPStability.c "$test_dir/AudioDSP.o" -framework CoreAudio -o "$test_dir/dsp-stability"
"$test_dir/dsp-stability"
