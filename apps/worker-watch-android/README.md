# worker-watch-android

Galaxy Watch (Wear OS) 데모용 헬스 모니터 앱입니다.
폰용 Flutter 앱과 동일한 `/api/mock/vital` 스키마(`workerId`, `ts`, `heartRate`, `spo2`, `skinTempC`, `manualSos`, `fallDetected`)를 사용합니다.

## 핵심 기능

- 5초 폴링 기반 심박/SpO₂/손목 온도(가능한 경우) 전송
- 오프라인 큐(최대 200건) 보존 및 재전송
- 낙상 후보 탐지(충격/자유낙하/회전) + 수동 낙상 시연
- SOS 즉시 전송
- 사원번호/작업자명/작업자 URL/작업자 키를 로컬 저장

## 참고

- Android Studio에서 `apps/worker-watch-android`를 Open 후 `Run`으로 빌드합니다.
- `시연 탭`에서 URL은 `https://.../api/mock/vital` 형식으로 입력하세요.
- 동기화가 필요한 경우 수동으로 앱을 다시 열어 `시작` 버튼을 눌러주세요.

## APK 생성(안드로이드 기기 배포용)

폰 앱과 워치 앱 APK를 같이 만들려면 루트에서 아래 실행:

```bash
./scripts/build-android-apks.sh
```

최신 APK는 `artifacts/android-apk/latest`에서 확인 가능합니다.

실기기 설치(선택):

```bash
./scripts/build-android-apks.sh --install-watch <WATCH_SERIAL>
```
