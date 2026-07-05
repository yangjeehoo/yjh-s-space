// 워치 인앱 설정 스토어 — 연동 URL + 작업자 프로필(이름/사원번호) 편집·영속
// 정식 HTTPS 대시보드 API를 기본값으로 사용하고, iPhone 앱에서 받은 로그인/연동 정보를 함께 반영한다.
// 작업자 식별자(workerId)는 사원번호에서 파생 → 대시보드에서 폰/다른 워치와 자동 분리.
import Foundation
import Combine
import WatchConnectivity

enum WatchAppMode: String {
    case admin
    case worker

    var title: String {
        switch self {
        case .admin: return "관리자"
        case .worker: return "근로자"
        }
    }
}

final class ConnectionSettings: NSObject, ObservableObject, WCSessionDelegate {
    private enum SyncRequest: String {
        case sessionSync = "watchSessionSync"
        case manualSync = "watchManualSync"
        case watchNfcScan = "watchNfcScan"
        case watchNfcScanResult = "watchNfcScanResult"
    }

    // 기본값 — 빌드 설정(RECEIVER_URL_DEFAULT) 미주입/무효 시의 최종 폴백.
    private static let fallbackURLString =
        "https://vitalguard-dashboard-569797426568.asia-northeast3.run.app/api/mock/vital"
    static let defaultWorkerName = "워치PoC"
    static let defaultEmployeeId = "EMP-9001"

    private static let urlKey = "receiverURL"
    private static let nameKey = "workerName"
    private static let empKey = "employeeId"
    private static let loginIdKey = "watchLoginId"
    private static let appModeKey = "watchAppMode"
    private static let syncIntervalKey = "watchSyncIntervalSeconds"
    private static let walletIdentityEncodedKey = "watchWalletIdentityEncoded"
    private static let walletBarcodeValueKey = "watchWalletBarcodeValue"
    private static let walletDisplayNameKey = "watchWalletDisplayName"
    private static let walletEmployeeIdKey = "watchWalletEmployeeId"
    private static let walletQRPNGDataKey = "watchWalletQRPNGData"
    private static let walletBarcodePNGDataKey = "watchWalletBarcodePNGData"
    // 마지막으로 적용된 번들 기본 URL 의 스탬프. 새 빌드에서 defaultURLString 이 바뀌면(재설치)
    // 저장된 옛 URL 을 자동으로 새 기본값으로 교체 → 터널 회전 후 재설치 시 인앱 수정 없이 즉시 반영.
    private static let urlStampKey = "receiverURLStamp"

    @Published var urlString: String {
        didSet { UserDefaults.standard.set(urlString, forKey: Self.urlKey) }
    }
    @Published var workerName: String {
        didSet { UserDefaults.standard.set(workerName, forKey: Self.nameKey) }
    }
    @Published var employeeId: String {
        didSet { UserDefaults.standard.set(employeeId, forKey: Self.empKey) }
    }
    @Published var loginId: String {
        didSet { UserDefaults.standard.set(loginId, forKey: Self.loginIdKey) }
    }
    @Published var appMode: WatchAppMode {
        didSet { UserDefaults.standard.set(appMode.rawValue, forKey: Self.appModeKey) }
    }
    @Published var syncIntervalSeconds: Double {
        didSet {
            let clamped = Self.clampedSyncInterval(syncIntervalSeconds)
            if syncIntervalSeconds != clamped {
                syncIntervalSeconds = clamped
                return
            }
            UserDefaults.standard.set(syncIntervalSeconds, forKey: Self.syncIntervalKey)
        }
    }
    @Published var walletIdentityEncoded: String {
        didSet { UserDefaults.standard.set(walletIdentityEncoded, forKey: Self.walletIdentityEncodedKey) }
    }
    @Published var walletBarcodeValue: String {
        didSet { UserDefaults.standard.set(walletBarcodeValue, forKey: Self.walletBarcodeValueKey) }
    }
    @Published var walletDisplayName: String {
        didSet { UserDefaults.standard.set(walletDisplayName, forKey: Self.walletDisplayNameKey) }
    }
    @Published var walletEmployeeId: String {
        didSet { UserDefaults.standard.set(walletEmployeeId, forKey: Self.walletEmployeeIdKey) }
    }
    @Published var walletQRPNGData: Data {
        didSet { UserDefaults.standard.set(walletQRPNGData, forKey: Self.walletQRPNGDataKey) }
    }
    @Published var walletBarcodePNGData: Data {
        didSet { UserDefaults.standard.set(walletBarcodePNGData, forKey: Self.walletBarcodePNGDataKey) }
    }

    override init() {
        let d = UserDefaults.standard
        let bundledDefaultURL = Self.bundledDefaultURLString()
        Self.migrateDefaultURLIfNeeded(d, bundledDefaultURL: bundledDefaultURL)
        urlString = d.string(forKey: Self.urlKey) ?? bundledDefaultURL
        workerName = d.string(forKey: Self.nameKey) ?? Self.defaultWorkerName
        employeeId = d.string(forKey: Self.empKey) ?? Self.defaultEmployeeId
        loginId = d.string(forKey: Self.loginIdKey) ?? ""
        let rawMode = d.string(forKey: Self.appModeKey) ?? WatchAppMode.worker.rawValue
        appMode = WatchAppMode(rawValue: rawMode) ?? .worker
        let savedInterval = d.object(forKey: Self.syncIntervalKey) as? Double ?? 10
        syncIntervalSeconds = Self.clampedSyncInterval(savedInterval)
        walletIdentityEncoded = d.string(forKey: Self.walletIdentityEncodedKey) ?? ""
        walletBarcodeValue = d.string(forKey: Self.walletBarcodeValueKey) ?? ""
        walletDisplayName = d.string(forKey: Self.walletDisplayNameKey) ?? ""
        walletEmployeeId = d.string(forKey: Self.walletEmployeeIdKey) ?? ""
        walletQRPNGData = d.data(forKey: Self.walletQRPNGDataKey) ?? Data()
        walletBarcodePNGData = d.data(forKey: Self.walletBarcodePNGDataKey) ?? Data()
        super.init()
        activatePhoneSession()
    }

    var isLoggedIn: Bool {
        !loginId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func signIn(id: String) {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        loginId = normalized
        appMode = Self.mode(for: normalized)
    }

    func signIn(id: String, mode: WatchAppMode) {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        loginId = normalized
        appMode = mode
    }

    func signOut() {
        loginId = ""
        appMode = .worker
    }

    func activatePhoneSession() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        applyPhoneContext(WCSession.default.applicationContext)
    }

    func syncLoginFromPhone() {
        activatePhoneSession()
        let request: [String: Any] = ["request": "loginApproval", "source": "VitAlGuard-Watch"]
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(request, replyHandler: { [weak self] reply in
                if reply["source"] as? String == "VitAlGuard-iPhone" {
                    self?.applyPhoneContext(reply)
                }
            }, errorHandler: { _ in
                WCSession.default.transferUserInfo(request)
            })
        } else {
            WCSession.default.transferUserInfo(request)
        }
    }

    static func publishMeasuredVitals(_ snapshot: MeasuredVitalSnapshot) {
        guard WCSession.isSupported() else { return }
        let payload = snapshot.dictionary
        if WCSession.default.activationState == .notActivated {
            WCSession.default.activate()
        }
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: nil) { _ in
                WCSession.default.transferUserInfo(payload)
            }
        } else {
            WCSession.default.transferUserInfo(payload)
        }
    }

    func requestManualSync(reason: String = "manual") {
        let request: [String: Any] = [
            "source": "VitAlGuard-iPhone",
            "request": SyncRequest.manualSync.rawValue,
            "requestReason": reason,
            "mode": appMode.rawValue,
            "syncIntervalSeconds": Self.clampedSyncInterval(syncIntervalSeconds),
            "endpointURL": currentURLString()
        ]
        if WCSession.default.activationState == .notActivated {
            activatePhoneSession()
        }
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(request, replyHandler: nil) { _ in
                WCSession.default.transferUserInfo(request)
            }
        } else {
            WCSession.default.transferUserInfo(request)
        }
    }

    func requestWatchNFCScan() {
        activatePhoneSession()
        let requestId = UUID().uuidString
        let request: [String: Any] = [
            "source": "VitAlGuard-Watch",
            "request": SyncRequest.watchNfcScan.rawValue,
            "requestId": requestId
        ]
        NotificationCenter.default.post(
            name: .vitalguardWatchNfcScanResult,
            object: nil,
            userInfo: [
                "request": SyncRequest.watchNfcScanResult.rawValue,
                "status": "requesting",
                "message": "아이폰에서 NFC 태그 조회를 요청했습니다.",
                "requestId": requestId,
                "source": "VitAlGuard-Watch"
            ]
        )
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(request, replyHandler: nil) { _ in
                WCSession.default.transferUserInfo(request)
            }
        } else {
            WCSession.default.transferUserInfo(request)
        }
    }

    private func applyPhoneContext(_ context: [String: Any]) {
        guard context["source"] as? String == "VitAlGuard-iPhone" else { return }
        let loggedIn = context["loggedIn"] as? Bool ?? false
        let incomingId = (context["loginId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingMode = WatchAppMode(rawValue: context["mode"] as? String ?? "") ?? Self.mode(for: incomingId)
        let incomingInterval = context["syncIntervalSeconds"] as? Double
        let incomingEndpoint = (context["endpointURL"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingWalletEncoded = (context["walletIdentityEncoded"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingBarcode = (context["walletBarcodeValue"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingWallet = context["walletIdentity"] as? [String: String]
        let incomingWalletAny = context["walletIdentity"] as? [String: Any]
        let incomingWalletName = (incomingWallet?["name"] ?? incomingWalletAny?["name"] as? String ?? incomingId)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingWalletEmployeeId = (incomingWallet?["employeeId"] ?? incomingWalletAny?["employeeId"] as? String ?? incomingBarcode)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingQRPNGData = context["walletQRPNGData"] as? Data
        let incomingBarcodePNGData = context["walletBarcodePNGData"] as? Data

        DispatchQueue.main.async {
            if loggedIn, !incomingId.isEmpty {
                self.loginId = incomingId
                self.appMode = incomingMode
                if incomingMode == .worker {
                    self.employeeId = incomingId
                } else {
                    self.employeeId = Self.defaultEmployeeId
                }
            } else {
                self.loginId = ""
                self.appMode = .worker
            }
            if let incomingInterval {
                self.syncIntervalSeconds = incomingInterval
            }
            if !incomingEndpoint.isEmpty, URL(string: incomingEndpoint) != nil {
                self.urlString = incomingEndpoint
            }
            if !incomingWalletEncoded.isEmpty {
                self.walletIdentityEncoded = incomingWalletEncoded
                self.walletBarcodeValue = incomingBarcode
                self.walletDisplayName = incomingWalletName.isEmpty ? incomingId : incomingWalletName
                self.walletEmployeeId = incomingWalletEmployeeId.isEmpty ? incomingBarcode : incomingWalletEmployeeId
                if let incomingQRPNGData {
                    self.walletQRPNGData = incomingQRPNGData
                }
                if let incomingBarcodePNGData {
                    self.walletBarcodePNGData = incomingBarcodePNGData
                }
            }
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if message["request"] as? String == SyncRequest.manualSync.rawValue {
            applyPhoneContext(message)
            postManualSyncRequestIfNeeded(message)
            replyHandler(["status": "watchManualSyncAccepted", "source": "VitAlGuard-Watch"])
            return
        } else if message["request"] as? String == SyncRequest.watchNfcScanResult.rawValue {
            postWatchNFCScanResult(message)
            replyHandler(["status": "watchNfcScanResultAccepted", "source": "VitAlGuard-Watch"])
            return
        }
        if message["source"] as? String == "VitAlGuard-iPhone" || message["request"] as? String == SyncRequest.sessionSync.rawValue {
            applyPhoneContext(message)
            replyHandler(["status": "phoneContextApplied", "source": "VitAlGuard-Watch"])
            return
        }
        replyHandler(["status": "ignored"])
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if message["source"] as? String == "VitAlGuard-WatchVitals" {
            // 실측 payload는 현재 애플워치 샘플은 측정/전송 흐름에서 자체적으로 처리하고 있으므로,
            // iPhone 쪽 메시지는 동기화 요청/로그인 동기화용만 수신 처리합니다.
            return
        }
        if message["request"] as? String == SyncRequest.watchNfcScanResult.rawValue {
            postWatchNFCScanResult(message)
        }
        if message["request"] as? String == SyncRequest.manualSync.rawValue {
            applyPhoneContext(message)
            postManualSyncRequestIfNeeded(message)
        } else if message["source"] as? String == "VitAlGuard-iPhone" || message["request"] as? String == SyncRequest.sessionSync.rawValue {
            applyPhoneContext(message)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        applyPhoneContext(applicationContext)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let request = userInfo["request"] as? String
        if request == SyncRequest.manualSync.rawValue {
            applyPhoneContext(userInfo)
            postManualSyncRequestIfNeeded(userInfo)
            return
        } else if request == SyncRequest.watchNfcScanResult.rawValue {
            postWatchNFCScanResult(userInfo)
        }
        applyPhoneContext(userInfo)
    }

    private func postManualSyncRequestIfNeeded(_ message: [String: Any]) {
        guard (message["request"] as? String) == SyncRequest.manualSync.rawValue else { return }
        NotificationCenter.default.post(name: .vitalguardWatchManualSyncRequest, object: nil)
    }

    private func postWatchNFCScanResult(_ message: [String: Any]) {
        guard message["request"] as? String == SyncRequest.watchNfcScanResult.rawValue else { return }
        NotificationCenter.default.post(name: .vitalguardWatchNfcScanResult, object: nil, userInfo: message)
    }

    private func currentURLString() -> String {
        Self.currentURL()?.absoluteString ?? Self.fallbackURLString
    }

    static func mode(for id: String) -> WatchAppMode {
        let lowered = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered.contains("admin")
            || lowered.contains("manager")
            || lowered.contains("adm")
            || lowered.contains("관리자") {
            return .admin
        }
        return .worker
    }

    // 번들 기본 URL 이 직전 적용본과 다르면(=새 빌드로 교체됨) 저장 URL 을 새 기본값으로 덮어쓴다.
    // 같은 빌드 내에서의 인앱 수동 편집은 스탬프가 일치하므로 보존된다(빌드당 1회만 갱신).
    private static func migrateDefaultURLIfNeeded(
        _ d: UserDefaults,
        bundledDefaultURL: String
    ) {
        if d.string(forKey: urlStampKey) != bundledDefaultURL {
            d.set(bundledDefaultURL, forKey: urlKey)
            d.set(bundledDefaultURL, forKey: urlStampKey)
        }
    }

    // 빌드 설정(RECEIVER_URL_DEFAULT) → Info.plist 경유 기본 URL. 미주입/빈값/미치환 토큰은 폴백.
    static func bundledDefaultURLString() -> String {
        let raw = Bundle.main.object(forInfoDictionaryKey: "ReceiverURLDefault") as? String
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty,
              !value.hasPrefix("$("),
              URL(string: value) != nil
        else { return fallbackURLString }
        return value
    }

    // 트랜스미터가 매 전송 시 최신값을 읽도록 하는 정적 접근(앱 재시작·세션 무관 즉시 반영).
    static func currentURL() -> URL? {
        let s = UserDefaults.standard.string(forKey: urlKey) ?? bundledDefaultURLString()
        return URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func currentWorkerName() -> String {
        (UserDefaults.standard.string(forKey: nameKey) ?? defaultWorkerName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func currentEmployeeId() -> String {
        (UserDefaults.standard.string(forKey: empKey) ?? defaultEmployeeId)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // workerId = 사원번호(입력 시) / 미입력 시 기본값. 항상 비어있지 않게 보장(스키마 min 1).
    static func currentWorkerId() -> String {
        let emp = currentEmployeeId()
        return emp.isEmpty ? defaultEmployeeId : emp
    }

    static func currentSyncIntervalSeconds() -> TimeInterval {
        let raw = UserDefaults.standard.object(forKey: syncIntervalKey) as? Double ?? 10
        return clampedSyncInterval(raw)
    }

    static func clampedSyncInterval(_ value: Double) -> Double {
        min(3599, max(5, value.rounded()))
    }

    static func formattedInterval(_ seconds: Double) -> String {
        let value = Int(clampedSyncInterval(seconds))
        if value >= 60 {
            let minutes = value / 60
            let remainder = value % 60
            return remainder == 0 ? "\(minutes)분" : "\(minutes)분 \(remainder)초"
        }
        return "\(value)초"
    }
}

extension Notification.Name {
    static let vitalguardWatchManualSyncRequest = Notification.Name("vitalguard.watch.manualSyncRequest")
    static let vitalguardWatchNfcScanResult = Notification.Name("vitalguard.watch.nfcScanResult")
}
