#!/usr/bin/env sh
set -e

if [ -z "$PATH" ]; then
  PATH="/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
else
  PATH="$PATH:/usr/local/bin:/opt/homebrew/bin"
fi
export PATH

IOS_DIR="${PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
if [ "$(basename "$IOS_DIR")" = "scripts" ]; then
  IOS_DIR="$(cd "$IOS_DIR/.." && pwd)"
fi

# 1) Resolve FLUTTER_ROOT
if [ -z "$FLUTTER_ROOT" ]; then
  if [ -f "$IOS_DIR/Flutter/bin/flutter" ]; then
    FLUTTER_ROOT="$IOS_DIR/Flutter"
  elif [ -f "$IOS_DIR/../Flutter/bin/flutter" ]; then
    FLUTTER_ROOT="$IOS_DIR/../Flutter"
  elif flutter_path=$(command -v flutter); then
    FLUTTER_ROOT="$(dirname "$(dirname "$flutter_path")")"
  fi
fi

if [ -z "$FLUTTER_ROOT" ] || [ ! -x "$FLUTTER_ROOT/bin/flutter" ]; then
  echo "[VitalGuard] error: FLUTTER_ROOT or flutter executable was not found."
  echo "[VitalGuard] Place Flutter SDK (flutter/bin/flutter) in PATH or set FLUTTER_ROOT manually."
  exit 127
fi

FLUTTER_BIN="$FLUTTER_ROOT/bin/flutter"

if [ ! -f "$IOS_DIR/Flutter/Generated.xcconfig" ]; then
  echo "[VitalGuard] Generated.xcconfig not found. Running flutter pub get ..."
  (cd "$IOS_DIR/.." && "$FLUTTER_BIN" pub get)
fi

if [ ! -d "$IOS_DIR/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage" ]; then
  echo "[VitalGuard] FlutterGeneratedPluginSwiftPackage is missing. Running flutter pub get again to regenerate plugin packages."
  (cd "$IOS_DIR/.." && "$FLUTTER_BIN" pub get)
fi

if [ ! -d "$IOS_DIR/Pods" ] || [ ! -f "$IOS_DIR/Pods/Manifest.lock" ] || [ ! -f "$IOS_DIR/Pods/Pods.xcodeproj/project.pbxproj" ]; then
  if command -v pod >/dev/null 2>&1; then
    echo "[VitalGuard] CocoaPods cache is missing. Running pod install ..."
    (cd "$IOS_DIR" && pod install)
  else
    echo "[VitalGuard] warning: pod install is required but CocoaPods is not available in PATH."
    echo "[VitalGuard] Install CocoaPods first (sudo gem install cocoapods) and re-run."
    exit 1
  fi
fi

if [ ! -d "$IOS_DIR/.symlinks/plugins" ]; then
  echo "[VitalGuard] error: .symlinks/plugins is still missing after bootstrap."
  echo "[VitalGuard] Check flutter pub get output and retry."
  exit 1
fi

if [ ! -x "$FLUTTER_ROOT/packages/flutter_tools/bin/xcode_backend.sh" ]; then
  echo "[VitalGuard] error: $FLUTTER_ROOT/packages/flutter_tools/bin/xcode_backend.sh not found or not executable."
  exit 127
fi

export FLUTTER_ROOT
exit 0
