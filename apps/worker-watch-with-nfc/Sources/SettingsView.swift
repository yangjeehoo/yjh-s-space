// 워치 인앱 설정 — 연동 URL 편집 + 연결 테스트(재빌드·재설치 없이 터널 URL 교체)
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: ConnectionSettings
    @EnvironmentObject private var workout: WorkoutManager

    @State private var testResult: String?
    @State private var testing = false
    @State private var phoneSyncMessage: String?
    @State private var localLoginId = ""
    @State private var selectedMode: WatchAppMode = .worker
    @State private var localNotice: String?

    var body: some View {
        List {
            Section("워치 로그인") {
                TextField("근로자 ID 또는 관리자 ID", text: $localLoginId)
                    .font(.caption2)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text("이 입력창은 Apple Watch의 iPhone 키보드 입력 연동으로 더 쉽게 입력할 수 있습니다.")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.muted)
                HStack(spacing: 6) {
                    Toggle(isOn: Binding(
                        get: { selectedMode == .admin },
                        set: { isOn in selectedMode = isOn ? .admin : .worker }
                    )) {
                        Text("관리자 모드")
                    }
                    .labelsHidden()
                    .scaleEffect(0.85)

                    Text(selectedMode == .admin ? "관리자" : "근로자")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(selectedMode == .admin ? WatchTheme.warn : WatchTheme.ok)
                }

                HStack {
                    Button("워치에서 바로 로그인") {
                        localNotice = nil
                        settings.signIn(id: localLoginId, mode: selectedMode)
                        localNotice = "수동 로그인 적용: \(selectedMode == .admin ? "관리자" : "근로자")"
                    }
                    .disabled(localLoginId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .tint(WatchTheme.brand)

                    Button("로그아웃") {
                        localNotice = nil
                        settings.signOut()
                    }
                    .tint(WatchTheme.muted)
                }
                .font(.caption2)

                if let localNotice {
                    Text(localNotice)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.muted)
                }
            }

            Section("iPhone 연동(선택)") {
                HStack {
                    Text(settings.loginId.isEmpty ? "워치 단독 모드" : settings.loginId)
                    Spacer()
                    Text(settings.appMode.title)
                        .foregroundStyle(settings.appMode == .admin ? WatchTheme.warn : WatchTheme.ok)
                }
                .font(.caption2.weight(.semibold))

                Button {
                    settings.syncLoginFromPhone()
                    phoneSyncMessage = "iPhone 로그인 정보를 요청했습니다."
                } label: {
                    HStack {
                        Image(systemName: "iphone.and.arrow.forward")
                        Text("내 iPhone과 연동")
                    }
                }
                .tint(WatchTheme.brand)

                if let phoneSyncMessage {
                    Text(phoneSyncMessage)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.muted)
                }
            }

            Section("연동 URL") {
                TextField("https://vitalguard-dashboard-569797426568.asia-northeast3.run.app/api/mock/vital", text: $settings.urlString)
                    .font(.caption2)
                    .textInputAutocapitalization(.never)
                Button("기본값 복원") {
                    settings.urlString = ConnectionSettings.bundledDefaultURLString()
                    testResult = nil
                }
                .font(.caption2)
                .tint(WatchTheme.muted)
            }

            Section("연결 테스트") {
                Button {
                    testing = true
                    testResult = nil
                    Task {
                        let result = await workout.testConnection()
                        testResult = result
                        testing = false
                    }
                } label: {
                    HStack {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                        Text("연동 확인")
                        if testing { Spacer(); ProgressView() }
                    }
                }
                .tint(WatchTheme.brand)

                if let testResult {
                    Text(testResult)
                        .font(.caption2)
                        .foregroundStyle(testResult.hasPrefix("연결 OK") ? WatchTheme.ok : WatchTheme.danger)
                }
            }

            Section("워치 데이터 연동 주기") {
                NavigationLink {
                    SyncIntervalPickerView(intervalSeconds: $settings.syncIntervalSeconds)
                } label: {
                    HStack {
                        Text("현재")
                        Spacer()
                        Text(ConnectionSettings.formattedInterval(settings.syncIntervalSeconds))
                            .foregroundStyle(WatchTheme.brand)
                    }
                    .font(.caption2.weight(.semibold))
                }
                Text("분:초 단위로 조정할 수 있고, 설정한 주기는 iPhone 앱과 웹 대시보드 동기화에 함께 사용됩니다.")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.muted)

                HStack {
                    Button("5초") { settings.syncIntervalSeconds = 5 }
                    Button("10초") { settings.syncIntervalSeconds = 10 }
                    Button("1분") { settings.syncIntervalSeconds = 60 }
                }
                .font(.caption2)
            }

            Section("작업자 프로필") {
                TextField("작업자명", text: $settings.workerName)
                    .font(.caption2)
                TextField("사원번호", text: $settings.employeeId)
                    .font(.caption2)
                    .textInputAutocapitalization(.characters)
                Text("식별자: \(ConnectionSettings.currentWorkerId())")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("VitAlGuard 설정")
        .onAppear {
            localLoginId = settings.loginId
            selectedMode = settings.appMode
        }
        .onChange(of: settings.loginId) { newValue in
            localLoginId = newValue
            selectedMode = settings.appMode
        }
        .onChange(of: settings.appMode) { newMode in
            selectedMode = newMode
        }
    }
}

private struct SyncIntervalPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var intervalSeconds: Double

    @State private var minutes = 0.0
    @State private var seconds = 10.0
    @FocusState private var focusedUnit: SyncUnit?

    private enum SyncUnit {
        case minutes
        case seconds
    }

    var body: some View {
        ZStack {
            ZStack {
                CrownTickRing()

                VStack(spacing: 0) {
                    Text("00")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text("연동 주기")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(WatchTheme.muted)
                        .padding(.top, 16)
                    Spacer()
                    Text("30")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .frame(height: 140)

                MinuteMarkerLabels()

                HStack(spacing: 6) {
                    TimeUnitBox(
                        value: Int(minutes),
                        isFocused: focusedUnit == .minutes
                    )
                    .onTapGesture { focusedUnit = .minutes }
                    .focusable(true)
                    .focused($focusedUnit, equals: .minutes)
                    .digitalCrownRotation(
                        $minutes,
                        from: 0,
                        through: 59,
                        by: 1,
                        sensitivity: .medium,
                        isContinuous: false,
                        isHapticFeedbackEnabled: true
                    )

                    Text(":")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)

                    TimeUnitBox(
                        value: Int(seconds),
                        isFocused: focusedUnit == .seconds
                    )
                    .onTapGesture { focusedUnit = .seconds }
                    .focusable(true)
                    .focused($focusedUnit, equals: .seconds)
                    .digitalCrownRotation(
                        $seconds,
                        from: 0,
                        through: 59,
                        by: 1,
                        sensitivity: .medium,
                        isContinuous: false,
                        isHapticFeedbackEnabled: true
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack {
                Spacer()
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 24, weight: .medium))
                            .frame(width: 48, height: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(WatchTheme.surface)

                    Spacer()

                    Button {
                        applyInterval()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 26, weight: .medium))
                            .frame(width: 48, height: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(WatchTheme.surface)
                    .foregroundStyle(WatchTheme.ok)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
            }
        }
        .background(Color.black)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            let value = Int(ConnectionSettings.clampedSyncInterval(intervalSeconds))
            minutes = Double(value / 60)
            seconds = Double(value % 60)
            focusedUnit = .seconds
        }
    }

    private var totalSeconds: Double {
        ConnectionSettings.clampedSyncInterval(minutes * 60 + seconds)
    }

    private func applyInterval() {
        intervalSeconds = totalSeconds
        dismiss()
    }
}

private struct TimeUnitBox: View {
    let value: Int
    let isFocused: Bool

    var body: some View {
        Text(String(format: "%02d", value))
            .font(.system(size: 40, weight: .regular, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .minimumScaleFactor(0.7)
            .frame(width: 72, height: 58)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.44))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isFocused ? WatchTheme.ok : Color.white.opacity(0.55), lineWidth: isFocused ? 2.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct CrownTickRing: View {
    var body: some View {
        ZStack {
            ForEach(0..<60, id: \.self) { tick in
                Rectangle()
                    .fill(tick % 5 == 0 ? Color.white.opacity(0.92) : Color.white.opacity(0.30))
                    .frame(width: tick % 5 == 0 ? 2 : 1, height: tick % 5 == 0 ? 13 : 8)
                    .offset(y: -76)
                    .rotationEffect(.degrees(Double(tick) * 6))
            }
        }
        .frame(width: 170, height: 170)
    }
}

private struct MinuteMarkerLabels: View {
    private let markers: [(String, CGFloat, CGFloat)] = [
        ("55", -36, -62),
        ("05", 36, -62),
        ("50", -72, -26),
        ("10", 72, -26),
        ("45", -80, 18),
        ("15", 80, 18),
        ("40", -58, 58),
        ("20", 58, 58),
        ("35", -30, 80),
        ("25", 30, 80)
    ]

    var body: some View {
        ZStack {
            ForEach(markers, id: \.0) { marker in
                Text(marker.0)
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .offset(x: marker.1, y: marker.2)
            }
        }
        .frame(width: 170, height: 170)
    }
}
