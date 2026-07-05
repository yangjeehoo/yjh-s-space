// 워치 HealthKit 에서 스트레스 알고리즘 입력 7종을 읽는 리더 (폰 readStressInputs 미러)
// 분석은 안 함 — raw 수집만. 지수 산출은 packages/analyzers(computeStressIndex) 단일 소스가 서버/대시보드에서 수행.
// 워치는 워크아웃 세션 중 자기 HealthKit 을 읽으므로 iPhone 잠금 중에도 입력 수집이 지속된다.
import Foundation
import HealthKit

struct StressInputs {
    var hrvSdnnMs: Double?
    var restingHeartRate: Double?
    var walkingHeartRate: Double?
    var respiratoryRate: Double?
    var activeEnergyKcal: Double?
    var flightsClimbed: Double?
    var steps: Double?
    var wristTemperatureC: Double?
    var bloodPressureSystolic: Double?
    var bloodPressureDiastolic: Double?
    var ecgClassification: String?
    var ecgAverageHeartRate: Double?
    var relativeAltitudeMeters: Double?
}

struct MeasuredVitalSnapshot {
    var heartRate: Double?
    var spo2: Double?
    var ecgStatus: String?
    var steps: Int?
    var wristTemperatureC: Double?
    var bloodPressureSystolic: Double?
    var bloodPressureDiastolic: Double?
    var hrvSdnnMs: Double?
    var respiratoryRate: Double?
    var activeEnergyKcal: Double?
    var relativeAltitudeMeters: Double?
    var updatedAt = Date()

    var dictionary: [String: Any] {
        var output: [String: Any] = [
            "source": "VitAlGuard-WatchVitals",
            "updatedAt": ISO8601DateFormatter().string(from: updatedAt)
        ]
        if let heartRate { output["heartRate"] = Int(heartRate.rounded()) }
        if let spo2 { output["spo2"] = Int(spo2.rounded()) }
        if let ecgStatus, !ecgStatus.isEmpty, ecgStatus != "--" { output["ecgStatus"] = ecgStatus }
        if let steps { output["steps"] = steps }
        if let wristTemperatureC { output["wristTemperatureC"] = (wristTemperatureC * 10).rounded() / 10 }
        if let bloodPressureSystolic { output["bloodPressureSystolic"] = Int(bloodPressureSystolic.rounded()) }
        if let bloodPressureDiastolic { output["bloodPressureDiastolic"] = Int(bloodPressureDiastolic.rounded()) }
        if let hrvSdnnMs { output["hrvSdnnMs"] = (hrvSdnnMs * 10).rounded() / 10 }
        if let respiratoryRate { output["respiratoryRate"] = (respiratoryRate * 10).rounded() / 10 }
        if let activeEnergyKcal { output["activeEnergyKcal"] = (activeEnergyKcal * 10).rounded() / 10 }
        if let relativeAltitudeMeters { output["relativeAltitudeMeters"] = (relativeAltitudeMeters * 10).rounded() / 10 }
        return output
    }
}

final class StressInputsReader {
    private let store: HKHealthStore
    private let bpm = HKUnit.count().unitDivided(by: .minute())

    init(store: HKHealthStore) { self.store = store }

    // 60초 sub-cadence 로 호출. Apple Watch 출처 샘플만 값으로 인정하고 없으면 nil 로 둔다.
    func read(window: TimeInterval = 60) async -> StressInputs {
        var s = StressInputs()
        s.hrvSdnnMs = await latest(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), lookback: 2 * 3600)
        s.restingHeartRate = await latest(.restingHeartRate, unit: bpm, lookback: 86400)
        s.walkingHeartRate = await latest(.walkingHeartRateAverage, unit: bpm, lookback: 86400)
        s.respiratoryRate = await latest(.respiratoryRate, unit: bpm, lookback: 86400)
        s.activeEnergyKcal = await sum(.activeEnergyBurned, unit: .kilocalorie(), window: window)
        s.flightsClimbed = await sum(.flightsClimbed, unit: .count(), window: window)
        s.steps = await sum(.stepCount, unit: .count(), window: window)
        s.wristTemperatureC = await latestRaw(
            "HKQuantityTypeIdentifierAppleSleepingWristTemperature",
            unit: .degreeCelsius(),
            lookback: 86400
        )
        s.bloodPressureSystolic = await latest(.bloodPressureSystolic, unit: .millimeterOfMercury(), lookback: 86400)
        s.bloodPressureDiastolic = await latest(.bloodPressureDiastolic, unit: .millimeterOfMercury(), lookback: 86400)
        let ecg = await latestECG(lookback: 86400 * 7)
        s.ecgClassification = ecg.classification
        s.ecgAverageHeartRate = ecg.averageHeartRate
        return s
    }

    // 모든 스트레스 입력 타입(권한 read 셋 구성용).
    static var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = [
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.walkingHeartRateAverage),
            HKQuantityType(.respiratoryRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.flightsClimbed),
            HKQuantityType(.stepCount),
            HKQuantityType(.bloodPressureSystolic),
            HKQuantityType(.bloodPressureDiastolic),
            HKObjectType.electrocardiogramType(),
        ]
        if let wristType = HKObjectType.quantityType(
            forIdentifier: HKQuantityTypeIdentifier(rawValue: "HKQuantityTypeIdentifierAppleSleepingWristTemperature")
        ) {
            types.insert(wristType)
        }
        return types
    }

    static func isAppleWatchSample(_ sample: HKSample) -> Bool {
        if sample.device?.name?.localizedCaseInsensitiveContains("Apple Watch") == true {
            return true
        }
        if sample.device?.model?.localizedCaseInsensitiveContains("Watch") == true {
            return true
        }
        if sample.sourceRevision.productType?.localizedCaseInsensitiveContains("Watch") == true {
            return true
        }
        return sample.sourceRevision.source.bundleIdentifier.localizedCaseInsensitiveContains("watch")
    }

    // lookback 내 Apple Watch 출처 가장 최근 1건.
    private func latest(_ id: HKQuantityTypeIdentifier, unit: HKUnit, lookback: TimeInterval) async -> Double? {
        guard let type = HKObjectType.quantityType(forIdentifier: id) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-lookback), end: Date())
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
        return await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: predicate, limit: 20, sortDescriptors: sort) { _, samples, _ in
                let sample = (samples as? [HKQuantitySample])?.first(where: Self.isAppleWatchSample)
                let v = sample?.quantity.doubleValue(for: unit)
                cont.resume(returning: v)
            }
            store.execute(q)
        }
    }

    private func latestRaw(_ rawIdentifier: String, unit: HKUnit, lookback: TimeInterval) async -> Double? {
        guard let type = HKObjectType.quantityType(
            forIdentifier: HKQuantityTypeIdentifier(rawValue: rawIdentifier)
        ) else {
            return nil
        }
        let predicate = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-lookback), end: Date())
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
        return await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: predicate, limit: 20, sortDescriptors: sort) { _, samples, _ in
                let sample = (samples as? [HKQuantitySample])?.first(where: Self.isAppleWatchSample)
                let v = sample?.quantity.doubleValue(for: unit)
                cont.resume(returning: v)
            }
            store.execute(q)
        }
    }

    // window 구간 Apple Watch 출처 누적 합.
    private func sum(_ id: HKQuantityTypeIdentifier, unit: HKUnit, window: TimeInterval) async -> Double? {
        guard let type = HKObjectType.quantityType(forIdentifier: id) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-window), end: Date())
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
        return await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: sort) { _, samples, _ in
                let total = (samples as? [HKQuantitySample])?
                    .filter(Self.isAppleWatchSample)
                    .reduce(0.0) { $0 + $1.quantity.doubleValue(for: unit) }
                cont.resume(returning: total.flatMap { $0 > 0 ? $0 : nil })
            }
            store.execute(q)
        }
    }

    private func latestECG(lookback: TimeInterval) async -> (classification: String?, averageHeartRate: Double?) {
        let type = HKObjectType.electrocardiogramType()
        let predicate = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-lookback), end: Date())
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
        return await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: predicate, limit: 1, sortDescriptors: sort) { _, samples, _ in
                guard let ecg = (samples as? [HKElectrocardiogram])?.first(where: Self.isAppleWatchSample) else {
                    cont.resume(returning: (nil, nil))
                    return
                }
                let average = ecg.averageHeartRate?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                cont.resume(returning: (Self.ecgLabel(for: ecg.classification), average))
            }
            store.execute(q)
        }
    }

    private static func ecgLabel(for classification: HKElectrocardiogram.Classification) -> String? {
        switch classification {
        case .sinusRhythm:
            return "동리듬"
        case .atrialFibrillation:
            return "심방세동"
        case .inconclusiveLowHeartRate:
            return "저심박 불명확"
        case .inconclusiveHighHeartRate:
            return "고심박 불명확"
        case .inconclusivePoorReading:
            return "품질 낮음"
        case .inconclusiveOther:
            return "판정 불명확"
        case .notSet:
            return nil
        case .unrecognized:
            return "알 수 없음"
        @unknown default:
            return "알 수 없음"
        }
    }
}
