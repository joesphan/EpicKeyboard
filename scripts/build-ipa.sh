#!/usr/bin/env bash
# Build an unsigned device IPA (host app + keyboard extension) for signing/install.
set -euo pipefail
cd "$(dirname "$0")/.."

XCODEGEN="${XCODEGEN:-xcodegen}"
if ! command -v "$XCODEGEN" >/dev/null 2>&1 && [ -x "$HOME/Downloads/xcodegen/bin/xcodegen" ]; then
  XCODEGEN="$HOME/Downloads/xcodegen/bin/xcodegen"
fi
if [ ! -d EpicKeyboard.xcodeproj ]; then
  "$XCODEGEN" generate
fi

DERIVED="${DERIVED:-build/DerivedData}"
CONFIG="${CONFIG:-Release}"
DESTINATION="${DESTINATION:-generic/platform=iOS}"

xcodebuild \
  -project EpicKeyboard.xcodeproj \
  -scheme EpicKeyboard \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP="$DERIVED/Build/Products/${CONFIG}-iphoneos/EpicKeyboard.app"
if [ ! -d "$APP" ]; then
  echo "Built app not found at $APP" >&2
  exit 1
fi
if [ ! -d "$APP/PlugIns/EpicKeyboardExtension.appex" ]; then
  echo "Keyboard extension missing from $APP/PlugIns" >&2
  exit 1
fi

rm -rf build/Payload
mkdir -p build/Payload
cp -R "$APP" build/Payload/
rm -f build/EpicKeyboard.ipa
(cd build && zip -qry EpicKeyboard.ipa Payload)

ls -lh build/EpicKeyboard.ipa
