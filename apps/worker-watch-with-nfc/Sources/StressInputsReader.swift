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
    var wristTemperatureUpdatedAt: Date?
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
    private struct WristTemperatureCandidate {
        let value: Double
        let date: Date
        let isAppleWatchSample: Bool
        let preferredTypeOrder: Int
    }
    private static let wristTemperatureIdentifierBuckets = [
        [
            "HKQuantityTypeIdentifierAppleSleepingWristTemperature",
            "HKQuantityTypeIdentifierAppleWristTemperature"
        ],
        [
            "HKQuantityTypeIdentifierSkinTemperature",
            "HKQuantityTypeIdentifierBodyTemperature",
            "HKQuantityTypeIdentifierBasalBodyTemperature",
            "HKQuantityTypeIdentifierForeheadTemperature"
        ],
        [
            "HKQuantityTypeIdentifierEnvironmentalTemperature"
        ]
    ]

    private static let wristTemperatureIdentifiers = [
        "HKQuantityTypeIdentifierAppleWristTemperature",
        "HKQuantityTypeIdentifierAppleSleepingWristTemperature",
        "HKQuantityTypeIdentifierSkinTemperature",
        "HKQuantityTypeIdentifierBodyTemperature",
        "HKQuantityTypeIdentifierBasalBodyTemperature",
        "HKQuantityTypeIdentifierForeheadTemperature",
        "HKQuantityTypeIdentifierEnvironmentalTemperature"
    ]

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
        if let latestWristTemperature = await latestWristTemperature(window: 30 * 86400) {
            s.wristTemperatureC = latestWristTemperature.value
            s.wristTemperatureUpdatedAt = latestWristTemperature.measuredAt
        }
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
        for rawIdentifier in wristTemperatureIdentifiers {
            if let wristType = HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: rawIdentifier)) {
                types.insert(wristType)
            }
        }
        return types
    }

    private func latestWristTemperature(window: TimeInterval) async -> (value: Double, measuredAt: Date)? {
        for bucket in Self.wristTemperatureIdentifierBuckets {
            if let latest = await latestWristTemperature(from: bucket, lookback: window) {
                return latest
            }
        }
        return nil
    }

    private func latestWristTemperature(from identifiers: [String], lookback: TimeInterval) async -> (value: Double, measuredAt: Date)? {
        var candidates: [WristTemperatureCandidate] = []
        var watchCandidates: [WristTemperatureCandidate] = []
        candidates.reserveCapacity(identifiers.count)
        watchCandidates.reserveCapacity(identifiers.count)

        for rawIdentifier in identifiers {
            if let candidate = await latestRawCandidate(rawIdentifier, unit: .degreeCelsius(), lookback: lookback),
               let normalized = normalizeWristTemperature(candidate.value) {
                let wristCandidate = WristTemperatureCandidate(
                    value: normalized,
                    date: candidate.date,
                    isAppleWatchSample: candidate.isAppleWatchSample,
                    preferredTypeOrder: wristTypePriority(rawIdentifier)
                )
                candidates.append(wristCandidate)
                if wristCandidate.isAppleWatchSample {
                    watchCandidates.append(wristCandidate)
                }
            }
        }

        guard !candidates.isEmpty else { return nil }
        let sourceCandidates = watchCandidates.isEmpty ? candidates : watchCandidates
        let sortedByDate = sourceCandidates.sorted { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            if lhs.isAppleWatchSample != rhs.isAppleWatchSample {
                return lhs.isAppleWatchSample && !rhs.isAppleWatchSample
            }
            return lhs.preferredTypeOrder < rhs.preferredTypeOrder
        }
        guard let first = sortedByDate.first else { return nil }
        return (first.value, first.date)
    }

    private func wristTypePriority(_ rawIdentifier: String) -> Int {
        let buckets = Self.wristTemperatureIdentifierBuckets
        for (bucketIndex, bucket) in buckets.enumerated() {
            if let index = bucket.firstIndex(of: rawIdentifier) {
                return bucketIndex * 100 + index
            }
        }
        return 999
    }

    private func normalizeWristTemperature(_ value: Double) -> Double? {
        if (84...120).contains(value) {
            let celsius = (value - 32) * 5 / 9
            return (celsius * 10).rounded() / 10
        }
        if (20...45).contains(value) {
            return (value * 10).rounded() / 10
        }
        return nil
    }

    static func isAppleWatchSample(_ sample: HKSample) -> Bool {
        if sample.device?.name?.localizedCaseInsensitiveContains("Apple Watch") == true {
            return true
        }
        if sample.device?.manufacturer?.localizedCaseInsensitiveContains("Apple") == true,
           sample.device?.model?.localizedCaseInsensitiveContains("Watch") == true {
            return true
        }
        if sample.device?.model?.localizedCaseInsensitiveContains("Watch") == true {
            return true
        }
        if sample.sourceRevision.productType?.localizedCaseInsensitiveContains("Watch") == true {
            return true
        }
        if sample.sourceRevision.source.bundleIdentifier.localizedCaseInsensitiveContains("watch") {
            return true
        }
        let sourceName = sample.sourceRevision.source.name
        return sourceName.localizedCaseInsensitiveContains("Apple Watch")
            || sourceName == "애플워치"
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

    private func latestRawCandidate(
        _ rawIdentifier: String,
        unit: HKUnit,
        lookback: TimeInterval
    ) async -> WristTemperatureCandidate? {
        guard let type = HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: rawIdentifier)) else {
            return nil
        }

        let predicate = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-lookback), end: Date())
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]

        return await withCheckedContinuation { (cont: CheckedContinuation<WristTemperatureCandidate?, Never>) in
            let q = HKSampleQuery(sampleType: type, predicate: predicate, limit: 25, sortDescriptors: sort) { _, samples, error in
                if error != nil {
                    cont.resume(returning: nil)
                    return
                }

                let quantitySamples = samples as? [HKQuantitySample]
                let candidates = quantitySamples?
                    .compactMap { sample -> WristTemperatureCandidate? in
                        let value = sample.quantity.doubleValue(for: unit)
                        return WristTemperatureCandidate(
                            value: value,
                            date: sample.endDate,
                            isAppleWatchSample: Self.isAppleWatchSample(sample),
                            preferredTypeOrder: 999
                        )
                    }
                    .sorted { lhs, rhs in
                        if lhs.date != rhs.date {
                            return lhs.date > rhs.date
                        }
                        if lhs.isAppleWatchSample != rhs.isAppleWatchSample {
                            return lhs.isAppleWatchSample && !rhs.isAppleWatchSample
                        }
                        return lhs.preferredTypeOrder < rhs.preferredTypeOrder
                    }

                let watchSample = candidates?.first(where: \.isAppleWatchSample)
                let anySample = candidates?.first
                guard let sample = watchSample ?? anySample else {
                    cont.resume(returning: nil)
                    return
                }

                cont.resume(returning: sample)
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
