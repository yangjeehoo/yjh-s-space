import ActivityKit
import Foundation

enum AppMode: String, Codable, Hashable {
    case admin
    case worker
}

struct VitAlGuardActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var mode: String
        var title: String
        var status: String
        var detail: String
        var safetyIndex: Int
        var updatedAt: Date
    }

    var userId: String
}

enum VitAlGuardDashboardShared {
    static let safetyMonitor = "https://vitalguard-dashboard-569797426568.asia-northeast3.run.app"
    static let appAPI = "https://vitalguard-dashboard-569797426568.asia-northeast3.run.app/api/mock/vital"

    static func normalizedEndpoint(from raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return appAPI }
        guard var components = URLComponents(string: trimmed) else { return appAPI }
        if components.scheme == nil {
            components.scheme = "https"
        }
        if components.path.isEmpty || components.path == "/" {
            components.path = "/api/mock/vital"
        } else if components.path == "/api/mock" {
            components.path = "/api/mock/vital"
        }
        return components.url?.absoluteString ?? appAPI
    }

    static func payload(
        loginId: String,
        employeeId: String,
        workerName: String,
        mode: AppMode,
        reason: String,
        date: Date = Date()
    ) -> [String: Any] {
        let workerId: String
        if !employeeId.isEmpty {
            workerId = employeeId
        } else if !loginId.isEmpty {
            workerId = loginId
        } else {
            workerId = mode == .admin ? "admin001" : "worker001"
        }

        var output: [String: Any] = [
            "workerId": workerId,
            "ts": ISO8601DateFormatter().string(from: date),
            "workerName": workerName.isEmpty ? (mode == .admin ? "관리자 \(workerId)" : workerId) : workerName,
            "employeeId": employeeId.isEmpty ? workerId : employeeId,
            "jobTitle": mode == .admin ? "안전 관리자" : "현장 근로자",
            "manualSos": reason == "sos",
            "fallDetected": reason == "fall_demo",
            "source": "VitAlGuard-iPhone",
            "appMode": mode.rawValue,
            "syncReason": reason
        ]
        if !loginId.isEmpty {
            output["loginId"] = loginId
        }
        return output
    }
}

enum VitAlGuardSharedStorage {
    static let appGroupIdentifier = "group.com.yangjeehoo.vitalguard"
    private static let snapshotKey = "preview.watchSnapshot"
    private static let syncKey = "preview.lastWatchSync"
    private static let appModeKey = "preview.appMode"
    private static let walletIdentityKey = "preview.walletIdentity"
    private static let walletQRPNGDataKey = "preview.walletQRPNGData"
    private static let walletBarcodePNGDataKey = "preview.walletBarcodePNGData"
    private static let walletSyncKey = "preview.lastWalletSync"

    private static var appDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    static func saveWatchSnapshot(_ payload: [String: Any]) -> Bool {
        guard let source = payload["source"] as? String,
              source == "VitAlGuard-WatchVitals",
              JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload)
        else { return false }
        let defaults = appDefaults
        defaults.set(data, forKey: snapshotKey)
        defaults.set(Date(), forKey: syncKey)
        return true
    }

    static func loadWatchSnapshot() -> (values: [String: Any], receivedAt: Date)? {
        let defaults = appDefaults
        guard let data = defaults.data(forKey: snapshotKey),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let receivedAt = defaults.object(forKey: syncKey) as? Date ?? Date.distantPast
        return (values, receivedAt)
    }

    static func saveAppMode(_ mode: AppMode) {
        appDefaults.set(mode.rawValue, forKey: appModeKey)
    }

    static func loadAppMode() -> AppMode? {
        guard let raw = appDefaults.string(forKey: appModeKey) else { return nil }
        return AppMode(rawValue: raw)
    }

    static func saveWalletIdentity(_ payload: [String: String], qrPNGData: Data?, barcodePNGData: Data?) {
        let defaults = appDefaults
        defaults.set(payload, forKey: walletIdentityKey)
        defaults.set(qrPNGData, forKey: walletQRPNGDataKey)
        defaults.set(barcodePNGData, forKey: walletBarcodePNGDataKey)
        defaults.set(Date(), forKey: walletSyncKey)
    }

    static func loadWalletIdentity() -> (payload: [String: String], qrPNGData: Data?, barcodePNGData: Data?, receivedAt: Date)? {
        let defaults = appDefaults
        guard let payload = defaults.dictionary(forKey: walletIdentityKey) as? [String: String] else { return nil }
        return (
            payload,
            defaults.data(forKey: walletQRPNGDataKey),
            defaults.data(forKey: walletBarcodePNGDataKey),
            defaults.object(forKey: walletSyncKey) as? Date ?? Date.distantPast
        )
    }
}
