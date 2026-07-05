# SafetyMonitor (가칭 IndusView)

산업 현장 작업자 생체 모니터링 — Apple Watch / Android Wear 작업자 단말 → 백엔드 → 관제 웹 대시보드 + 모바일 보조 앱.

이 파일은 진입 인덱스입니다. 상세는 아래 문서를 참조하세요.

## 기술 스택 / 서버 구성

VitAlGuard는 작업자용 iPhone/Apple Watch 앱, 보조 Flutter 모바일 앱, 관제 웹 대시보드, 백엔드/인프라 코드를 함께 담은 산업 안전 모니터링 프로토타입입니다.

- **iPhone 앱 / Apple Watch 앱**: `Swift`와 `SwiftUI` 기반으로 작성했습니다. iPhone 앱은 HealthKit/WatchConnectivity/Live Activity/WidgetKit 흐름을 포함하고, Apple Watch 앱은 심박·산소포화도·스트레스 입력·낙상 감지 데이터를 수집해 전송하는 구조입니다.
- **모바일 보조 앱**: `Flutter`와 `Dart`로 iOS/Android 공통 작업자 앱을 구성했습니다. Health, NFC, 위치, 이미지/OCR, HTTP/MQTT 전송 기능을 앱 변형별로 실험할 수 있게 나누었습니다.
- **Android Watch PoC**: `Kotlin`과 Android Gradle 기반으로 Galaxy Watch 계열 센서 수집/전송 PoC를 구성했습니다.
- **관제 웹 대시보드**: `TypeScript`, `React`, `Next.js 15`를 사용했습니다. 생체 데이터 수신, 위험도 표시, 관리자 로그인, CSV/XLSX 내보내기, 날씨/특보/조달청/KOSHA 연동 패널, Apple Wallet pass 발급 API 실험을 포함합니다.
- **공유 패키지**: `TypeScript` workspace 패키지로 생체 데이터 스키마와 위험 분석 로직을 분리했습니다. `pnpm` 모노레포 구조로 대시보드와 패키지를 함께 빌드합니다.
- **서버 / 백엔드**: 현재 시연 서버는 `Next.js API Route` 기반 mock receiver입니다. 작업자 앱이 `POST /api/mock/vital`, `POST /api/app-media` 같은 API로 데이터를 보내면 대시보드가 이를 표시합니다.
- **외부 접속 방식**: 발표/시연 환경에서는 로컬 Next.js 서버를 `Cloudflare Tunnel`로 외부에 노출해 iPhone/Watch 앱이 같은 API에 접근할 수 있게 구성했습니다.
- **클라우드 인프라 계획**: `AWS CDK(TypeScript)`로 AWS IoT Core, DynamoDB 기반 수집 구조를 준비했습니다. 현재 실제 AWS 배포는 보류 상태이며, 같은 payload schema를 유지해 추후 IoT Rule/Lambda/DynamoDB 경로로 전환할 수 있게 설계했습니다.

## 어디서 시작하나

- **프로젝트 개요·정책·핵심 결정** — [CLAUDE.md](./CLAUDE.md)
- **현재 상태 (지금 어디까지 왔는지)** — [docs/progress.md](./docs/progress.md#quick-summary-30초-안에-읽기)
- **할 일 (체크리스트)** — [docs/checklist.md](./docs/checklist.md)
- **비전·MVP·마일스톤** — [docs/plan.md](./docs/plan.md)
- **의사결정 기록 (왜 그렇게 했는지)** — [docs/context-notes.md](./docs/context-notes.md)
- **상용화 로드맵 (잠금·배터리·플랫폼 분기)** — [docs/commercialization-roadmap.md](./docs/commercialization-roadmap.md)

## 빌드 / 테스트

빌드·테스트·실행 명령은 [CLAUDE.md](./CLAUDE.md#빌드--테스트--검증) "빌드 / 테스트 / 검증" 절을 참조하세요.

## VitAlGuard 앱 제작 실행 가이드

- 대시보드 HTML + iOS/Android 폰, AppleWatch/Galaxy Watch 동작 가이드는
  [docs/vitalguard-app-delivery-guide.md](docs/vitalguard-app-delivery-guide.md) 를 확인하세요.
- 실행 전 도구 점검은
  `scripts/check-vitalguard-toolchain.sh`

```bash
# 권장: pnpm 설치 후
pnpm install
pnpm build      # packages + dashboard-web
pnpm test       # analyzers + schemas + dashboard

# pnpm 미설치 환경에서는 개별 앱 폴더에서 npm fallback 가능
cd apps/dashboard-web
npm install     # (최초 1회)
npm run dev
```
