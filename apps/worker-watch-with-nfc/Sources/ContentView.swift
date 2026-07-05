// PoC 메인 화면 — 파스텔 카드 섹션 레퍼런스. 생체데이터를 메트릭별 카드로 각각 배치 + 수집/전송 상태 + 설정
import SwiftUI
import WatchKit

struct ContentView: View {
    @EnvironmentObject private var workout: WorkoutManager
    @EnvironmentObject private var settings: ConnectionSettings
    @State private var showSosConfirm = false
    @State private var showAdminCallConfirm = false
    @State private var actionNotice: String?
    @State private var showWatchLogoMenu = false

    var body: some View {
        Group {
            if let prompt = workout.activeFallPrompt {
                FallPromptView(prompt: prompt)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        header
                        if settings.appMode == .admin {
                            adminOverview
                        }
                        sensorDashboard
                        statusCard
                        appleReadinessCard
                        walletIdentityCard
                        actions
                    }
                    .padding(.horizontal, 3)
                    .padding(.bottom, 10)
                }
            }
        }
        .background(WatchTheme.bg)
    }

// MARK: 헤더 — 브랜드 로고 + 워드마크 + 연결 점 + 설정 진입
    private var header: some View {
        HStack(spacing: 6) {
            Button {
                showWatchLogoMenu = true
            } label: {
                Image("BrandLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 0) {
                Text("VitAlGuard-\(settings.appMode.title)")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(WatchTheme.brand)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                Text(settings.loginId.isEmpty ? "워치 단독 모드" : settings.loginId)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(WatchTheme.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Circle()
                .fill(workout.isRunning ? WatchTheme.ok : WatchTheme.muted)
                .frame(width: 6, height: 6)
            Button {
                workout.manualSyncNow()
                settings.requestManualSync(reason: "watch_header_manual")
                actionNotice = "수동 동기화를 요청했습니다."
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(WatchTheme.brand)
            }
            .buttonStyle(.plain)
            NavigationLink {
                SettingsView()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(WatchTheme.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .confirmationDialog("VitAlGuard 기능", isPresented: $showWatchLogoMenu) {
            Button("NFC 태그 조회(아이폰에서 확인)") {
                settings.requestWatchNFCScan()
            }
            Button("취소", role: .cancel) {}
        }
    }

    private var adminOverview: some View {
        WatchCard {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("관리자 관제")
                        .font(.system(size: 15, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                    Text("작업자 38명 · CCTV 8대 · 주의 1")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(WatchTheme.muted)
                        .lineLimit(2)
                }
                Spacer()
                Text("LIVE")
                    .glassButtonStyle(WatchTheme.ok, minWidth: 40)
            }
            HStack(spacing: 6) {
                AdminMiniMetric(title: "위험", value: "1", tint: WatchTheme.danger)
                AdminMiniMetric(title: "주의", value: "3", tint: WatchTheme.warn)
                AdminMiniMetric(title: "정상", value: "34", tint: WatchTheme.ok)
            }
            Text("수동 업데이트로 스마트폰 앱과 웹 대시보드에 워치 생체 데이터를 즉시 동기화합니다.")
                .font(.system(size: 10))
                .foregroundStyle(WatchTheme.muted)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
        }
    }

    private var workerModeLabel: some View {
        Text("VitAlGuard-\(settings.appMode.title)")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.brand)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
    }

    // MARK: 워치 센서 전체 요약 — 폰 앱/웹 대시보드 전송 필드와 같은 순서
    private var sensorDashboard: some View {
        WatchCard {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("워치 실측 센서")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(settings.appMode == .admin ? "실측값만 관리자 앱에 연동" : "실측값만 스마트폰 앱에 연동")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WatchTheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                    Text("동기화 \(ConnectionSettings.formattedInterval(settings.syncIntervalSeconds))")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WatchTheme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(safetyStateLabel)
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .foregroundStyle(safetyStateColor)
                    .glassButtonStyle(safetyStateColor, minWidth: 44)
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 6),
                    GridItem(.flexible(), spacing: 6)
                ],
                spacing: 6
            ) {
                SensorTile(
                    icon: "heart.fill",
                    title: "심박",
                    value: workout.latestHeartRate.map { "\(Int($0.rounded()))" } ?? "--",
                    unit: "bpm",
                    tint: WatchTheme.heart
                )
                SensorTile(
                    icon: "lungs.fill",
                    title: "SpO₂",
                    value: workout.latestSpO2.map { "\(Int($0.rounded()))" } ?? "--",
                    unit: "%",
                    tint: WatchTheme.spo2
                )
                SensorTile(
                    icon: "waveform.path.ecg",
                    title: "ECG",
                    value: workout.ecgStatusText,
                    unit: "",
                    tint: WatchTheme.ok
                )
                SensorTile(
                    icon: "heart.text.square.fill",
                    title: "혈압/고혈압",
                    value: workout.bloodPressureAlertText,
                    unit: workout.bloodPressureAlertText == "--" ? "" : "mmHg",
                    tint: WatchTheme.warn
                )
                SensorTile(
                    icon: "thermometer.medium",
                    title: "손목 온도",
                    value: workout.latestWristTemperatureC.map { String(format: "%.1f", $0) } ?? "--",
                    unit: "℃",
                    tint: WatchTheme.warn
                )
                SensorTile(
                    icon: "figure.walk",
                    title: "걸음 수",
                    value: workout.latestSteps.map { "\($0)" } ?? "--",
                    unit: "보",
                    tint: WatchTheme.ok
                )
                SensorTile(
                    icon: "wind",
                    title: "호흡",
                    value: workout.latestRespiratoryRate.map { String(format: "%.1f", $0) } ?? "--",
                    unit: "/분",
                    tint: WatchTheme.spo2
                )
                SensorTile(
                    icon: "mountain.2.fill",
                    title: "고도",
                    value: workout.latestAltitudeMeters.map { String(format: "%.1f", $0) } ?? "--",
                    unit: "m",
                    tint: WatchTheme.spo2
                )
                SensorTile(
                    icon: "flame.fill",
                    title: "활동량",
                    value: workout.latestActiveEnergyKcal.map { String(format: "%.0f", $0) } ?? "--",
                    unit: "kcal",
                    tint: WatchTheme.warn
                )
                SensorTile(
                    icon: "waveform.path",
                    title: "HRV",
                    value: workout.latestHRV.map { String(format: "%.0f", $0) } ?? "--",
                    unit: "ms",
                    tint: WatchTheme.ok
                )
                SensorTile(
                    icon: "figure.fall",
                    title: "낙상",
                    value: workout.fallCount > 0 ? "\(workout.fallCount)" : "정상",
                    unit: workout.fallCount > 0 ? "건" : "",
                    tint: workout.fallCount > 0 ? WatchTheme.danger : WatchTheme.ok
                )
                SensorTile(
                    icon: "battery.100percent",
                    title: "배터리",
                    value: batteryText,
                    unit: "%",
                    tint: WatchTheme.ok
                )
            }
        }
    }

    // MARK: 수집/전송 상태 (다크 카드)
    private var statusCard: some View {
        WatchCard {
            HStack {
                Text("전송 건수 \(workout.sentCount)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer()
                Text("산업안전 \(safetyStateLabel)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(safetyStateColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if workout.bufferedCount > 0 {
                    Text("버퍼 \(workout.bufferedCount)")
                        .font(.system(size: 11))
                        .foregroundStyle(WatchTheme.warn)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            Text("폰 앱 · 웹 대시보드: \(workout.lastStatus)")
                .font(.system(size: 11))
                .foregroundStyle(WatchTheme.muted)
                .lineLimit(2)
                .minimumScaleFactor(0.65)
            Text("워치 NFC 탭은 아이폰에서 태그 정보를 조회·표시합니다.")
                .font(.system(size: 10))
                .foregroundStyle(WatchTheme.muted)
                .lineLimit(2)
                .minimumScaleFactor(0.65)
            Text("걸음 \(workout.latestSteps.map { "\($0)" } ?? "--") · HRV \(workout.latestHRV.map { String(format: "%.0fms", $0) } ?? "--") · 동기화 \(ConnectionSettings.formattedInterval(settings.syncIntervalSeconds))")
                .font(.system(size: 10))
                .foregroundStyle(WatchTheme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            if workout.isRunning {
                Text("값이 없거나 지원되지 않는 센서는 --로 표시")
                    .font(.system(size: 10))
                    .foregroundStyle(WatchTheme.muted)
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
            }
            if let err = workout.lastError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(WatchTheme.warn)
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
            }
            if let actionNotice {
                Text(actionNotice)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(WatchTheme.brand)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    private var appleReadinessCard: some View {
        WatchCard {
            HStack(spacing: 8) {
                Image("AppleHealthWallet")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(4)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(WatchTheme.glassFill)
                            .overlay(Circle().stroke(WatchTheme.glassStroke, lineWidth: 0.6))
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text("Apple Health")
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("Wallet 배지는 검증 기록 전용")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WatchTheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 4)
                Image(systemName: "wallet.pass.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(WatchTheme.wallet)
                    .glassButtonStyle(WatchTheme.wallet, minWidth: 34)
            }
        }
    }

    private var walletIdentityCard: some View {
        WatchCard {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wallet ID")
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                    Text(settings.walletDisplayName.isEmpty ? "iPhone에서 ID 정보를 생성하세요" : settings.walletDisplayName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(WatchTheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer()
                Text(settings.walletEmployeeId.isEmpty ? "대기" : settings.walletEmployeeId)
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .foregroundStyle(settings.walletIdentityEncoded.isEmpty ? WatchTheme.muted : WatchTheme.ok)
                    .glassButtonStyle(settings.walletIdentityEncoded.isEmpty ? WatchTheme.muted : WatchTheme.ok, minWidth: 54)
            }

            if settings.walletIdentityEncoded.isEmpty {
                Text("iPhone 앱의 Wallet ID 패스에서 정보를 입력하면 같은 QR/바코드가 여기에 표시됩니다.")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(WatchTheme.muted)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
            } else {
                VStack(spacing: 6) {
                    if let qr = WatchCodeImageFactory.image(from: settings.walletQRPNGData) {
                        qr
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .frame(height: 118)
                            .padding(7)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if let barcode = WatchCodeImageFactory.image(from: settings.walletBarcodePNGData) {
                        barcode
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .frame(height: 44)
                            .padding(6)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                Text("Watch Wallet 앱 표시는 iPhone에서 서명된 .pkpass를 Wallet에 추가한 뒤 동기화됩니다.")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(WatchTheme.muted)
                    .lineLimit(3)
                    .minimumScaleFactor(0.68)
            }
        }
    }

    private var batteryText: String {
        let level = WKInterfaceDevice.current().batteryLevel
        guard level >= 0 else { return "--" }
        return "\(Int((level * 100).rounded()))"
    }

    // MARK: 액션 버튼
    @ViewBuilder
    private var actions: some View {
        roleActionGrid
        sensorControlGrid
    }

    private var roleActionGrid: some View {
        WatchCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(settings.appMode == .admin ? "관리자 빠른 실행" : "근로자 빠른 실행")
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(settings.loginId.isEmpty ? "워치 단독" : settings.loginId)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(WatchTheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 6),
                        GridItem(.flexible(), spacing: 6)
                    ],
                    spacing: 6
                ) {
                    WatchActionButton(title: "SOS", subtitle: "비상 전송", systemImage: "exclamationmark.triangle.fill", tint: WatchTheme.danger) {
                        showSosConfirm = true
                    }
                    if settings.appMode == .worker {
                        WatchActionButton(title: "관리자 호출", subtitle: "현재 상태 포함", systemImage: "person.crop.circle.badge.exclamationmark", tint: WatchTheme.warn) {
                            showAdminCallConfirm = true
                        }
                    }
                    WatchActionButton(title: "위치 공유", subtitle: "현장 위치 요청", systemImage: "location.fill", tint: WatchTheme.brand) {
                        workout.sendLocationShare()
                        actionNotice = "위치 공유를 요청했습니다."
                    }
                }
            }
        }
        .confirmationDialog(
            "산업 비상 SOS를 전송할까요?",
            isPresented: $showSosConfirm,
            titleVisibility: .visible
        ) {
            Button("SOS 전송", role: .destructive) {
                workout.sendSos()
                actionNotice = "SOS를 전송했습니다."
            }
            Button("취소", role: .cancel) {}
        }
        .confirmationDialog(
            "관리자를 호출할까요?",
            isPresented: $showAdminCallConfirm,
            titleVisibility: .visible
        ) {
            Button("관리자 호출") {
                workout.sendManagerCall()
                actionNotice = "관리자 호출을 전송했습니다."
            }
            Button("취소", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var sensorControlGrid: some View {
        if !workout.authorized {
            WatchActionButton(
                title: "권한 요청",
                subtitle: "Health 센서",
                systemImage: "heart.text.square.fill",
                tint: WatchTheme.brand
            ) {
                Task { await workout.requestAuthorization() }
            }
        } else {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 6),
                    GridItem(.flexible(), spacing: 6)
                ],
                spacing: 6
            ) {
                if workout.isRunning {
                    WatchActionButton(title: "업데이트", subtitle: "즉시 전송", systemImage: "arrow.triangle.2.circlepath", tint: WatchTheme.brand) {
                        workout.manualSyncNow()
                        settings.requestManualSync(reason: "watch_action_manual")
                        actionNotice = "수동 동기화를 요청했습니다."
                    }
                    WatchActionButton(title: "수집 정지", subtitle: "센서 중단", systemImage: "pause.fill", tint: WatchTheme.warn) {
                        workout.stop()
                    }
                    WatchActionButton(title: "낙상 시연", subtitle: "수동 테스트", systemImage: "figure.fall", tint: WatchTheme.warn) {
                        workout.simulateFall()
                    }
                } else {
                    WatchActionButton(title: "모니터링", subtitle: "수집 시작", systemImage: "play.fill", tint: WatchTheme.ok) {
                        workout.start()
                    }
                    WatchActionButton(title: "업데이트", subtitle: "수동 전송", systemImage: "arrow.triangle.2.circlepath", tint: WatchTheme.brand) {
                        workout.manualSyncNow()
                        settings.requestManualSync(reason: "watch_action_manual")
                        actionNotice = "수동 동기화를 요청했습니다."
                    }
                }
            }
        }
    }

    private var safetyStateLabel: String {
        guard let hr = workout.latestHeartRate, let spo2 = workout.latestSpO2 else {
            return "대기"
        }
        if hr > 125 || spo2 < 91 {
            return "위험"
        }
        if hr > 108 || spo2 < 95 {
            return "주의"
        }
        return "정상"
    }

    private var safetyStateColor: Color {
        switch safetyStateLabel {
        case "위험":
            return WatchTheme.danger
        case "주의":
            return WatchTheme.warn
        case "정상":
            return WatchTheme.ok
        default:
            return WatchTheme.muted
        }
    }
}

private enum WatchCodeImageFactory {
    static func image(from data: Data) -> Image? {
        guard !data.isEmpty, let image = UIImage(data: data) else { return nil }
        return Image(uiImage: image)
    }
}

private struct WatchActionButton: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(tint)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(tint.opacity(0.16)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.74)
                    Text(subtitle)
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(WatchTheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(WatchTheme.glassFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(tint.opacity(0.38), lineWidth: 0.7)
                    )
            )
        }
        .buttonStyle(.plain)
    }
}

private struct FallPromptView: View {
    @EnvironmentObject private var workout: WorkoutManager
    let prompt: WorkoutManager.ActiveFallPrompt

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                WatchCard {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("낙상 확인")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                            Text("응답 없으면 자동 경보")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(WatchTheme.warn)
                        }
                        Spacer()
                        Text("\(prompt.remainingSec)")
                            .font(.system(size: 28, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        PromptMetricRow(label: "충격", value: String(format: "%.1fG", prompt.peakG))
                        PromptMetricRow(label: "정지", value: String(format: "%.1fs", prompt.stillSec))
                        PromptMetricRow(label: "회전", value: String(format: "%.1f", prompt.peakRotationRadS))
                        PromptMetricRow(
                            label: "심박",
                            value: prompt.startedHeartRate.map { "\(Int($0.rounded())) bpm" } ?? "--"
                        )
                    }
                }

                Button("괜찮음 · 해제") {
                    workout.dismissActiveFallPrompt()
                }
                .tint(WatchTheme.ok)

                Button("도움 요청 · SOS") {
                    workout.escalateActiveFallPromptToSos()
                }
                .tint(WatchTheme.danger)
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 10)
        }
        .background(WatchTheme.bg)
    }
}

private struct PromptMetricRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WatchTheme.muted)
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}

private struct SensorTile: View {
    let icon: String
    let title: String
    let value: String
    let unit: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(WatchTheme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: value.count > 5 ? 12 : 16, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(tint)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(WatchTheme.glassFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(WatchTheme.glassStroke, lineWidth: 0.6)
                )
        )
    }
}

private struct AdminMiniMetric: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(WatchTheme.muted)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(WatchTheme.glassFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(WatchTheme.glassStroke, lineWidth: 0.6)
                )
        )
    }
}

// 파스텔 카드 섹션 — 아이콘 칩 + 제목 + 큰 값 + 보조 라벨. 위험 판정색 없음(raw 표시).
private struct MetricCard: View {
    let bg: Color
    let icon: String
    let iconTint: Color
    let title: String
    let subtitle: String
    let value: String
    var unit: String = ""
    var footnote: String? = nil

    var body: some View {
        WatchPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().fill(bg.opacity(0.9)).frame(width: 30, height: 30)
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(iconTint)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(WatchTheme.ink.opacity(0.95))
                        Text(subtitle)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(WatchTheme.ink.opacity(0.58))
                    }
                    Spacer()
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value)
                        .font(.system(size: 30, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(WatchTheme.ink)
                    if !unit.isEmpty {
                        Text(unit)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(WatchTheme.ink.opacity(0.6))
                    }
                    Spacer()
                }
                if let footnote {
                    Text(footnote)
                        .font(.system(size: 10))
                        .foregroundStyle(WatchTheme.ink.opacity(0.6))
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity)
    }
}
