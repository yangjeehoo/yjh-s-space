// 워치 워크아웃 세션으로 심박을 연속 수집하고 전송기로 넘기는 핵심 매니저
// 잠금-검증의 골자 — 워치가 live builder 콜백으로 HR 을 받으므로(폰 HealthKit 읽기 아님)
// iPhone 잠금과 무관하게 수집이 지속된다.
import Foundation
import AVFoundation
import CoreLocation
import CoreMotion
import HealthKit
import WatchKit

@MainActor
final class WorkoutManager: NSObject, ObservableObject {
    private static let nfcFeatureEnabled = true
    @Published var authorized = false
    @Published var isRunning = false
    @Published var latestHeartRate: Double?
    @Published var latestSpO2: Double?
    @Published var latestRespiratoryRate: Double?
    @Published var latestHRV: Double?
    @Published var latestSteps: Int?
    @Published var latestActiveEnergyKcal: Double?
    @Published var latestExerciseTimeMinutes: Double?
    @Published var latestStandTimeMinutes: Double?
    @Published var latestMoveTimeMinutes: Double?
    @Published var latestWristTemperatureC: Double?
    @Published var latestBloodPressureSystolic: Double?
    @Published var latestBloodPressureDiastolic: Double?
    @Published var latestECGStatus = "--"
    @Published var latestAltitudeMeters: Double?
    @Published var latestBarometricPressureKPa: Double?
    @Published var latestAccelerationMagnitudeG: Double?
    @Published var latestRotationRateRadS: Double?
    @Published var latestSleepingBreathingDisturbances: Double?
    @Published var latestSleepingBreathingDisturbancesStatus = "--"
    @Published var latestWristTemperatureUpdatedAt: Date?
    @Published var latestLocation: CLLocation?
    @Published var lastSensorSyncAt: Date?
    @Published var fallCount = 0
    @Published var lastFallText: String?
    @Published var sentCount = 0
    @Published var bufferedCount = 0
    @Published var lastStatus = "대기"
    @Published var lastError: String?
    @Published var activeFallPrompt: ActiveFallPrompt?

    var ecgStatusText: String {
        latestECGStatus
    }

    var bloodPressureAlertText: String {
        if let systolic = latestBloodPressureSystolic, let diastolic = latestBloodPressureDiastolic {
            return "\(Int(systolic.rounded()))/\(Int(diastolic.rounded()))"
        }
        return "--"
    }

    private let store = HKHealthStore()
    private let transmitter = VitalTransmitter()
    private let speech = AVSpeechSynthesizer()
    private lazy var spo2Reader = SpO2Reader(store: store)
    private lazy var stressReader = StressInputsReader(store: store)
    private let altimeter = CMAltimeter()
    private let fallDetector = FallDetector()
    private let watchLocationManager = CLLocationManager()
    private var lastStressAt: Date?
    private var hrHistory: [HeartRatePoint] = []
    private var fallPromptTask: Task<Void, Never>?
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var backgroundSyncTimer: DispatchSourceTimer?
    private var evidenceCaptureUntil: Date?
    private var lastHeartRateTransmitAt: Date?
    private var nfcScanResultToken: NSObjectProtocol?
    private let hrType = HKQuantityType(.heartRate)
    private let spo2Type = HKQuantityType(.oxygenSaturation)
    private let hrPreWindowSec: TimeInterval = 10
    private let hrPostWindowSec: TimeInterval = 30
    private let hrHistoryKeepSec: TimeInterval = 90
    private let fallPromptTimeoutSec: TimeInterval = 20
    private var manualSyncRequestToken: NSObjectProtocol?
    private static let wristTemperatureValidRange: ClosedRange<Double> = 20.0...45.0
    private static let wristTemperatureCacheRetention: TimeInterval = 24 * 60 * 60

    private struct HeartRatePoint {
        let at: Date
        let bpm: Double
    }

    struct ActiveFallPrompt: Identifiable {
        let id: String
        let detectedAt: Date
        let peakG: Double
        let stillSec: Double
        let peakRotationRadS: Double
        let startedHeartRate: Double?
        var remainingSec: Int
    }

    private enum FallPromptOutcome: String {
        case dismissed
        case manualSos = "manual_sos"
        case autoEscalated = "auto_escalated"
    }

    override init() {
        super.init()
        transmitter.onResult = { [weak self] ok, status, buffered, sent in
            guard let self else { return }
            if ok { self.sentCount += sent }
            self.lastStatus = status
            self.bufferedCount = buffered
        }
        spo2Reader.onUpdate = { [weak self] pct in
            guard let self else { return }
            self.latestSpO2 = pct
            self.handleSafetySignalIfNeeded(spo2: pct)
            if self.isEvidenceCaptureActive() || ConnectionSettings.currentSensorPowerMode() == .extreme {
                self.publishMeasuredSnapshot()
            }
        }
        fallDetector.onCandidate = { [weak self] candidate in
            self?.handleCandidate(candidate)
        }
        fallDetector.onMotionSample = { [weak self] accelerationMagnitudeG, rotationRateRadS in
            guard let self else { return }
            self.latestAccelerationMagnitudeG = accelerationMagnitudeG
            self.latestRotationRateRadS = rotationRateRadS
        }
        manualSyncRequestToken = NotificationCenter.default.addObserver(
            forName: .vitalguardWatchManualSyncRequest,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.manualSyncNow()
            }
        }
        if Self.nfcFeatureEnabled {
            nfcScanResultToken = NotificationCenter.default.addObserver(
                forName: .vitalguardWatchNfcScanResult,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                Task { @MainActor in
                    self?.updateNfcStatus(from: notification.userInfo)
                }
            }
        }
        watchLocationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        watchLocationManager.distanceFilter = 100
        if #available(watchOS 4.0, *) {
            watchLocationManager.allowsBackgroundLocationUpdates = true
        }
        watchLocationManager.delegate = self
    }

    var locationPermissionText: String {
        switch watchLocationManager.authorizationStatus {
        case .authorizedAlways: return "항상 허용"
        case .authorizedWhenInUse: return "앱 사용 중 허용"
        case .denied: return "거부됨"
        case .restricted: return "제한됨"
        case .notDetermined: return "아직 묻지 않음"
        @unknown default: return "확인 필요"
        }
    }

    func requestAlwaysLocationPermission() {
        requestWatchLocationPermissionIfNeeded()
    }

    private func requestWatchLocationPermissionIfNeeded() {
        guard CLLocationManager.locationServicesEnabled() else {
            return
        }
        let status = watchLocationManager.authorizationStatus
        switch status {
        case .notDetermined, .authorizedWhenInUse:
            watchLocationManager.requestAlwaysAuthorization()
            if status == .authorizedWhenInUse {
                watchLocationManager.startUpdatingLocation()
            }
        case .authorizedAlways:
            watchLocationManager.startUpdatingLocation()
        default:
            break
        }
    }

    deinit {
        if let manualSyncRequestToken {
            NotificationCenter.default.removeObserver(manualSyncRequestToken)
        }
        if let nfcScanResultToken {
            NotificationCenter.default.removeObserver(nfcScanResultToken)
        }
    }

    private func updateNfcStatus(from userInfo: [AnyHashable: Any]?) {
        guard Self.nfcFeatureEnabled else { return }
        guard let userInfo else {
            lastStatus = "NFC 조회 실패: 응답 데이터가 없습니다."
            return
        }
        guard let rawStatus = userInfo["status"] as? String else {
            lastStatus = "NFC 조회 응답 형식이 올바르지 않습니다."
            return
        }
        switch rawStatus {
        case "requesting":
            lastStatus = "NFC 조회 요청 중"
            lastError = nil
        case "success", "failure":
            let result = rawStatus == "success" ? "완료" : "실패"
            if rawStatus == "success" {
                lastStatus = "NFC 조회 \(result): 아이폰에서 태그 정보가 확인되었습니다."
                lastError = nil
            } else if let message = userInfo["message"] as? String {
                lastStatus = "NFC 조회 \(result): \(message)"
                lastError = message
            } else {
                lastStatus = "NFC 조회 \(result): 아이폰에서 태그 정보를 확인하지 못했습니다."
                lastError = "아이폰에서 태그 정보를 확인하지 못했습니다."
            }
        default:
            if let message = userInfo["message"] as? String {
                lastStatus = "NFC 조회: \(message)"
            } else {
                lastStatus = "NFC 조회 상태를 수신했습니다."
            }
            lastError = nil
        }
    }

    // 낙상 후보 해소(양성/음성 공통) — 후보행은 항상 ML 수집용으로 전송한다.
    // 양성은 즉시 경보로 확정하지 않고 워치 확인 프롬프트를 띄운 뒤, 해제/SOS/무응답 결과로 후속 처리한다.
    private func handleCandidate(_ candidate: FallCandidate) {
        let candidateId = UUID().uuidString.lowercased()
        let now = Date()
        let impactAt = now.addingTimeInterval(-candidate.stillSec)
        let preTrajectory = trajectoryAroundImpact(impactAt: impactAt)
        if candidate.isFall {
            activateEvidenceCaptureWindow(reason: "낙상 후보")
            lastFallText = String(
                format: "낙상 후보 %.1fG · 정지 %.1fs — 확인 대기", candidate.peakG, candidate.stillSec
            )
        }
        transmitter.sendFallCandidate(
            candidateId: candidateId,
            decision: candidate.decision.rawValue,
            isFall: candidate.isFall,
            peakG: candidate.peakG,
            stillSec: candidate.stillSec,
            freefallPreceded: candidate.freefallPreceded,
            peakRotationRadS: candidate.peakRotationRadS,
            heartRate: latestHeartRate,
            spo2: latestSpO2,
            hrTrajectory: preTrajectory
        )
        if candidate.isFall {
            beginFallPrompt(
                candidateId: candidateId,
                peakG: candidate.peakG,
                stillSec: candidate.stillSec,
                peakRotationRadS: candidate.peakRotationRadS,
                detectedAt: now
            )
        }
        schedulePostImpactFollowup(candidateId: candidateId, impactAt: impactAt)
    }

    // 실제 낙상이 어려운 데모/검증용 수동 트리거 — 알고리즘 무관 합성 양성(자유낙하 전조 가정).
    func simulateFall() {
        handleCandidate(
            FallCandidate(
                decision: .fall,
                peakG: 3.4,
                stillSec: 1.5,
                freefallPreceded: true,
                peakRotationRadS: 7.0
            )
        )
    }

    // 워치 단독 SOS — 작업자가 워치에서 직접 발신. 최신 HR/SpO₂ 동봉(즉시 전송).
    func sendSos() {
        lastStatus = "SOS 전송"
        transmitter.sendSos(heartRate: latestHeartRate, spo2: latestSpO2)
    }

    func dismissActiveFallPrompt() {
        completeFallPrompt(.dismissed)
    }

    func escalateActiveFallPromptToSos() {
        completeFallPrompt(.manualSos)
    }

    // 설정 화면 연결 테스트 패스스루.
    func testConnection() async -> String {
        await transmitter.testConnection()
    }

    // HR 콜백에 피기백한 설정 기반 sub-cadence — 워치 센서 입력 읽어 전송(폰/웹 연동 주기와 동일).
    private func maybeReadStress() {
        let now = Date()
        let boosted = isEvidenceCaptureActive(now: now)
        if let last = lastStressAt, now.timeIntervalSince(last) < ConnectionSettings.currentSensorReadIntervalSeconds(boosted: boosted) { return }
        lastStressAt = now
        readAndTransmitSensorSnapshot(forceFlush: boosted)
    }

    func manualSyncNow() {
        lastStatus = "수동 업데이트"
        readAndTransmitSensorSnapshot(forceFlush: true)
    }

    private func readAndTransmitSensorSnapshot(forceFlush: Bool = false) {
        Task {
            let boosted = await MainActor.run { self.isEvidenceCaptureActive() }
            var inputs = await stressReader.read(window: ConnectionSettings.currentSensorReadIntervalSeconds(boosted: boosted))
            inputs.relativeAltitudeMeters = latestAltitudeMeters
            latestHRV = inputs.hrvSdnnMs
            latestRespiratoryRate = inputs.respiratoryRate
            latestSteps = inputs.steps.map { Int($0.rounded()) }
            latestActiveEnergyKcal = inputs.activeEnergyKcal
            latestExerciseTimeMinutes = inputs.exerciseTimeMinutes
            latestStandTimeMinutes = inputs.standTimeMinutes
            latestMoveTimeMinutes = inputs.moveTimeMinutes
            if let wristTemperature = inputs.wristTemperatureC,
               Self.isValidWristTemperature(wristTemperature) {
                latestWristTemperatureC = wristTemperature
                latestWristTemperatureUpdatedAt = inputs.wristTemperatureUpdatedAt ?? Date()
            } else if shouldReuseCachedWristTemperature(at: Date()) {
                inputs.wristTemperatureC = latestWristTemperatureC
            } else {
                latestWristTemperatureC = nil
                latestWristTemperatureUpdatedAt = nil
            }
            latestBloodPressureSystolic = inputs.bloodPressureSystolic
            latestBloodPressureDiastolic = inputs.bloodPressureDiastolic
            latestECGStatus = inputs.ecgClassification ?? "--"
            latestSleepingBreathingDisturbances = inputs.sleepingBreathingDisturbances
            latestSleepingBreathingDisturbancesStatus = inputs.sleepingBreathingDisturbancesClassification ?? "--"
            inputs.relativeAltitudeMeters = latestAltitudeMeters
            inputs.barometricPressureKPa = latestBarometricPressureKPa
            inputs.accelerationMagnitudeG = latestAccelerationMagnitudeG
            inputs.rotationRateRadS = latestRotationRateRadS
            handleSafetySignalIfNeeded(spo2: latestSpO2, ecg: latestECGStatus)
            lastSensorSyncAt = Date()
            transmitter.sendStress(inputs, heartRate: latestHeartRate, spo2: latestSpO2, forceFlush: forceFlush || boosted)
            publishMeasuredSnapshot()
        }
    }

    private func beginFallPrompt(
        candidateId: String,
        peakG: Double,
        stillSec: Double,
        peakRotationRadS: Double,
        detectedAt: Date
    ) {
        if activeFallPrompt != nil {
            completeFallPrompt(.autoEscalated)
        }

        activeFallPrompt = ActiveFallPrompt(
            id: candidateId,
            detectedAt: detectedAt,
            peakG: peakG,
            stillSec: stillSec,
            peakRotationRadS: peakRotationRadS,
            startedHeartRate: latestHeartRate,
            remainingSec: Int(fallPromptTimeoutSec)
        )
        lastStatus = "낙상 확인 대기"
        playPromptAlert()
        fallPromptTask?.cancel()
        fallPromptTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for remaining in stride(from: Int(self.fallPromptTimeoutSec), through: 1, by: -1) {
                guard var prompt = self.activeFallPrompt, prompt.id == candidateId else { return }
                prompt.remainingSec = remaining
                self.activeFallPrompt = prompt
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            self.completeFallPrompt(.autoEscalated)
        }
    }

    private func completeFallPrompt(_ outcome: FallPromptOutcome) {
        guard let prompt = activeFallPrompt else { return }
        fallPromptTask?.cancel()
        fallPromptTask = nil
        activeFallPrompt = nil

        let responseSec = max(0, Date().timeIntervalSince(prompt.detectedAt))
        transmitter.sendFallPromptResult(
            candidateId: prompt.id,
            outcome: outcome.rawValue,
            responseSec: responseSec
        )

        switch outcome {
        case .dismissed:
            lastStatus = "낙상 후보 해제"
            lastFallText = String(
                format: "후보 해제 %.1f초", responseSec
            )
        case .manualSos:
            lastStatus = "낙상 후보 SOS 전송"
            lastFallText = String(
                format: "후보 SOS 요청 %.1f초", responseSec
            )
            transmitter.sendPromptSos(
                candidateId: prompt.id,
                responseSec: responseSec,
                heartRate: latestHeartRate,
                spo2: latestSpO2
            )
        case .autoEscalated:
            fallCount += 1
            lastStatus = "낙상 자동 에스컬레이션"
            lastFallText = String(
                format: "낙상 경보 %.1fG · 응답없음 %.1f초", prompt.peakG, responseSec
            )
            transmitter.sendFallEscalation(
                candidateId: prompt.id,
                responseSec: responseSec,
                heartRate: latestHeartRate,
                spo2: latestSpO2
            )
        }
    }

    private func playPromptAlert() {
        WKInterfaceDevice.current().play(.notification)
        let utterance = AVSpeechUtterance(
            string: "낙상 감지. 괜찮으면 해제, 도움이 필요하면 SOS를 누르세요."
        )
        utterance.voice = AVSpeechSynthesisVoice(language: "ko-KR")
        utterance.rate = 0.42
        speech.stopSpeaking(at: .immediate)
        speech.speak(utterance)
    }

    private func recordHeartRate(_ bpm: Double, at now: Date) {
        hrHistory.append(HeartRatePoint(at: now, bpm: bpm))
        pruneHrHistory(reference: now)
    }

    private func pruneHrHistory(reference now: Date) {
        hrHistory.removeAll { now.timeIntervalSince($0.at) > hrHistoryKeepSec }
    }

    private func trajectoryAroundImpact(impactAt: Date, reference now: Date? = nil) -> FallHrTrajectory {
        pruneHrHistory(reference: now ?? Date())
        let preStart = impactAt.addingTimeInterval(-hrPreWindowSec)
        let postEnd = impactAt.addingTimeInterval(hrPostWindowSec)

        let pre = hrHistory.filter { $0.at >= preStart && $0.at <= impactAt }
        let post = hrHistory.filter { $0.at > impactAt && $0.at <= postEnd }
        let impactHr = hrHistory.last(where: { $0.at <= impactAt })?.bpm
        let preMean = pre.isEmpty ? nil : pre.reduce(0) { $0 + $1.bpm } / Double(pre.count)
        let postMean = post.isEmpty ? nil : post.reduce(0) { $0 + $1.bpm } / Double(post.count)
        let postPeak = post.map(\.bpm).max()

        return FallHrTrajectory(
            preMean10s: preMean,
            impactHr: impactHr,
            postMean30s: postMean,
            postPeak30s: postPeak,
            deltaMean: (preMean != nil && postMean != nil) ? (postMean! - preMean!) : nil,
            deltaPeak: (preMean != nil && postPeak != nil) ? (postPeak! - preMean!) : nil
        )
    }

    private func schedulePostImpactFollowup(candidateId: String, impactAt: Date) {
        let waitNs = max(0, impactAt.addingTimeInterval(hrPostWindowSec).timeIntervalSinceNow)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if waitNs > 0 {
                try? await Task.sleep(nanoseconds: UInt64(waitNs * 1_000_000_000))
            }
            let followup = self.trajectoryAroundImpact(impactAt: impactAt)
            self.transmitter.sendFallHrFollowup(candidateId: candidateId, trajectory: followup)
        }
    }

    func requestAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            lastError = "이 기기에서 HealthKit 사용 불가"
            return
        }
        let toShare: Set<HKSampleType> = [HKObjectType.workoutType()]
        var toRead = StressInputsReader.readTypes
        toRead.insert(hrType)
        toRead.insert(spo2Type)
        do {
            try await store.requestAuthorization(toShare: toShare, read: toRead)
            authorized = true
            lastError = nil
        } catch {
            lastError = "권한 요청 실패: \(error.localizedDescription)"
        }
    }

    func start() {
        guard !isRunning else { return }
        requestWatchLocationPermissionIfNeeded()
        let config = HKWorkoutConfiguration()
        config.activityType = .other
        config.locationType = .unknown
        do {
            let session = try HKWorkoutSession(healthStore: store, configuration: config)
            let builder = session.associatedWorkoutBuilder()
            // 잠금 우회에 필요한 심박만 센서에서 모은다. .other 기본 수집셋의 거리/기초대사
            // 자동수집은 본 PoC 가 쓰지 않으므로 비활성화(센서 시간 낭비 제거). 활동에너지는
            // 스트레스 입력(StressInputsReader)이 사용하므로 유지. disableCollection 은
            // 기본셋에 없는 타입엔 무해(no-op)하므로 안전하다.
            let dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
            dataSource.disableCollection(for: HKQuantityType(.distanceWalkingRunning))
            dataSource.disableCollection(for: HKQuantityType(.basalEnergyBurned))
            builder.dataSource = dataSource
            session.delegate = self
            builder.delegate = self
            self.session = session
            self.builder = builder

            let startDate = Date()
            session.startActivity(with: startDate)
            isRunning = true
            lastError = nil
            lastStatus = "수집 시작"
            lastStressAt = nil
            spo2Reader.start()
            fallDetector.start()
            if ConnectionSettings.currentSensorPowerMode() != .lowPower {
                startAltitudeUpdates()
            } else {
                altimeter.stopRelativeAltitudeUpdates()
            }
            startBackgroundSyncTimer()
            readAndTransmitSensorSnapshot(forceFlush: true)
            Task {
                do {
                    try await builder.beginCollection(at: startDate)
                } catch {
                    self.lastError = "수집 시작 실패: \(error.localizedDescription)"
                }
            }
        } catch {
            lastError = "세션 생성 실패: \(error.localizedDescription)"
        }
    }

    func stop() {
        guard isRunning, let session else { return }
        // stopActivity → 델리게이트의 .stopped 전이에서 endCollection+finishWorkout+end 수행.
        session.stopActivity(with: Date())
        lastStatus = "정지 중…"
    }

    private func finishAndEnd(at date: Date) async {
        fallPromptTask?.cancel()
        fallPromptTask = nil
        activeFallPrompt = nil
        transmitter.flushPending()   // 윈도에 남은 미전송 샘플 마저 전송.
        stopBackgroundSyncTimer()
        spo2Reader.stop()
        fallDetector.stop()
        altimeter.stopRelativeAltitudeUpdates()
        guard let builder, let session else { return }
        do {
            try await builder.endCollection(at: date)
            _ = try await builder.finishWorkout()
        } catch {
            lastError = "세션 종료 실패: \(error.localizedDescription)"
        }
        session.end()
        self.session = nil
        self.builder = nil
        isRunning = false
        lastStatus = "정지됨"
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        if toState == .stopped {
            Task { @MainActor in await self.finishAndEnd(at: date) }
        }
    }

    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didFailWithError error: Error
    ) {
        Task { @MainActor in
            self.lastError = "세션 오류: \(error.localizedDescription)"
            self.isRunning = false
            self.spo2Reader.stop()
            self.fallDetector.stop()
            self.altimeter.stopRelativeAltitudeUpdates()
            self.stopBackgroundSyncTimer()
        }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        let hrType = HKQuantityType(.heartRate)
        guard collectedTypes.contains(hrType) else { return }
        let unit = HKUnit(from: "count/min")
        guard let stats = workoutBuilder.statistics(for: hrType),
              let quantity = stats.mostRecentQuantity() else { return }
        let bpm = quantity.doubleValue(for: unit)
        Task { @MainActor in
            let now = Date()
            self.recordHeartRate(bpm, at: now)
            self.latestHeartRate = bpm
            self.handleSafetySignalIfNeeded(heartRate: bpm)
            if self.shouldTransmitHeartRate(now: now) {
                self.transmitter.send(heartRate: bpm, spo2: self.latestSpO2)
            }
            if self.isEvidenceCaptureActive(now: now) || ConnectionSettings.currentSensorPowerMode() == .extreme {
                self.publishMeasuredSnapshot()
            }
            self.maybeReadStress()
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}

private extension WorkoutManager {
    var measuredSnapshot: MeasuredVitalSnapshot {
        MeasuredVitalSnapshot(
            heartRate: latestHeartRate,
            spo2: latestSpO2,
            ecgStatus: latestECGStatus == "--" ? nil : latestECGStatus,
            steps: latestSteps,
            wristTemperatureC: latestWristTemperatureC,
            bloodPressureSystolic: latestBloodPressureSystolic,
            bloodPressureDiastolic: latestBloodPressureDiastolic,
            hrvSdnnMs: latestHRV,
            respiratoryRate: latestRespiratoryRate,
            activeEnergyKcal: latestActiveEnergyKcal,
            exerciseTimeMinutes: latestExerciseTimeMinutes,
            standTimeMinutes: latestStandTimeMinutes,
            moveTimeMinutes: latestMoveTimeMinutes,
            relativeAltitudeMeters: latestAltitudeMeters,
            barometricPressureKPa: latestBarometricPressureKPa,
            accelerationMagnitudeG: latestAccelerationMagnitudeG,
            rotationRateRadS: latestRotationRateRadS,
            sleepingBreathingDisturbances: latestSleepingBreathingDisturbances,
            sleepingBreathingDisturbancesClassification: latestSleepingBreathingDisturbancesStatus == "--" ? nil : latestSleepingBreathingDisturbancesStatus,
            latitude: latestLocation?.coordinate.latitude,
            longitude: latestLocation?.coordinate.longitude,
            locationAccuracyMeters: latestLocation?.horizontalAccuracy,
            updatedAt: Date()
        )
    }

    private func shouldReuseCachedWristTemperature(at now: Date) -> Bool {
        guard let wristTemperature = latestWristTemperatureC,
              let cachedAt = latestWristTemperatureUpdatedAt else { return false }
        return Self.isValidWristTemperature(wristTemperature) &&
            now.timeIntervalSince(cachedAt) <= Self.wristTemperatureCacheRetention
    }

    private static func isValidWristTemperature(_ value: Double) -> Bool {
        let rounded = (value * 10).rounded() / 10
        return wristTemperatureValidRange.contains(rounded)
    }

    func publishMeasuredSnapshot() {
        ConnectionSettings.publishMeasuredVitals(measuredSnapshot)
    }

    func isEvidenceCaptureActive(now: Date = Date()) -> Bool {
        guard let until = evidenceCaptureUntil else { return false }
        if until > now { return true }
        evidenceCaptureUntil = nil
        if ConnectionSettings.currentSensorPowerMode() == .lowPower {
            altimeter.stopRelativeAltitudeUpdates()
        }
        startBackgroundSyncTimer()
        return false
    }

    func activateEvidenceCaptureWindow(reason: String) {
        let until = Date().addingTimeInterval(ConnectionSettings.eventEvidenceDurationSeconds())
        if let current = evidenceCaptureUntil, current > until {
            return
        }
        evidenceCaptureUntil = until
        lastStatus = "\(reason) 증거 수집"
        startAltitudeUpdates()
        startBackgroundSyncTimer()
        readAndTransmitSensorSnapshot(forceFlush: true)
    }

    func shouldTransmitHeartRate(now: Date) -> Bool {
        let boosted = isEvidenceCaptureActive(now: now)
        guard ConnectionSettings.shouldTransmitLiveHeartRate(boosted: boosted, lastSentAt: lastHeartRateTransmitAt, now: now) else { return false }
        lastHeartRateTransmitAt = now
        return true
    }

    func handleSafetySignalIfNeeded(heartRate: Double? = nil, spo2: Double? = nil, ecg: String? = nil) {
        if let heartRate, heartRate >= 130 || heartRate <= 45 {
            activateEvidenceCaptureWindow(reason: "심박 이상")
        }
        if let spo2, spo2 > 0, spo2 < 92 {
            activateEvidenceCaptureWindow(reason: "산소포화도 이상")
        }
        if let ecg, !ecg.isEmpty, ecg != "--", ecg != "동리듬" {
            activateEvidenceCaptureWindow(reason: "ECG 이상")
        }
    }

    func startBackgroundSyncTimer() {
        stopBackgroundSyncTimer()
        let interval = max(5, ConnectionSettings.currentBackgroundSyncIntervalSeconds(boosted: isEvidenceCaptureActive()))
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(Int(min(15, interval / 5))))
        timer.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.readAndTransmitSensorSnapshot(forceFlush: true)
            }
        }
        backgroundSyncTimer = timer
        timer.resume()
    }

    func stopBackgroundSyncTimer() {
        backgroundSyncTimer?.cancel()
        backgroundSyncTimer = nil
    }

    func startAltitudeUpdates() {
        guard CMAltimeter.isRelativeAltitudeAvailable() else {
            latestAltitudeMeters = nil
            return
        }
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
            guard let self, let data else { return }
            Task { @MainActor in
                self.latestAltitudeMeters = data.relativeAltitude.doubleValue
                self.latestBarometricPressureKPa = data.pressure.doubleValue
                self.publishMeasuredSnapshot()
            }
        }
    }
}

extension WorkoutManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy > 0 else { return }
        Task { @MainActor in
            self.latestLocation = latest
            self.transmitter.updateLocation(latest)
            self.publishMeasuredSnapshot()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.lastError = "GPS 오류: \(error.localizedDescription)"
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        guard status == .authorizedAlways || status == .authorizedWhenInUse else { return }
        if status == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
        manager.startUpdatingLocation()
    }

    nonisolated func locationManager(
        _ manager: CLLocationManager,
        didChangeAuthorization status: CLAuthorizationStatus
    ) {
        guard status == .authorizedAlways || status == .authorizedWhenInUse else { return }
        if status == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
        manager.startUpdatingLocation()
    }
}
