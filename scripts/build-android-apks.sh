#!/usr/bin/env bash

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PHONE_DIR="$ROOT/apps/worker-phone"
WATCH_DIR="$ROOT/apps/worker-watch-android"
DIST_ROOT="$ROOT/artifacts/android-apk"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
OUTPUT_DIR="$DIST_ROOT/$TIMESTAMP"
RECEIVER_URL="https://vitalguard-dashboard-569797426568.asia-northeast3.run.app/api/mock/vital"
INSTALL_PHONE_SERIAL=""
INSTALL_WATCH_SERIAL=""
VARIANT="debug"
PHONE_APK_SRC=""
WATCH_APK_SRC=""
PHONE_APK_DST=""
WATCH_APK_DST=""

print_help() {
  cat <<'EOF'
VitAlGuard Android APK 패키징 스크립트

Usage:
  ./scripts/build-android-apks.sh [옵션]

Options:
  --variant debug|release     (default: debug, 권장: debug)
  --receiver-url URL          Dart define 값 (기본: https://vitalguard-dashboard-.../api/mock/vital)
  --install-phone SERIAL      빌드 후 폰에 즉시 설치
  --install-watch SERIAL      빌드 후 워치에 즉시 설치
  --help

예시:
  ./scripts/build-android-apks.sh
  ./scripts/build-android-apks.sh --variant release
  ./scripts/build-android-apks.sh --install-phone R58N... --install-watch Q5J5...
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --variant)
      VARIANT="${2:?--variant requires debug or release}"
if [[ "$VARIANT" != "debug" && "$VARIANT" != "release" ]]; then
        echo "ERROR: --variant 값은 debug 또는 release 만 허용됩니다."
        exit 1
      fi
      shift 2
      ;;
    --receiver-url)
      RECEIVER_URL="${2:?--receiver-url requires URL}"
      shift 2
      ;;
    --install-phone)
      INSTALL_PHONE_SERIAL="${2:?--install-phone requires adb serial}"
      shift 2
      ;;
    --install-watch)
      INSTALL_WATCH_SERIAL="${2:?--install-watch requires adb serial}"
      shift 2
      ;;
    --help|-h)
      print_help
      exit 0
      ;;
    *)
      echo "ERROR: 알 수 없는 옵션 $1"
      print_help
      exit 1
      ;;
  esac
done

echo "=== VitAlGuard Android APK 빌드 시작 ==="
echo "출력 폴더: $OUTPUT_DIR"

mkdir -p "$OUTPUT_DIR"

if [[ "$VARIANT" == "debug" ]]; then
  PHONE_APK_SRC="$PHONE_DIR/build/app/outputs/flutter-apk/app-debug.apk"
  WATCH_APK_SRC="$WATCH_DIR/app/build/outputs/apk/debug/app-debug.apk"
  PHONE_APK_DST="$OUTPUT_DIR/worker-phone-vitalguard-debug-$TIMESTAMP.apk"
  WATCH_APK_DST="$OUTPUT_DIR/worker-watch-vitalguard-debug-$TIMESTAMP.apk"
else
  PHONE_APK_SRC="$PHONE_DIR/build/app/outputs/flutter-apk/app-release.apk"
  WATCH_APK_SRC="$WATCH_DIR/app/build/outputs/apk/release/app-release.apk"
  PHONE_APK_DST="$OUTPUT_DIR/worker-phone-vitalguard-release-$TIMESTAMP.apk"
  WATCH_APK_DST="$OUTPUT_DIR/worker-watch-vitalguard-release-$TIMESTAMP.apk"
fi

if ! command -v flutter >/dev/null 2>&1; then
  echo "ERROR: flutter가 설치되어 있지 않습니다."
  exit 1
fi

if ! command -v adb >/dev/null 2>&1; then
  echo "WARN: adb가 설치되어 있지 않습니다. 빌드만 진행하고 설치 옵션은 건너뜁니다."
fi

if [[ ! -x "$WATCH_DIR/gradlew" ]]; then
  echo "ERROR: $WATCH_DIR/gradlew 실행파일이 없습니다."
  exit 1
fi

cd "$PHONE_DIR"
echo "1/2) 안드로이드 폰 앱 빌드 (flutter build apk --$VARIANT)"
flutter build apk --$VARIANT --dart-define="MOCK_RECEIVER_URL=$RECEIVER_URL"

if [[ ! -f "$PHONE_APK_SRC" ]]; then
  echo "ERROR: 폰 APK 생성 실패($PHONE_APK_SRC 없음)"
  exit 1
fi

cp "$PHONE_APK_SRC" "$PHONE_APK_DST"
echo "   -> $PHONE_APK_DST"

cd "$WATCH_DIR"
echo "2/2) 안드로이드 워치 앱 빌드 (./gradlew :app:assemble${VARIANT^})"
./gradlew ":app:assemble${VARIANT^}"

if [[ ! -f "$WATCH_APK_SRC" ]]; then
  echo "ERROR: 워치 APK 생성 실패($WATCH_APK_SRC 없음)"
  exit 1
fi

cp "$WATCH_APK_SRC" "$WATCH_APK_DST"
echo "   -> $WATCH_APK_DST"

mkdir -p "$DIST_ROOT/latest"
ln -sfn "$OUTPUT_DIR" "$DIST_ROOT/latest"

ls -lh "$PHONE_APK_DST" "$WATCH_APK_DST"
open "$OUTPUT_DIR"

echo ""
echo "APK를 Android 기기에서 다운로드/설치하려면:"
echo "  open \"$OUTPUT_DIR\""
if [[ -n "$INSTALL_PHONE_SERIAL" ]]; then
  if command -v adb >/dev/null 2>&1; then
    echo "폰 즉시 설치 중: adb -s $INSTALL_PHONE_SERIAL install -r \"$PHONE_APK_DST\""
    adb -s "$INSTALL_PHONE_SERIAL" install -r "$PHONE_APK_DST"
  else
    echo "WARN: adb가 없어 --install-phone 수행 불가"
  fi
fi
if [[ -n "$INSTALL_WATCH_SERIAL" ]]; then
  if command -v adb >/dev/null 2>&1; then
    echo "워치 즉시 설치 중: adb -s $INSTALL_WATCH_SERIAL install -r \"$WATCH_APK_DST\""
    adb -s "$INSTALL_WATCH_SERIAL" install -r "$WATCH_APK_DST"
  else
    echo "WARN: adb가 없어 --install-watch 수행 불가"
  fi
fi

echo ""
echo "설치하지 않고 바로 배포할 경우:"
echo "  adb -s <PHONE_SERIAL> install -r \"$PHONE_APK_DST\""
echo "  adb -s <WATCH_SERIAL> install -r \"$WATCH_APK_DST\""
echo "완료."
