#!/usr/bin/env bash
# VitAlGuard 실행을 위한 로컬 툴체인 상태 점검 스크립트
# 실행: scripts/check-vitalguard-toolchain.sh

set -euo pipefail

checks=(
  "node:Node.js"
  "npm:NPM"
  "pnpm:pnpm"
  "flutter:Flutter"
  "xcrun:Xcode DevTools"
  "adb:Android ADB"
  "npx:NodeXPM Helper"
  "xcodegen:xcodegen"
  "python3:Python"
)

echo "=== VitAlGuard Toolchain Check ==="
for item in "${checks[@]}"; do
  cmd="${item%%:*}"
  label="${item##*:}"
  if command -v "$cmd" >/dev/null 2>&1; then
    if [ "$cmd" = "node" ]; then
      echo "✅ $label: $(node --version)"
    elif [ "$cmd" = "npm" ]; then
      echo "✅ $label: $(npm --version)"
    elif [ "$cmd" = "pnpm" ]; then
      echo "✅ $label: $(pnpm --version)"
    else
      echo "✅ $label"
    fi
  else
    echo "⚠️  $label 미설치"
  fi
done

echo ""
echo "=== Device / Project Status ==="
if [ -d "apps/dashboard-web/node_modules" ]; then
  echo "✅ dashboard-web/node_modules 존재"
else
  echo "⚠️  dashboard-web/node_modules 없음 (npm 또는 pnpm install 필요)"
fi

if [ -f "apps/dashboard-web/.env.local" ]; then
  echo "⚠️  .env.local 존재: dev/운영 설정이 덮여질 수 있습니다. (의도 시 유지)"
else
  echo "ℹ️  .env.local 없음 (기본 환경으로 실행)"
fi

if command -v flutter >/dev/null 2>&1; then
  echo "ℹ️  Flutter 채널/버전: $(flutter --version | head -n 1)"
else
  echo "ℹ️  Flutter 미설치: 휴대기기(iOS/Android) 빌드 단계는 이 세션에서 실행 불가"
fi

if command -v adb >/dev/null 2>&1; then
  echo "ℹ️  adb devices:"
  adb devices
else
  echo "ℹ️  adb 미설치: Android 실기기/에뮬레이터 단계는 이 세션에서 실행 불가"
fi

if command -v xcrun >/dev/null 2>&1; then
  echo "ℹ️  Xcode CLI( xcrun ) 사용 가능"
else
  echo "ℹ️  xcrun 미설치: iOS 빌드/실행은 이 세션에서 실행 불가"
fi

if command -v npx >/dev/null 2>&1; then
  echo "ℹ️  npx 사용 가능 (serve-sim 구동 대기)"
else
  echo "ℹ️  npx 미설치: iOS 시뮬레이터 화면 미러링(serve-sim) 불가"
fi

if command -v xcodegen >/dev/null 2>&1; then
  echo "ℹ️  xcodegen 사용 가능 (watchOS project 생성 보조)"
else
  echo "ℹ️  xcodegen 미설치: 프로젝트 재생성은 xcodegen 경로 생략"
fi

echo ""
echo "다음: docs/vitalguard-app-delivery-guide.md에서 단계별로 진행하면 됩니다."
