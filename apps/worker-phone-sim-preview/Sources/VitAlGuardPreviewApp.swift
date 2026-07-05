import AVFoundation
import AuthenticationServices
import CoreImage
import CoreLocation
import Photos
import PassKit
import SafariServices
import Vision
import VisionKit
import UIKit
import UserNotifications
import WatchConnectivity
import WidgetKit
import UniformTypeIdentifiers

// App Store/TestFlight 배포 프로파일에서 NFC entitlement가 준비될 때까지 비활성화.
private let isNFCFeatureEnabled = false

private extension Notification.Name {
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        configureNotifications()
        PhoneWatchBridge.shared.activate()
        installRootWindow()
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        PhoneWatchBridge.shared.publishCurrentSession()
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
    }

    func application(
        _ application: UIApplication,
        performFetchWithCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        completionHandler(.noData)
    }

    private func installRootWindow() {
        let controller = VitAlGuardPreviewController()
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.overrideUserInterfaceStyle = AppDelegate.savedThemeMode.interfaceStyle
        window.makeKeyAndVisible()
        self.window = window
    }

    private static var savedThemeMode: PreviewThemeMode {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.themeMode) ?? PreviewThemeMode.system.rawValue
        return PreviewThemeMode(rawValue: raw) ?? .system
    }

    private func configureNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                print("VitAlGuard notification authorization failed: \(error.localizedDescription)")
            }
            UserDefaults.standard.set(granted, forKey: PreviewSettingsKey.notificationPermissionGranted)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        guard notification.request.identifier == PhoneWatchBridge.loginApprovalNotificationId else {
            completionHandler([.banner, .list, .sound])
            return
        }
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.identifier == PhoneWatchBridge.loginApprovalNotificationId {
            PhoneWatchBridge.shared.approvePendingLoginRequestFromNotification()
        }
        completionHandler()
    }
}

private struct PhoneMeasuredVitalSnapshot {
    let values: [String: Any]
    let receivedAt: Date

    static var current: PhoneMeasuredVitalSnapshot {
        guard let snapshot = VitAlGuardSharedStorage.loadWatchSnapshot() else {
            return PhoneMeasuredVitalSnapshot(values: [:], receivedAt: Date.distantPast)
        }
        return PhoneMeasuredVitalSnapshot(values: snapshot.values, receivedAt: snapshot.receivedAt)
    }

    static func store(_ payload: [String: Any]) -> Bool {
        guard payload["source"] as? String == "VitAlGuard-WatchVitals",
              JSONSerialization.isValidJSONObject(payload) else {
            return false
        }
        return VitAlGuardSharedStorage.saveWatchSnapshot(payload)
    }

    func intValue(_ key: String) -> Int? {
        if let value = values[key] as? Int { return value }
        if let value = values[key] as? Double { return Int(value.rounded()) }
        if let value = values[key] as? String { return Int(value) }
        return nil
    }

    func doubleValue(_ key: String) -> Double? {
        if let value = values[key] as? Double { return value }
        if let value = values[key] as? Int { return Double(value) }
        if let value = values[key] as? String { return Double(value) }
        return nil
    }

    func stringValue(_ key: String) -> String? {
        guard let value = values[key] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value != "--" else {
            return nil
        }
        return value
    }

    func formattedInt(_ key: String, unit: String) -> (value: String, unit: String) {
        guard let value = intValue(key) else { return ("--", "") }
        return ("\(value)", unit)
    }

    func formattedDouble(_ key: String, unit: String, digits: Int = 1) -> (value: String, unit: String) {
        guard let value = doubleValue(key) else { return ("--", "") }
        return (String(format: "%.\(digits)f", value), unit)
    }
}

final class PhoneWatchBridge: NSObject, WCSessionDelegate {
    static let shared = PhoneWatchBridge()
    static let loginApprovalNotificationId = "vitalguard.watch.login.approval"
    static let didApproveWatchLoginNotification = Notification.Name("VitAlGuardDidApproveWatchLogin")
    static let didReceiveWatchVitalsNotification = Notification.Name("VitAlGuardDidReceiveWatchVitals")
    private var activated = false

    func activate() {
        guard WCSession.isSupported(), !activated else { return }
        activated = true
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func publishCurrentSession() {
        activate()
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: PreviewSettingsKey.loggedInId)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawMode = VitAlGuardSharedStorage.loadAppMode()?.rawValue
            ?? defaults.string(forKey: PreviewSettingsKey.appMode)
            ?? AppMode.worker.rawValue
        let sync = defaults.object(forKey: PreviewSettingsKey.syncInterval) as? Double ?? 10
        publish(loginId: id, mode: AppMode(rawValue: rawMode) ?? .worker, syncInterval: sync)
    }

    private func currentContext() -> [String: Any] {
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: PreviewSettingsKey.loggedInId)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawMode = VitAlGuardSharedStorage.loadAppMode()?.rawValue
            ?? defaults.string(forKey: PreviewSettingsKey.appMode)
            ?? AppMode.worker.rawValue
        let sync = defaults.object(forKey: PreviewSettingsKey.syncInterval) as? Double ?? 10
        var context: [String: Any] = [
            "source": "VitAlGuard-iPhone",
            "loggedIn": !id.isEmpty,
            "loginId": id,
            "mode": (AppMode(rawValue: rawMode) ?? .worker).rawValue,
            "syncIntervalSeconds": min(3599, max(5, sync.rounded())),
            "endpointURL": VitalGuardLinks.appAPI,
            "dashboardURL": VitalGuardLinks.safetyMonitor
        ]
        appendWalletIdentity(to: &context, mode: AppMode(rawValue: rawMode) ?? .worker)
        return context
    }

    func publish(loginId: String, mode: AppMode, syncInterval: Double) {
        guard WCSession.isSupported() else { return }
        var context: [String: Any] = [
            "source": "VitAlGuard-iPhone",
            "loggedIn": !loginId.isEmpty,
            "loginId": loginId,
            "mode": mode.rawValue,
            "syncIntervalSeconds": min(3599, max(5, syncInterval.rounded())),
            "endpointURL": VitalGuardLinks.appAPI,
            "dashboardURL": VitalGuardLinks.safetyMonitor
        ]
        appendWalletIdentity(to: &context, mode: mode)
        do {
            try WCSession.default.updateApplicationContext(context)
        } catch {
            WCSession.default.transferUserInfo(context)
        }

        sendSessionMessage(context)
    }

    func sendSessionMessage(
        _ context: [String: Any] = [:],
        reason: String = "manual",
        request: String = "watchSessionSync"
    ) {
        guard WCSession.isSupported() else { return }
        activate()
        guard !context.isEmpty else { return }
        var payload = context
        payload["request"] = request
        payload["requestReason"] = reason
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: { reply in
                if let status = reply["status"] as? String {
                    print("VitAlGuard watch sync reply: \(status)")
                }
            }, errorHandler: { error in
                print("VitAlGuard watch sync sendMessage failed: \(error.localizedDescription)")
                WCSession.default.transferUserInfo(payload)
            })
        } else {
            WCSession.default.transferUserInfo(payload)
        }
    }

    private func appendWalletIdentity(to context: inout [String: Any], mode: AppMode) {
        let payload = WalletIdentityPayload.load(role: mode)
        guard payload.hasEmployeeIdentity else { return }
        context["walletIdentity"] = payload.dictionary
        context["walletIdentityEncoded"] = payload.encodedString
        context["walletBarcodeValue"] = payload.employeeId.isEmpty ? payload.encodedString : payload.employeeId
        if let qrData = WalletIdentityViewController.makeQRCode(from: payload.encodedString)?.pngData() {
            context["walletQRPNGData"] = qrData
        }
        if let barcodeData = WalletIdentityViewController.makeCode128(from: payload.employeeId.isEmpty ? payload.encodedString : payload.employeeId)?.pngData() {
            context["walletBarcodePNGData"] = barcodeData
        }
        VitAlGuardSharedStorage.saveWalletIdentity(
            payload.dictionary,
            qrPNGData: context["walletQRPNGData"] as? Data,
            barcodePNGData: context["walletBarcodePNGData"] as? Data
        )
    }

    func requestLoginApprovalFromWatch() {
        UserDefaults.standard.set(true, forKey: PreviewSettingsKey.pendingWatchLoginApproval)
        scheduleLoginApprovalNotification()
    }

    func requestWatchManualSync(reason: String = "manual") {
        let context = currentContext()
        sendSessionMessage(context, reason: reason, request: "watchManualSync")
    }

    func approvePendingLoginRequestFromNotification() {
        UserDefaults.standard.set(false, forKey: PreviewSettingsKey.pendingWatchLoginApproval)
        publishCurrentSession()
        NotificationCenter.default.post(name: Self.didApproveWatchLoginNotification, object: nil)
    }

    private func scheduleLoginApprovalNotification() {
        let content = UNMutableNotificationContent()
        content.title = "VitAlGuard"
        content.body = "AppleWatch용 앱이 로그인 정보를 요청했습니다. 로그인 허용하시겠습니까?"
        content.sound = .default
        content.userInfo = ["request": "watchLoginApproval"]

        let request = UNNotificationRequest(
            identifier: Self.loginApprovalNotificationId,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false)
        )
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.loginApprovalNotificationId])
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                print("VitAlGuard login approval notification failed: \(error.localizedDescription)")
            }
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated {
            publishCurrentSession()
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if message["request"] as? String == "loginApproval" {
            DispatchQueue.main.async { [weak self] in
                self?.requestLoginApprovalFromWatch()
            }
            replyHandler(["status": "approvalRequested"])
        } else if message["request"] as? String == "loginContext" {
            replyHandler(currentContext())
            publishCurrentSession()
        } else if message["source"] as? String == "VitAlGuard-WatchVitals" {
            applyWatchVitals(message)
            replyHandler(["status": "vitalsAccepted"])
        } else {
            replyHandler([:])
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if message["source"] as? String == "VitAlGuard-WatchVitals" {
            applyWatchVitals(message)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if applicationContext["source"] as? String == "VitAlGuard-WatchVitals" {
            applyWatchVitals(applicationContext)
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if userInfo["request"] as? String == "loginApproval" {
            DispatchQueue.main.async { [weak self] in
                self?.requestLoginApprovalFromWatch()
            }
        } else if userInfo["source"] as? String == "VitAlGuard-WatchVitals" {
            applyWatchVitals(userInfo)
        }
    }

    private func applyWatchVitals(_ payload: [String: Any]) {
        guard PhoneMeasuredVitalSnapshot.store(payload) else { return }
        DispatchQueue.main.async {
            if let updatedString = payload["updatedAt"] as? String,
               let updatedAt = ISO8601DateFormatter().date(from: updatedString) {
                UserDefaults.standard.set(updatedAt, forKey: PreviewSettingsKey.lastWatchSync)
            } else {
                UserDefaults.standard.set(Date(), forKey: PreviewSettingsKey.lastWatchSync)
            }
            WidgetCenter.shared.reloadAllTimelines()
            NotificationCenter.default.post(name: Self.didReceiveWatchVitalsNotification, object: nil)
        }
    }
}

final class DashboardSyncService: NSObject {
    static let shared = DashboardSyncService()
    typealias Completion = (Bool, String) -> Void

    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var completions: [Int: Completion] = [:]
    private var uploadFiles: [Int: URL] = [:]
    private var responseCodes: [Int: Int] = [:]
    private lazy var backgroundSession: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.yangjeehoo.vitalguard.dashboard-sync")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
    }

    func normalizedEndpoint(from raw: String?) -> String {
        VitAlGuardDashboardShared.normalizedEndpoint(from: raw)
    }

    func checkReceiverConnection(reason: String, completion: Completion? = nil) {
        let endpointString = normalizedEndpoint(from: UserDefaults.standard.string(forKey: PreviewSettingsKey.endpoint))
        guard let endpoint = URL(string: endpointString) else {
            completion?(false, "대시보드 URL 형식이 올바르지 않습니다.")
            return
        }

        let payload = connectionCheckPayload(reason: reason)
        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion?(false, "대시보드 전송 데이터를 만들 수 없습니다.")
            return
        }

        beginBackgroundAllowance()
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20

        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitalguard-dashboard-\(UUID().uuidString).json")
        do {
            try body.write(to: fileURL, options: .atomic)
        } catch {
            endBackgroundAllowance()
            completion?(false, "대시보드 전송 파일을 만들 수 없습니다: \(error.localizedDescription)")
            return
        }

        let task = backgroundSession.uploadTask(with: request, fromFile: fileURL)
        completions[task.taskIdentifier] = completion
        uploadFiles[task.taskIdentifier] = fileURL
        task.resume()
    }

    private func connectionCheckPayload(reason: String) -> [String: Any] {
        [
            "workerId": "smoke_test",
            "ts": ISO8601DateFormatter().string(from: Date()),
            "source": "VitAlGuard-iPhone-preview",
            "syncReason": reason
        ]
    }

    private func beginBackgroundAllowance() {
        endBackgroundAllowance()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "VitAlGuardDashboardUpload") { [weak self] in
            self?.endBackgroundAllowance()
        }
    }

    private func endBackgroundAllowance() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

extension DashboardSyncService: URLSessionTaskDelegate, URLSessionDataDelegate {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        responseCodes[dataTask.taskIdentifier] = (response as? HTTPURLResponse)?.statusCode ?? 0
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.taskIdentifier
        let completion = completions.removeValue(forKey: taskID)
        let fileURL = uploadFiles.removeValue(forKey: taskID)
        let code = responseCodes.removeValue(forKey: taskID) ?? (task.response as? HTTPURLResponse)?.statusCode ?? 0

        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        endBackgroundAllowance()

        let ok = error == nil && (200..<300).contains(code)
        if ok {
            UserDefaults.standard.set(Date(), forKey: PreviewSettingsKey.lastDashboardSync)
        }

        let message: String
        if let error {
            message = "대시보드 연결 확인 실패: \(error.localizedDescription)"
        } else if ok {
            message = "대시보드 연결 확인 완료. 실제 저장 데이터는 Apple Watch 실측값만 사용합니다."
        } else {
            message = "대시보드 연결 확인 실패: HTTP \(code)"
        }

        DispatchQueue.main.async {
            completion?(ok, message)
        }
    }
}

private enum PreviewSettingsKey {
    static let workerName = "preview.workerName"
    static let employeeId = "preview.employeeId"
    static let walletPersonName = "preview.wallet.personName"
    static let walletEmployeeId = "preview.wallet.employeeId"
    static let walletPhone = "preview.wallet.phone"
    static let walletDepartment = "preview.wallet.department"
    static let walletRank = "preview.wallet.rank"
    static let walletJobTitle = "preview.wallet.jobTitle"
    static let walletWorkZone = "preview.wallet.workZone"
    static let endpoint = "preview.endpoint"
    static let autoCollection = "preview.autoCollection"
    static let lastDashboardSync = "preview.lastDashboardSync"
    static let appMode = "preview.appMode"
    static let themeMode = "preview.themeMode"
    static let loggedInId = "preview.loggedInId"
    static let syncInterval = "preview.watchSyncIntervalSeconds"
    static let lastWatchSync = "preview.lastWatchSync"
    static let watchSnapshot = "preview.watchSnapshot"
    static let pendingWatchLoginApproval = "preview.pendingWatchLoginApproval"
    static let notificationPermissionGranted = "preview.notificationPermissionGranted"
    static let adminHomeLayout = "preview.adminHomeLayout"
    static let workerHomeLayout = "preview.workerHomeLayout"
    static let adminHomeLayoutVersion = "preview.adminHomeLayoutVersion"
    static let watermarkShowDate = "preview.watermark.showDate"
    static let watermarkShowAddress = "preview.watermark.showAddress"
    static let watermarkShowCoordinate = "preview.watermark.showCoordinate"
    static let watermarkShowDevice = "preview.watermark.showDevice"
    static let watermarkTextColor = "preview.watermark.textColor"
    static let watermarkTextColorCustom = "preview.watermark.textColorCustom"
    static let watermarkFontScale = "preview.watermark.fontScale"
    static let watermarkBackgroundColor = "preview.watermark.backgroundColor"
    static let watermarkBackgroundAlpha = "preview.watermark.backgroundAlpha"
    static let watermarkPosition = "preview.watermark.position"
}

private enum WatermarkPosition: String, CaseIterable {
    case top
    case center
    case bottom

    var title: String {
        switch self {
        case .top: return "상단"
        case .center: return "중앙"
        case .bottom: return "하단"
        }
    }

    var index: Int { Self.allCases.firstIndex(of: self) ?? 2 }

    static func from(index: Int) -> Self {
        guard index >= 0 && index < Self.allCases.count else { return .bottom }
        return Self.allCases[index]
    }
}

private enum WatermarkBackgroundColorPreset: String, CaseIterable {
    case black = "black"
    case gray = "gray"
    case blue = "blue"
    case clear = "clear"

    var title: String {
        switch self {
        case .black: return "검정"
        case .gray: return "회색"
        case .blue: return "파랑"
        case .clear: return "투명"
        }
    }

    var color: UIColor {
        switch self {
        case .black: return UIColor.black
        case .gray: return UIColor.darkGray
        case .blue: return UIColor.systemBlue
        case .clear: return UIColor.clear
        }
    }

    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    static func from(raw: String?) -> Self {
        guard let raw, let preset = Self(rawValue: raw) else {
            return .black
        }
        return preset
    }

    static func from(index: Int) -> Self {
        guard index >= 0 && index < Self.allCases.count else { return .black }
        return Self.allCases[index]
    }
}

private enum WatermarkTextColorPreset: String, CaseIterable {
    case white = "white"
    case black = "black"
    case yellow = "yellow"
    case green = "green"
    case red = "red"

    var title: String {
        switch self {
        case .white: return "흰색"
        case .black: return "검은색"
        case .yellow: return "노란색"
        case .green: return "초록색"
        case .red: return "빨간색"
        }
    }

    var color: UIColor {
        switch self {
        case .white:
            return .white
        case .black:
            return .black
        case .yellow:
            return .yellow
        case .green:
            return .systemGreen
        case .red:
            return .systemRed
        }
    }

    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    static func from(raw: String?) -> Self {
        guard let raw, let preset = Self(rawValue: raw) else {
            return .white
        }
        return preset
    }

    static func from(index: Int) -> Self {
        guard index >= 0 && index < Self.allCases.count else { return .white }
        return Self.allCases[index]
    }
}

private enum VitalGuardLinks {
    static let safetyMonitor = "https://vitalguard-dashboard-569797426568.asia-northeast3.run.app"
    static let appAPI = "https://vitalguard-dashboard-569797426568.asia-northeast3.run.app"
}

enum PreviewThemeMode: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: return "시스템 설정"
        case .light: return "라이트 모드"
        case .dark: return "다크 모드"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private enum HomeSection: String, CaseIterable {
    case safetySignal
    case siteWeather
    case adminWatch
    case metrics
    case workers
    case cctv
    case adminAppleHealth
    case adminActions
    case workerSafety
    case workerWatch
    case workerAppleHealth
    case workerWeather
    case nearbyCctv
    case workerActions

    var title: String {
        switch self {
        case .safetySignal: return "현장 통합 안전 신호등"
        case .siteWeather: return "작업 구역 기상"
        case .adminWatch: return "실시간 Watch 데이터"
        case .metrics: return "생체 요약"
        case .workers: return "작업자 모니터링"
        case .cctv: return "현장 CCTV"
        case .adminAppleHealth: return "Apple Health / Wallet"
        case .adminActions: return "대시보드 연동"
        case .workerSafety: return "작업 안전지수"
        case .workerWatch: return "Watch 연동 데이터"
        case .workerAppleHealth: return "Apple Health / Wallet"
        case .workerWeather: return "작업 위치 기상"
        case .nearbyCctv: return "근처 CCTV"
        case .workerActions: return "대시보드 연동"
        }
    }

    var mode: AppMode {
        switch self {
        case .safetySignal, .siteWeather, .adminWatch, .metrics, .workers, .cctv, .adminAppleHealth, .adminActions:
            return .admin
        case .workerSafety, .workerWatch, .workerAppleHealth, .workerWeather, .nearbyCctv, .workerActions:
            return .worker
        }
    }

    static func defaults(for mode: AppMode) -> [HomeSection] {
        switch mode {
        case .admin:
            return [.safetySignal, .siteWeather, .adminWatch, .adminAppleHealth, .metrics, .workers, .cctv, .adminActions]
        case .worker:
            return [.workerSafety, .workerWatch, .workerAppleHealth, .workerWeather, .nearbyCctv, .workerActions]
        }
    }

    static func storageKey(for mode: AppMode) -> String {
        mode == .admin ? PreviewSettingsKey.adminHomeLayout : PreviewSettingsKey.workerHomeLayout
    }

    static func savedOrder(for mode: AppMode) -> [HomeSection] {
        let defaults = Self.defaults(for: mode)
        let key = Self.storageKey(for: mode)
        guard let stored = UserDefaults.standard.array(forKey: key) as? [String] else {
            return defaults
        }
        var sections = stored.compactMap(HomeSection.init(rawValue:)).filter { $0.mode == mode }
        for section in defaults where !sections.contains(section) {
            sections.append(section)
        }
        return sections
    }

    static func save(_ sections: [HomeSection], for mode: AppMode) {
        let values = sections.filter { $0.mode == mode }.map(\.rawValue)
        UserDefaults.standard.set(values, forKey: Self.storageKey(for: mode))
    }

    static func migrateAdminDefaultIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: PreviewSettingsKey.adminHomeLayoutVersion) < 1 else { return }
        save(Self.defaults(for: .admin), for: .admin)
        defaults.set(1, forKey: PreviewSettingsKey.adminHomeLayoutVersion)
    }
}

final class VitAlGuardPreviewController: UIViewController,
    UIImagePickerControllerDelegate,
    UINavigationControllerDelegate,
    VNDocumentCameraViewControllerDelegate,
    UIDocumentPickerDelegate,
    CLLocationManagerDelegate,
    ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    private enum ScanMode {
        case none
        case documentOCR
        case mediaPhoto
        case mediaVideo

        var scanType: String {
            switch self {
            case .documentOCR:
                return "document"
            case .mediaPhoto:
                return "photo"
            case .mediaVideo:
                return "video"
            case .none:
                return "none"
            }
        }
    }

    private typealias WatchVital = (title: String, value: String, unit: String, color: UIColor)

    private let workers: [(String, String, String, String, UIColor)] = [
        ("대기", "김도윤", "--", "--", UIColor(red: 0.439, green: 0.439, blue: 0.447, alpha: 1.0)),
        ("대기", "박서연", "--", "--", UIColor(red: 0.439, green: 0.439, blue: 0.447, alpha: 1.0)),
        ("대기", "이하준", "--", "--", UIColor(red: 0.439, green: 0.439, blue: 0.447, alpha: 1.0))
    ]
    private let cameras: [(String, String, String, UIColor)] = [
        ("북문 게이트", "CCTV-01 · 작업자 진입 12명", "LIVE", UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0)),
        ("크레인 하부", "CCTV-04 · 안전거리 주의", "주의", UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0)),
        ("AED 존", "CCTV-08 · 구급함 접근 감지", "확인", UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0))
    ]
    private var watchVitals: [WatchVital] {
        let snapshot = PhoneMeasuredVitalSnapshot.current
        let heartRate = snapshot.formattedInt("heartRate", unit: "bpm")
        let spo2 = snapshot.formattedInt("spo2", unit: "%")
        let ecg = snapshot.stringValue("ecgStatus").map { ($0, "") } ?? ("--", "")
        let bloodPressure: (value: String, unit: String)
        if let systolic = snapshot.intValue("bloodPressureSystolic"),
           let diastolic = snapshot.intValue("bloodPressureDiastolic") {
            bloodPressure = ("\(systolic)/\(diastolic)", "mmHg")
        } else {
            bloodPressure = ("--", "")
        }
        let wristTemperature = snapshot.formattedDouble("wristTemperatureC", unit: "℃")
        let steps = snapshot.formattedInt("steps", unit: "보")
        let altitude = snapshot.formattedDouble("relativeAltitudeMeters", unit: "m")
        let hrv = snapshot.formattedDouble("hrvSdnnMs", unit: "ms", digits: 0)
        let energy = snapshot.formattedDouble("activeEnergyKcal", unit: "kcal", digits: 0)
        let respiratory = snapshot.formattedDouble("respiratoryRate", unit: "/분")
        return [
            ("심박", heartRate.value, heartRate.unit, UIColor(red: 0.83, green: 0.00, blue: 0.02, alpha: 1.0)),
            ("SpO₂", spo2.value, spo2.unit, UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0)),
            ("ECG", ecg.0, ecg.1, UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0)),
            ("혈압/고혈압", bloodPressure.value, bloodPressure.unit, UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0)),
            ("손목 온도", wristTemperature.value, wristTemperature.unit, UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0)),
            ("걸음 수", steps.value, steps.unit, UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0)),
            ("고도", altitude.value, altitude.unit, UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0)),
            ("HRV", hrv.value, hrv.unit, UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0)),
            ("활동량", energy.value, energy.unit, UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0)),
            ("호흡", respiratory.value, respiratory.unit, UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0))
        ]
    }
    private let nearbyCameras: [(String, String, String, UIColor)] = [
        ("내 위치 근처", "CCTV-04 · 38m", "LIVE", UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0)),
        ("크레인 작업구역", "CCTV-07 · 92m", "주의", UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0)),
        ("AED 보관함", "CCTV-08 · 126m", "연결", UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0))
    ]

    private let ink = UIColor(red: 0.067, green: 0.067, blue: 0.067, alpha: 1.0)
    private let canvas = UIColor.white
    private let softCloud = UIColor(red: 0.961, green: 0.961, blue: 0.961, alpha: 1.0)
    private let mute = UIColor(red: 0.439, green: 0.439, blue: 0.447, alpha: 1.0)
    private let stone = UIColor(red: 0.62, green: 0.62, blue: 0.627, alpha: 1.0)
    private let hairline = UIColor(red: 0.898, green: 0.898, blue: 0.898, alpha: 1.0)
    private let sale = UIColor(red: 0.827, green: 0.0, blue: 0.02, alpha: 1.0)
    private let charcoal = UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1.0)
    private let glassLight = UIColor.white.withAlphaComponent(0.62)
    private let glassDark = UIColor.white.withAlphaComponent(0.10)
    private let watermarkLocationManager = CLLocationManager()
    private let watermarkGeocoder = CLGeocoder()
    private let watermarkCacheQueue = DispatchQueue(label: "com.vitalguard.watermark-cache", qos: .utility)
    private let naverWeatherURL = URL(string: "https://weather.naver.com/today/05110525")!
    private var lastKnownWatermarkLocation: CLLocation?
    private var cachedWatermarkAddress: String?
    private var cachedWatermarkCoordinate: CLLocationCoordinate2D?
    private var traitRegistration: UITraitChangeRegistration?
    private let loginField = UITextField()
    private weak var rootScrollView: UIScrollView?
    private weak var loginPanelView: UIView?
    private var keyboardOverlap: CGFloat = 0
    private var dashboardSyncTimer: Timer?
    private var pendingScanMode: ScanMode = .none
    private var isUploadBusy = false
    override func viewDidLoad() {
        super.viewDidLoad()
        watermarkLocationManager.delegate = self
        watermarkLocationManager.desiredAccuracy = kCLLocationAccuracyBest
        watermarkLocationManager.activityType = .other
        watermarkLocationManager.distanceFilter = 5
        watermarkLocationManager.pausesLocationUpdatesAutomatically = true
        if #available(iOS 11.0, *) {
            watermarkLocationManager.showsBackgroundLocationIndicator = true
            watermarkLocationManager.allowsBackgroundLocationUpdates = true
        }
        applySavedTheme()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(showWatchLoginApprovalMessage),
            name: PhoneWatchBridge.didApproveWatchLoginNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWatchVitalsUpdated),
            name: PhoneWatchBridge.didReceiveWatchVitalsNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillHide),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
        buildInterface()
        if #available(iOS 17.0, *) {
            traitRegistration = registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: VitAlGuardPreviewController, _) in
                controller.applySavedTheme()
                controller.buildInterface()
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        watermarkLocationManager.stopUpdatingLocation()
    }

    private var savedThemeMode: PreviewThemeMode {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.themeMode) ?? PreviewThemeMode.system.rawValue
        return PreviewThemeMode(rawValue: raw) ?? .system
    }

    private func applySavedTheme() {
        overrideUserInterfaceStyle = savedThemeMode.interfaceStyle
        view.window?.overrideUserInterfaceStyle = savedThemeMode.interfaceStyle
    }

    private var isDark: Bool {
        switch savedThemeMode {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            return traitCollection.userInterfaceStyle == .dark
        }
    }

    private var pageColor: UIColor {
        isDark ? ink : canvas
    }

    private var textColor: UIColor {
        isDark ? canvas : ink
    }

    private var secondaryTextColor: UIColor {
        isDark ? stone : mute
    }

    private var tileColor: UIColor {
        isDark ? UIColor.white.withAlphaComponent(0.10) : UIColor.white.withAlphaComponent(0.68)
    }

    private var currentMode: AppMode {
        let raw = VitAlGuardSharedStorage.loadAppMode()?.rawValue
            ?? UserDefaults.standard.string(forKey: PreviewSettingsKey.appMode)
            ?? AppMode.worker.rawValue
        return AppMode(rawValue: raw) ?? .admin
    }

    private var loggedInID: String? {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.loggedInId)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw?.isEmpty == false ? raw : nil
    }

    private var glassFill: UIColor {
        isDark ? glassDark : glassLight
    }

    private var glassStroke: UIColor {
        isDark ? UIColor.white.withAlphaComponent(0.36) : UIColor.white.withAlphaComponent(0.74)
    }

    private var workerSubtitle: String {
        let defaults = UserDefaults.standard
        let name = defaults.string(forKey: PreviewSettingsKey.workerName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let employeeId = defaults.string(forKey: PreviewSettingsKey.employeeId)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefix = [name, employeeId].filter { !$0.isEmpty }.joined(separator: " · ")
        if currentMode == .admin {
            return "작업자 생체 관제 · CCTV · 작업구역 기상 연결됨"
        }
        return prefix.isEmpty ? "Watch 데이터 · 기상 · 근처 CCTV 연결됨" : "\(prefix) · Watch 데이터 연결됨"
    }

    private var endpointText: String {
        DashboardSyncService.shared.normalizedEndpoint(from: UserDefaults.standard.string(forKey: PreviewSettingsKey.endpoint))
    }

    private var syncIntervalSeconds: Int {
        let raw = UserDefaults.standard.object(forKey: PreviewSettingsKey.syncInterval) as? Double ?? 10
        return Int(min(3599, max(5, raw)).rounded())
    }

    private var formattedSyncInterval: String {
        if syncIntervalSeconds >= 60 {
            let minutes = syncIntervalSeconds / 60
            let seconds = syncIntervalSeconds % 60
            return seconds == 0 ? "\(minutes)분" : "\(minutes)분 \(seconds)초"
        }
        return "\(syncIntervalSeconds)초"
    }

    private var lastWatchSyncText: String {
        let snapshot = PhoneMeasuredVitalSnapshot.current
        guard snapshot.receivedAt > Date.distantPast else {
            return "수동 업데이트 대기"
        }
        let date = snapshot.receivedAt
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        return seconds < 60 ? "\(seconds)초 전 업데이트" : "\(seconds / 60)분 전 업데이트"
    }

    private func buildInterface() {
        HomeSection.migrateAdminDefaultIfNeeded()
        applySavedTheme()
        view.subviews.forEach { $0.removeFromSuperview() }
        view.backgroundColor = pageColor

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        rootScrollView = scroll
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 8
        scroll.addSubview(stack)

        let shouldShowHeader = loggedInID != nil
        if shouldShowHeader {
            let stickyHeader = UIView()
            stickyHeader.translatesAutoresizingMaskIntoConstraints = false
            stickyHeader.backgroundColor = pageColor
            view.addSubview(stickyHeader)

            let fixedHeader = utilityHeader()
            stickyHeader.addSubview(fixedHeader)

            NSLayoutConstraint.activate([
                stickyHeader.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                stickyHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                stickyHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                stickyHeader.heightAnchor.constraint(equalToConstant: 102),
                fixedHeader.topAnchor.constraint(equalTo: stickyHeader.topAnchor, constant: 8),
                fixedHeader.leadingAnchor.constraint(equalTo: stickyHeader.leadingAnchor, constant: 18),
                fixedHeader.trailingAnchor.constraint(equalTo: stickyHeader.trailingAnchor, constant: -18),
                fixedHeader.bottomAnchor.constraint(equalTo: stickyHeader.bottomAnchor, constant: -8)
            ])

            NSLayoutConstraint.deactivate([
                scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
            ])
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: stickyHeader.bottomAnchor),
                scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
                stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 18),
                stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -18),
                stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -28)
            ])
        } else {
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
                stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 18),
                stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -18),
                stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -28)
            ])
        }

        guard loggedInID != nil else {
            stopDashboardAutoSync()
            stack.addArrangedSubview(loginPosterPanel())
            stack.setCustomSpacing(8, after: stack.arrangedSubviews.last ?? stack)
            stack.addArrangedSubview(loginPanel())
            return
        }

        startDashboardAutoSyncIfNeeded()
        refreshLiveActivity()
        stack.addArrangedSubview(sessionPanel())

        for section in HomeSection.savedOrder(for: currentMode) {
            stack.addArrangedSubview(homeSectionView(for: section))
        }
    }

    private func homeSectionView(for section: HomeSection) -> UIView {
        switch section {
        case .safetySignal:
            return campaignTile()
        case .siteWeather:
            return siteWeatherPanel()
        case .adminWatch:
            return watchDataPanel(title: "실시간 Watch 데이터", subtitle: "관리자 관제 · \(lastWatchSyncText)")
        case .metrics:
            return metricsGrid()
        case .workers:
            return workerPanel()
        case .cctv:
            return cctvPanel()
        case .adminAppleHealth:
            return appleHealthWalletPanel(mode: .admin)
        case .adminActions:
            return actionPanel()
        case .workerSafety:
            return workerSafetySummary()
        case .workerWatch:
            return workerWatchPanel()
        case .workerAppleHealth:
            return appleHealthWalletPanel(mode: .worker)
        case .workerWeather:
            return workerWeatherPanel()
        case .nearbyCctv:
            return workerNearbyCctvPanel()
        case .workerActions:
            return workerActionPanel()
        }
    }

    private func utilityHeader() -> UIView {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let mark = logoImageButton()
        let title = label(currentMode == .admin ? "VitAlGuard 관리자" : "VitAlGuard 근로자", size: 22, weight: .black, color: textColor)
        let subtitle = label(workerSubtitle, size: 12, weight: .semibold, color: secondaryTextColor)
        let settings = buttonPill("설정", foreground: textColor, background: tileColor, width: 72)
        settings.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        mark.addTarget(self, action: #selector(openScanMenu), for: .touchUpInside)

        wrapper.addSubview(mark)
        wrapper.addSubview(title)
        wrapper.addSubview(subtitle)
        wrapper.addSubview(settings)

        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: 78),
            mark.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            mark.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 12),
            title.trailingAnchor.constraint(lessThanOrEqualTo: settings.leadingAnchor, constant: -10),
            title.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor, constant: -9),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: settings.leadingAnchor, constant: -10),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            settings.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            settings.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor)
        ])
        return wrapper
    }

    private func loginPanel() -> UIView {
        let panel = panelView(height: 384)
        loginPanelView = panel
        let mark = logoBox(size: 58, cornerRadius: 18, bleed: 5)
        let title = label("VitAlGuard", size: 28, weight: .black, color: textColor)
        let subtitle = label("Industrial Safety OS", size: 13, weight: .bold, color: secondaryTextColor)
        let prompt = label("ID 로그인", size: 17, weight: .black, color: textColor)
        let hint = label("대시보드 계정 기준 관리자/근로자 ID를 입력하세요.", size: 12, weight: .semibold, color: secondaryTextColor)
        let input = loginInput()
        let signup = buttonPillForActionRow("회원가입", foreground: textColor, background: tileColor)
        signup.addTarget(self, action: #selector(openSignup), for: .touchUpInside)
        signup.accessibilityLabel = "회원가입 버튼"

        let login = buttonPillForActionRow("로그인", foreground: canvas, background: ink)
        login.addTarget(self, action: #selector(loginWithID), for: .touchUpInside)
        login.accessibilityLabel = "로그인 버튼"
        let passkey = buttonPillForActionRow("Apple 암호 / 패스키 설정", foreground: textColor, background: tileColor)
        passkey.addTarget(self, action: #selector(setupPasskeyForLoginID), for: .touchUpInside)
        passkey.accessibilityLabel = "Apple 암호 및 패스키 설정 버튼"

        let actionRow = UIStackView(arrangedSubviews: [signup, login])
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.axis = .horizontal
        actionRow.spacing = 12
        actionRow.distribution = .fillEqually

        panel.addSubview(mark)
        panel.addSubview(title)
        panel.addSubview(subtitle)
        panel.addSubview(prompt)
        panel.addSubview(input)
        panel.addSubview(hint)
        panel.addSubview(actionRow)
        panel.addSubview(passkey)

        NSLayoutConstraint.activate([
            mark.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            mark.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            title.topAnchor.constraint(equalTo: mark.bottomAnchor, constant: 10),
            title.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            title.leadingAnchor.constraint(greaterThanOrEqualTo: panel.leadingAnchor, constant: 18),
            title.trailingAnchor.constraint(lessThanOrEqualTo: panel.trailingAnchor, constant: -18),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            subtitle.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            prompt.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 22),
            prompt.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 22),
            input.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 22),
            input.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -22),
            input.topAnchor.constraint(equalTo: prompt.bottomAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: input.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: input.trailingAnchor),
            hint.topAnchor.constraint(equalTo: input.bottomAnchor, constant: 7),
            actionRow.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 22),
            actionRow.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -22),
            actionRow.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 14),
            actionRow.heightAnchor.constraint(equalToConstant: 44),
            passkey.leadingAnchor.constraint(equalTo: actionRow.leadingAnchor),
            passkey.trailingAnchor.constraint(equalTo: actionRow.trailingAnchor),
            passkey.topAnchor.constraint(equalTo: actionRow.bottomAnchor, constant: 10),
            passkey.heightAnchor.constraint(equalToConstant: 42)
        ])
        return panel
    }

    private func loginPosterPanel() -> UIView {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: wrapper, cornerRadius: 28, fill: glassFill, borderColor: glassStroke)

        let imageView = UIImageView(image: UIImage(named: "IMG_E4667") ?? Bundle.main.path(forResource: "IMG_E4667", ofType: "jpg").flatMap { UIImage(contentsOfFile: $0) })
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 22
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = isDark ? UIColor.black.withAlphaComponent(0.18) : UIColor.white.withAlphaComponent(0.45)

        wrapper.addSubview(imageView)

        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: 382),
            imageView.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 8),
            imageView.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 8),
            imageView.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -8),
            imageView.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -8)
        ])
        return wrapper
    }

    private func loginInput() -> UIView {
        loginField.translatesAutoresizingMaskIntoConstraints = false
        loginField.textColor = textColor
        loginField.tintColor = textColor
        loginField.placeholder = "관리자 ID 또는 근로자 ID"
        loginField.font = UIFont.systemFont(ofSize: 17, weight: .bold)
        loginField.autocapitalizationType = .none
        loginField.autocorrectionType = .no
        loginField.clearButtonMode = .whileEditing
        loginField.returnKeyType = .go
        loginField.textContentType = .username
        loginField.keyboardType = .emailAddress
        loginField.addTarget(self, action: #selector(loginWithID), for: .primaryActionTriggered)
        loginField.addTarget(self, action: #selector(loginFieldDidBeginEditing), for: .editingDidBegin)

        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: wrapper, cornerRadius: 26, fill: glassFill, borderColor: glassStroke)
        wrapper.addSubview(loginField)
        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: 56),
            loginField.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 18),
            loginField.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -18),
            loginField.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor)
        ])
        return wrapper
    }

    private func sessionPanel() -> UIView {
        let panel = panelView(height: 96)
        let modeText = currentMode == .admin ? "관리자 모드" : "근로자 모드"
        let id = label(loggedInID ?? "-", size: 13, weight: .black, color: textColor)
        let mode = label(modeText, size: 12, weight: .black, color: currentMode == .admin ? UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0) : UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0))
        let notice = label("VitAlGuard 로고를 누르면 문서 스캔과 사진 및 비디오 촬영이 가능합니다.", size: 11, weight: .semibold, color: secondaryTextColor)
        notice.numberOfLines = 2
        let syncButton = buttonPill("Watch 업데이트", foreground: textColor, background: tileColor, width: 116)
        syncButton.titleLabel?.font = UIFont.systemFont(ofSize: 11, weight: .black)
        syncButton.addTarget(self, action: #selector(manualWatchSync), for: .touchUpInside)
        let logoutButton = buttonPill("로그아웃", foreground: textColor, background: tileColor, width: 82)
        logoutButton.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .black)
        logoutButton.addTarget(self, action: #selector(logoutSession), for: .touchUpInside)

        panel.addSubview(id)
        panel.addSubview(mode)
        panel.addSubview(notice)
        panel.addSubview(syncButton)
        panel.addSubview(logoutButton)

        NSLayoutConstraint.activate([
            id.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            id.topAnchor.constraint(equalTo: panel.topAnchor, constant: 15),
            id.trailingAnchor.constraint(lessThanOrEqualTo: syncButton.leadingAnchor, constant: -8),
            mode.leadingAnchor.constraint(equalTo: id.leadingAnchor),
            mode.topAnchor.constraint(equalTo: id.bottomAnchor, constant: 3),
            mode.trailingAnchor.constraint(lessThanOrEqualTo: syncButton.leadingAnchor, constant: -8),
            notice.leadingAnchor.constraint(equalTo: id.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: syncButton.leadingAnchor, constant: -8),
            notice.topAnchor.constraint(equalTo: mode.bottomAnchor, constant: 3),
            syncButton.trailingAnchor.constraint(equalTo: logoutButton.leadingAnchor, constant: -6),
            syncButton.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            logoutButton.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            logoutButton.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18)
        ])
        return panel
    }

    private func modeSwitcher() -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: container, cornerRadius: 26, fill: glassFill, borderColor: glassStroke)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 8
        stack.distribution = .fillEqually

        let admin = modeButton("관리자", mode: .admin)
        let worker = modeButton("근로자", mode: .worker)
        stack.addArrangedSubview(admin)
        stack.addArrangedSubview(worker)
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 58),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 7),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -7),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -7)
        ])
        return container
    }

    private func modeButton(_ title: String, mode: AppMode) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.setTitleColor(currentMode == mode ? canvas : textColor, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .black)
        button.layer.cornerRadius = 20
        button.layer.cornerCurve = .continuous
        button.backgroundColor = currentMode == mode ? ink : UIColor.clear
        button.layer.borderColor = glassStroke.cgColor
        button.layer.borderWidth = currentMode == mode ? 0 : 1
        switch mode {
        case .admin:
            button.addTarget(self, action: #selector(setAdminMode), for: .touchUpInside)
        case .worker:
            button.addTarget(self, action: #selector(setWorkerMode), for: .touchUpInside)
        }
        return button
    }

    private func campaignTile() -> UIView {
        let tile = UIView()
        tile.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(
            to: tile,
            cornerRadius: 24,
            fill: isDark ? charcoal.withAlphaComponent(0.88) : UIColor.white.withAlphaComponent(0.78),
            borderColor: glassStroke
        )

        let title = label("현장 통합 안전 신호등", size: 13, weight: .black, color: textColor)
        let overall = label("종합", size: 11, weight: .bold, color: secondaryTextColor)
        let status = label("위험", size: 11, weight: .black, color: sale)
        let lights = trafficLight(activeIndex: 2)

        let rows = UIStackView()
        rows.translatesAutoresizingMaskIntoConstraints = false
        rows.axis = .vertical
        rows.spacing = 4
        rows.distribution = .fillEqually
        rows.addArrangedSubview(safetySignalRow(icon: "cloud.sun", title: "현장 기상", state: "대기", detail: "현장 GPS 대기 · 작업자 GPS 수신 시 자동 평가", statusColor: secondaryTextColor, statusLevel: 0))
        rows.addArrangedSubview(safetySignalRow(icon: "person.2", title: "작업자", state: "대기", detail: "작업자 대기 · 작업자 등록 대기", statusColor: secondaryTextColor, statusLevel: 0))
        rows.addArrangedSubview(safetySignalRow(icon: "wind", title: "가스 감지", state: "위험", detail: "CO 52ppm · 탱크 야드 · 산소보안 방해", statusColor: sale, statusLevel: 2))
        rows.addArrangedSubview(safetySignalRow(icon: "heart.text.square", title: "AED", state: "위험", detail: "단말 배터리 부족 · 지하 주차장 B1 · 2건", statusColor: sale, statusLevel: 2))

        tile.addSubview(title)
        tile.addSubview(overall)
        tile.addSubview(lights)
        tile.addSubview(status)
        tile.addSubview(rows)

        NSLayoutConstraint.activate([
            tile.heightAnchor.constraint(equalToConstant: 136),
            title.topAnchor.constraint(equalTo: tile.topAnchor, constant: 11),
            title.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 14),
            title.trailingAnchor.constraint(lessThanOrEqualTo: overall.leadingAnchor, constant: -12),
            overall.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            lights.leadingAnchor.constraint(equalTo: overall.trailingAnchor, constant: 5),
            lights.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: lights.trailingAnchor, constant: 5),
            status.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -14),
            status.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            rows.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 7),
            rows.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 10),
            rows.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -10),
            rows.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -10)
        ])
        return tile
    }

    private func trafficLight(activeIndex: Int) -> UIView {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 3
        let colors = [
            UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0),
            UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0),
            sale
        ]
        colors.enumerated().forEach { index, color in
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = index == activeIndex ? color : color.withAlphaComponent(isDark ? 0.30 : 0.18)
            dot.layer.cornerRadius = 4
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8)
            ])
            stack.addArrangedSubview(dot)
        }
        return stack
    }

    private func safetySignalRow(icon: String, title: String, state: String, detail: String, statusColor: UIColor, statusLevel: Int) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.035) : UIColor.white.withAlphaComponent(0.72)
        row.layer.cornerRadius = 9
        row.layer.cornerCurve = .continuous
        row.layer.borderColor = (isDark ? UIColor.white.withAlphaComponent(0.08) : UIColor.black.withAlphaComponent(0.055)).cgColor
        row.layer.borderWidth = 0.6

        let image = UIImageView(image: UIImage(systemName: icon))
        image.translatesAutoresizingMaskIntoConstraints = false
        image.tintColor = secondaryTextColor
        image.contentMode = .scaleAspectFit
        let titleLabel = label(title, size: 11, weight: .black, color: textColor)
        let statusLight = trafficLight(activeIndex: statusLevel)
        let stateLabel = label(state, size: 10, weight: .black, color: statusColor)
        let detailLabel = label(detail, size: 9, weight: .semibold, color: secondaryTextColor)

        row.addSubview(image)
        row.addSubview(titleLabel)
        row.addSubview(statusLight)
        row.addSubview(stateLabel)
        row.addSubview(detailLabel)

        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 9),
            image.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 15),
            image.heightAnchor.constraint(equalToConstant: 15),
            titleLabel.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            titleLabel.widthAnchor.constraint(equalToConstant: 58),
            statusLight.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 5),
            statusLight.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            stateLabel.leadingAnchor.constraint(equalTo: statusLight.trailingAnchor, constant: 6),
            stateLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            stateLabel.widthAnchor.constraint(equalToConstant: 30),
            detailLabel.leadingAnchor.constraint(equalTo: stateLabel.trailingAnchor, constant: 6),
            detailLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8),
            detailLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func metricsGrid() -> UIView {
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = 8
        row.distribution = .fillEqually

        let snapshot = PhoneMeasuredVitalSnapshot.current
        let heartRate = snapshot.formattedInt("heartRate", unit: "bpm")
        let spo2 = snapshot.formattedInt("spo2", unit: "%")
        let wristTemperature = snapshot.formattedDouble("wristTemperatureC", unit: "℃")
        row.addArrangedSubview(metric("심박", heartRate.value, heartRate.unit, sale))
        row.addArrangedSubview(metric("SpO₂", spo2.value, spo2.unit, UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0)))
        row.addArrangedSubview(metric("손목 온도", wristTemperature.value, wristTemperature.unit, UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0)))

        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(row)
        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: 104),
            row.topAnchor.constraint(equalTo: wrapper.topAnchor),
            row.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])
        return wrapper
    }

    private func siteWeatherPanel() -> UIView {
        let panel = panelView(height: 182)
        let title = label("작업 구역 기상", size: 20, weight: .black, color: textColor)
        let openWeather = buttonPill("네이버 날씨", foreground: textColor, background: tileColor, width: 106)
        openWeather.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .black)
        openWeather.addTarget(self, action: #selector(openNaverWeather), for: .touchUpInside)
        let location = label("광주 북구 전체 작업 구역", size: 12, weight: .semibold, color: secondaryTextColor)
        location.textAlignment = .right
        let temp = label("28℃", size: 46, weight: .black, color: textColor)
        let details = label("체감온도 31℃ · 습도 67% · 풍속 2.4m/s\n강수확률 20% · 자외선 6 높음 · 미세먼지 보통 · 초미세먼지 좋음", size: 11, weight: .bold, color: secondaryTextColor)
        details.numberOfLines = 2
        details.lineBreakMode = .byWordWrapping
        let safety = label("작업 안전: 주의", size: 14, weight: .black, color: UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0))

        panel.addSubview(title)
        panel.addSubview(openWeather)
        panel.addSubview(location)
        panel.addSubview(temp)
        panel.addSubview(details)
        panel.addSubview(safety)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            openWeather.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            openWeather.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            openWeather.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            location.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            location.topAnchor.constraint(equalTo: openWeather.bottomAnchor, constant: 6),
            location.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            temp.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            temp.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),
            safety.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            safety.centerYAnchor.constraint(equalTo: temp.centerYAnchor),
            safety.leadingAnchor.constraint(greaterThanOrEqualTo: temp.trailingAnchor, constant: 14),
            details.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            details.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            details.topAnchor.constraint(equalTo: temp.bottomAnchor, constant: 4),
            details.bottomAnchor.constraint(lessThanOrEqualTo: panel.bottomAnchor, constant: -14)
        ])
        return panel
    }

    private func workerPanel() -> UIView {
        let panel = panelView(height: 256)
        let title = label("작업자 모니터링", size: 20, weight: .black, color: textColor)
        let sub = label("Worker grid", size: 12, weight: .semibold, color: secondaryTextColor)
        panel.addSubview(title)
        panel.addSubview(sub)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            sub.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            sub.centerYAnchor.constraint(equalTo: title.centerYAnchor)
        ])

        var previous: UIView = title
        for worker in workers {
            let row = workerRow(status: worker.0, name: worker.1, hr: worker.2, spo2: worker.3, color: worker.4)
            panel.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
                row.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
                row.topAnchor.constraint(equalTo: previous.bottomAnchor, constant: previous === title ? 18 : 8),
                row.heightAnchor.constraint(equalToConstant: 54)
            ])
            previous = row
        }
        return panel
    }

    private func cctvPanel() -> UIView {
        let panel = panelView(height: 252)
        let title = label("현장 CCTV", size: 20, weight: .black, color: textColor)
        let sub = label("Live camera", size: 12, weight: .semibold, color: secondaryTextColor)
        panel.addSubview(title)
        panel.addSubview(sub)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            sub.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            sub.centerYAnchor.constraint(equalTo: title.centerYAnchor)
        ])

        var previous: UIView = title
        for camera in cameras {
            let row = cameraRow(name: camera.0, meta: camera.1, state: camera.2, color: camera.3)
            panel.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
                row.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
                row.topAnchor.constraint(equalTo: previous.bottomAnchor, constant: previous === title ? 18 : 8),
                row.heightAnchor.constraint(equalToConstant: 54)
            ])
            previous = row
        }
        return panel
    }

    private func workerSafetySummary() -> UIView {
        let tile = UIView()
        tile.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(
            to: tile,
            cornerRadius: 34,
            fill: isDark ? charcoal.withAlphaComponent(0.88) : UIColor.white.withAlphaComponent(0.72),
            borderColor: glassStroke
        )

        let eyebrow = pill("MY SAFETY", foreground: isDark ? canvas : ink, background: isDark ? glassDark : glassLight, width: 112)
        let score = label("86", size: 66, weight: .black, color: isDark ? canvas : ink)
        let title = label("작업 안전지수", size: 16, weight: .black, color: secondaryTextColor)
        let status = label("정상 · 수분 보충 권장", size: 15, weight: .black, color: UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0))
        let cta = pill("관리자 호출", foreground: canvas, background: ink, width: 112)
        let alert = label("주의 알림 1", size: 13, weight: .black, color: sale)

        tile.addSubview(eyebrow)
        tile.addSubview(score)
        tile.addSubview(title)
        tile.addSubview(status)
        tile.addSubview(cta)
        tile.addSubview(alert)

        NSLayoutConstraint.activate([
            tile.heightAnchor.constraint(equalToConstant: 254),
            eyebrow.topAnchor.constraint(equalTo: tile.topAnchor, constant: 18),
            eyebrow.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 18),
            score.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 18),
            score.topAnchor.constraint(equalTo: eyebrow.bottomAnchor, constant: 24),
            title.leadingAnchor.constraint(equalTo: score.trailingAnchor, constant: 12),
            title.trailingAnchor.constraint(lessThanOrEqualTo: tile.trailingAnchor, constant: -18),
            title.lastBaselineAnchor.constraint(equalTo: score.lastBaselineAnchor, constant: -8),
            status.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 18),
            status.topAnchor.constraint(equalTo: score.bottomAnchor, constant: 6),
            status.trailingAnchor.constraint(lessThanOrEqualTo: tile.trailingAnchor, constant: -18),
            status.bottomAnchor.constraint(lessThanOrEqualTo: cta.topAnchor, constant: -14),
            cta.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 18),
            cta.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -18),
            alert.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -18),
            alert.leadingAnchor.constraint(greaterThanOrEqualTo: cta.trailingAnchor, constant: 12),
            alert.centerYAnchor.constraint(equalTo: cta.centerYAnchor)
        ])
        return tile
    }

    private func workerWatchPanel() -> UIView {
        watchDataPanel(title: "Watch 연동 데이터", subtitle: "Apple Watch · \(lastWatchSyncText)")
    }

    private func watchDataPanel(title titleText: String, subtitle subtitleText: String) -> UIView {
        let rows = Int(ceil(Double(watchVitals.count) / 2.0))
        let panel = panelView(height: CGFloat(74 + rows * 70))
        let title = label(titleText, size: 20, weight: .black, color: textColor)
        let sub = label("\(subtitleText) · 주기 \(formattedSyncInterval)", size: 12, weight: .semibold, color: secondaryTextColor)
        panel.addSubview(title)
        panel.addSubview(sub)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            sub.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            sub.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 10),
            sub.centerYAnchor.constraint(equalTo: title.centerYAnchor)
        ])

        let grid = UIStackView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.spacing = 8
        panel.addSubview(grid)

        for rowIndex in 0..<rows {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 8
            row.distribution = .fillEqually
            grid.addArrangedSubview(row)
            for columnIndex in 0..<2 {
                let index = rowIndex * 2 + columnIndex
                if index < watchVitals.count {
                    let vital = watchVitals[index]
                    row.addArrangedSubview(vitalTile(vital.0, value: vital.1, unit: vital.2, accent: vital.3))
                } else {
                    let spacer = UIView()
                    spacer.translatesAutoresizingMaskIntoConstraints = false
                    row.addArrangedSubview(spacer)
                }
            }
        }

        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),
            grid.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            grid.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            grid.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -18)
        ])
        return panel
    }

    private func workerWeatherPanel() -> UIView {
        let panel = panelView(height: 190)
        let title = label("작업 위치 기상", size: 20, weight: .black, color: textColor)
        let openWeather = buttonPill("네이버 날씨", foreground: textColor, background: tileColor, width: 106)
        openWeather.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .black)
        openWeather.addTarget(self, action: #selector(openNaverWeather), for: .touchUpInside)
        let location = label("광주 북구 현장 A", size: 12, weight: .semibold, color: secondaryTextColor)
        location.textAlignment = .right
        let temp = label("28℃", size: 48, weight: .black, color: textColor)
        let state = label("체감온도 31℃ · 습도 67% · 풍속 2.4m/s\n강수확률 20% · 자외선 6 높음 · 미세먼지 보통 · 초미세먼지 좋음", size: 11, weight: .bold, color: secondaryTextColor)
        state.numberOfLines = 2
        state.lineBreakMode = .byWordWrapping
        let safety = label("작업 안전: 주의", size: 14, weight: .black, color: UIColor(red: 0.70, green: 0.42, blue: 0.00, alpha: 1.0))

        panel.addSubview(title)
        panel.addSubview(openWeather)
        panel.addSubview(location)
        panel.addSubview(temp)
        panel.addSubview(state)
        panel.addSubview(safety)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            openWeather.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            openWeather.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            openWeather.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            location.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            location.topAnchor.constraint(equalTo: openWeather.bottomAnchor, constant: 6),
            location.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            temp.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            temp.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),
            safety.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            safety.leadingAnchor.constraint(greaterThanOrEqualTo: temp.trailingAnchor, constant: 14),
            safety.centerYAnchor.constraint(equalTo: temp.centerYAnchor),
            state.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            state.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            state.topAnchor.constraint(equalTo: temp.bottomAnchor, constant: 4),
            state.bottomAnchor.constraint(lessThanOrEqualTo: panel.bottomAnchor, constant: -14)
        ])
        return panel
    }

    private func workerNearbyCctvPanel() -> UIView {
        let panel = panelView(height: 252)
        let title = label("근처 CCTV", size: 20, weight: .black, color: textColor)
        let sub = label("위치 기반 추천", size: 12, weight: .semibold, color: secondaryTextColor)
        panel.addSubview(title)
        panel.addSubview(sub)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            sub.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            sub.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 10),
            sub.centerYAnchor.constraint(equalTo: title.centerYAnchor)
        ])

        var previous: UIView = title
        for camera in nearbyCameras {
            let row = cameraRow(name: camera.0, meta: camera.1, state: camera.2, color: camera.3)
            panel.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
                row.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
                row.topAnchor.constraint(equalTo: previous.bottomAnchor, constant: previous === title ? 18 : 8),
                row.heightAnchor.constraint(equalToConstant: 54)
            ])
            previous = row
        }
        return panel
    }

    private func workerActionPanel() -> UIView {
        return actionPanel(showManagerCall: true)
    }

    private func appleHealthWalletPanel(mode: AppMode) -> UIView {
        let panel = panelView(height: 252)
        let icon = UIImageView(image: UIImage(named: "VitAlGuardLayeredHealthIcon"))
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.contentMode = .scaleAspectFit
        icon.clipsToBounds = true
        icon.layer.cornerRadius = 18
        icon.layer.cornerCurve = .continuous
        icon.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.08) : UIColor.white.withAlphaComponent(0.72)

        let title = label("Apple Health / Wallet", size: 18, weight: .black, color: textColor)
        let subtitleText = mode == .admin
            ? "관리자는 Watch HealthKit 실측값과 검증 기록 준비 상태를 함께 확인합니다."
            : "근로자는 Watch HealthKit 실측값을 동기화하고 검증 기록 기능을 준비합니다."
        let subtitle = label(subtitleText, size: 12, weight: .semibold, color: secondaryTextColor)
        subtitle.numberOfLines = 2

        let health = capabilityChip(title: "Health", value: "Watch 실측값", symbol: "heart.text.square.fill", tint: UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0))
        let wallet = capabilityChip(title: "Wallet", value: "검증 기록 전용", symbol: "wallet.pass.fill", tint: ink)
        let chips = UIStackView(arrangedSubviews: [health, wallet])
        chips.translatesAutoresizingMaskIntoConstraints = false
        chips.axis = .horizontal
        chips.spacing = 8
        chips.distribution = .fillEqually

        let editor = buttonPillForActionRow("ID 정보 입력 / QR 생성", foreground: canvas, background: ink, compact: true)
        editor.addTarget(self, action: #selector(openWalletIdentityEditor), for: .touchUpInside)
        let info = buttonPillForActionRow("Wallet/Health 조건 보기", foreground: textColor, background: tileColor, compact: true)
        info.addTarget(self, action: #selector(showAppleHealthWalletInfo), for: .touchUpInside)

        panel.addSubview(icon)
        panel.addSubview(title)
        panel.addSubview(subtitle)
        panel.addSubview(chips)
        panel.addSubview(editor)
        panel.addSubview(info)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            icon.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            icon.widthAnchor.constraint(equalToConstant: 54),
            icon.heightAnchor.constraint(equalToConstant: 54),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            title.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 5),
            chips.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            chips.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            chips.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 14),
            chips.heightAnchor.constraint(equalToConstant: 44),
            editor.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            editor.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            editor.topAnchor.constraint(equalTo: chips.bottomAnchor, constant: 10),
            editor.heightAnchor.constraint(equalToConstant: 36),
            info.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            info.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            info.topAnchor.constraint(equalTo: editor.bottomAnchor, constant: 8),
            info.heightAnchor.constraint(equalToConstant: 36),
            info.bottomAnchor.constraint(lessThanOrEqualTo: panel.bottomAnchor, constant: -18)
        ])
        return panel
    }

    private func capabilityChip(title: String, value: String, symbol: String, tint: UIColor) -> UIView {
        let chip = UIView()
        chip.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(
            to: chip,
            cornerRadius: 18,
            fill: isDark ? UIColor.black.withAlphaComponent(0.16) : UIColor.white.withAlphaComponent(0.58),
            borderColor: glassStroke
        )

        let image = UIImageView(image: UIImage(systemName: symbol))
        image.translatesAutoresizingMaskIntoConstraints = false
        image.tintColor = tint
        image.contentMode = .scaleAspectFit

        let titleLabel = label(title, size: 11, weight: .black, color: textColor)
        let valueLabel = label(value, size: 9, weight: .bold, color: secondaryTextColor)

        chip.addSubview(image)
        chip.addSubview(titleLabel)
        chip.addSubview(valueLabel)

        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 10),
            image.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 18),
            image.heightAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -8),
            titleLabel.topAnchor.constraint(equalTo: chip.topAnchor, constant: 8),
            valueLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            valueLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1)
        ])
        return chip
    }

    private func actionPanel() -> UIView {
        return actionPanel(showManagerCall: false)
    }

    private func actionPanel(showManagerCall: Bool) -> UIView {
        let panel = panelView(height: showManagerCall ? 150 : 134)
        let title = label("대시보드 연동", size: 18, weight: .black, color: textColor)
        let endpoint = label(endpointText, size: 12, weight: .semibold, color: secondaryTextColor)
        let compactButton = showManagerCall
        let start = buttonPillForActionRow("수집 시작", foreground: canvas, background: ink, compact: compactButton)
        let fall = buttonPillForActionRow("낙상 시연", foreground: textColor, background: tileColor, compact: compactButton)
        let call = buttonPillForActionRow("관리자 호출", foreground: canvas, background: ink, compact: compactButton)
        let share = buttonPillForActionRow("위치 공유", foreground: textColor, background: tileColor, compact: compactButton)
        let sos = buttonPillForActionRow("SOS", foreground: canvas, background: sale, compact: compactButton)
        start.addTarget(self, action: #selector(startDashboardCollection), for: .touchUpInside)
        fall.addTarget(self, action: #selector(showFallDemo), for: .touchUpInside)
        sos.addTarget(self, action: #selector(showSOS), for: .touchUpInside)
        call.addTarget(self, action: #selector(showCall), for: .touchUpInside)
        share.addTarget(self, action: #selector(showShare), for: .touchUpInside)

        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .fill
        row.spacing = 8
        row.distribution = .fillEqually
        row.addArrangedSubview(start)
        row.addArrangedSubview(fall)
        row.addArrangedSubview(call)  // showManagerCall mode only
        row.addArrangedSubview(share)
        row.addArrangedSubview(sos)

        panel.addSubview(title)
        panel.addSubview(endpoint)
        panel.addSubview(row)

        if showManagerCall {
            call.isHidden = false
        } else {
            call.isHidden = true
        }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            title.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            endpoint.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            endpoint.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            endpoint.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            row.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            row.topAnchor.constraint(equalTo: endpoint.bottomAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -18),
            row.heightAnchor.constraint(equalToConstant: compactButton ? 38 : 44)
        ])
        return panel
    }

    private func metric(_ title: String, _ value: String, _ unit: String, _ accent: UIColor) -> UIView {
        let tile = panelView(height: 104, color: tileColor)
        let labelTitle = label(title, size: 12, weight: .bold, color: secondaryTextColor)
        let labelValue = label(value, size: 28, weight: .black, color: textColor)
        let labelUnit = label(unit, size: 11, weight: .black, color: accent)
        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = accent
        dot.layer.cornerRadius = 5

        tile.addSubview(dot)
        tile.addSubview(labelTitle)
        tile.addSubview(labelValue)
        tile.addSubview(labelUnit)
        NSLayoutConstraint.activate([
            dot.topAnchor.constraint(equalTo: tile.topAnchor, constant: 16),
            dot.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 14),
            dot.widthAnchor.constraint(equalToConstant: 10),
            dot.heightAnchor.constraint(equalToConstant: 10),
            labelTitle.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            labelTitle.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            labelValue.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 14),
            labelValue.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -16),
            labelUnit.leadingAnchor.constraint(equalTo: labelValue.trailingAnchor, constant: 4),
            labelUnit.lastBaselineAnchor.constraint(equalTo: labelValue.lastBaselineAnchor)
        ])
        return tile
    }

    private func vitalTile(_ title: String, value: String, unit: String, accent: UIColor) -> UIView {
        let tile = UIView()
        tile.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(
            to: tile,
            cornerRadius: 22,
            fill: isDark ? UIColor.black.withAlphaComponent(0.18) : UIColor.white.withAlphaComponent(0.56),
            borderColor: glassStroke
        )

        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = accent
        dot.layer.cornerRadius = 4
        let titleLabel = label(title, size: 17, weight: .black, color: secondaryTextColor)
        let valueLabel = label(value, size: 17, weight: .black, color: textColor)
        let unitLabel = label(unit, size: 12, weight: .black, color: accent)

        tile.addSubview(dot)
        tile.addSubview(titleLabel)
        tile.addSubview(valueLabel)
        tile.addSubview(unitLabel)

        NSLayoutConstraint.activate([
            dot.topAnchor.constraint(equalTo: tile.topAnchor, constant: 12),
            dot.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 12),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: tile.trailingAnchor, constant: -12),
            titleLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            valueLabel.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 12),
            valueLabel.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -12),
            unitLabel.leadingAnchor.constraint(equalTo: valueLabel.trailingAnchor, constant: 4),
            unitLabel.trailingAnchor.constraint(lessThanOrEqualTo: tile.trailingAnchor, constant: -10),
            unitLabel.lastBaselineAnchor.constraint(equalTo: valueLabel.lastBaselineAnchor),
            tile.heightAnchor.constraint(equalToConstant: 62)
        ])
        return tile
    }

    private func workerRow(status: String, name: String, hr: String, spo2: String, color: UIColor) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(
            to: row,
            cornerRadius: 24,
            fill: isDark ? UIColor.black.withAlphaComponent(0.18) : UIColor.white.withAlphaComponent(0.56),
            borderColor: glassStroke
        )

        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = color
        dot.layer.cornerRadius = 5
        let nameLabel = label(name, size: 15, weight: .black, color: textColor)
        let metrics = label("\(hr) · \(spo2)", size: 13, weight: .bold, color: secondaryTextColor)
        let statusLabel = label(status, size: 12, weight: .black, color: color)

        row.addSubview(dot)
        row.addSubview(nameLabel)
        row.addSubview(metrics)
        row.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            dot.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 10),
            dot.heightAnchor.constraint(equalToConstant: 10),
            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 10),
            nameLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            statusLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            metrics.trailingAnchor.constraint(equalTo: statusLabel.trailingAnchor),
            metrics.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 3)
        ])
        return row
    }

    private func cameraRow(name: String, meta: String, state: String, color: UIColor) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(
            to: row,
            cornerRadius: 24,
            fill: isDark ? UIColor.black.withAlphaComponent(0.18) : UIColor.white.withAlphaComponent(0.56),
            borderColor: glassStroke
        )

        let preview = UIView()
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.backgroundColor = isDark ? UIColor.black.withAlphaComponent(0.44) : UIColor(red: 0.91, green: 0.94, blue: 0.96, alpha: 0.78)
        preview.layer.cornerRadius = 15
        preview.layer.cornerCurve = .continuous
        preview.layer.borderColor = glassStroke.cgColor
        preview.layer.borderWidth = 1

        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = color
        dot.layer.cornerRadius = 4
        preview.addSubview(dot)

        let nameLabel = label(name, size: 14, weight: .black, color: textColor)
        let metaLabel = label(meta, size: 11, weight: .semibold, color: secondaryTextColor)
        let statusLabel = label(state, size: 12, weight: .black, color: color)

        row.addSubview(preview)
        row.addSubview(nameLabel)
        row.addSubview(metaLabel)
        row.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
            preview.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            preview.widthAnchor.constraint(equalToConstant: 66),
            preview.heightAnchor.constraint(equalToConstant: 38),
            dot.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 9),
            dot.topAnchor.constraint(equalTo: preview.topAnchor, constant: 9),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            nameLabel.leadingAnchor.constraint(equalTo: preview.trailingAnchor, constant: 12),
            nameLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            metaLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusLabel.leadingAnchor, constant: -12),
            metaLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 4),
            statusLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            statusLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func panelView(height: CGFloat, color: UIColor? = nil) -> UIView {
        let panel = UIView()
        panel.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(
            to: panel,
            cornerRadius: 28,
            fill: color ?? glassFill,
            borderColor: glassStroke
        )
        NSLayoutConstraint.activate([
            panel.heightAnchor.constraint(equalToConstant: height)
        ])
        return panel
    }

    private func applyGlass(to view: UIView, cornerRadius: CGFloat, fill: UIColor, borderColor: UIColor) {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: isDark ? .systemThinMaterialDark : .systemThinMaterialLight))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.isUserInteractionEnabled = false
        blur.layer.cornerRadius = cornerRadius
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        view.insertSubview(blur, at: 0)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: view.topAnchor),
            blur.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            blur.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        view.backgroundColor = fill
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.borderColor = borderColor.cgColor
        view.layer.borderWidth = 1.2
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = isDark ? 0.18 : 0.08
        view.layer.shadowRadius = 18
        view.layer.shadowOffset = CGSize(width: 0, height: 8)
        view.clipsToBounds = true
    }

    private func label(_ text: String, size: CGFloat, weight: UIFont.Weight, color: UIColor) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = text
        label.textColor = color
        label.font = UIFont.systemFont(ofSize: size, weight: weight)
        label.adjustsFontForContentSizeCategory = false
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    @objc private func openSettings() {
        let settings = PreviewSettingsViewController()
        settings.overrideUserInterfaceStyle = savedThemeMode.interfaceStyle
        settings.onSave = { [weak self] in
            self?.applySavedTheme()
            self?.buildInterface()
        }
        settings.onThemeChange = { [weak self] in
            self?.applySavedTheme()
            self?.buildInterface()
        }
        settings.onLayoutChange = { [weak self] in
            self?.buildInterface()
        }
        let nav = UINavigationController(rootViewController: settings)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    @objc private func openScanMenu() {
        guard loggedInID != nil else {
            presentStatus("문서/사진 스캔", message: "로그인 후 이용할 수 있습니다.")
            return
        }
        guard presentedViewController == nil else {
            return
        }

        let menu = UIAlertController(
            title: "빠른 실행",
            message: "원하는 기능을 선택해 주세요.",
            preferredStyle: .actionSheet
        )
        menu.addAction(UIAlertAction(title: "OCR 스캔 및 PDF 파일로 저장", style: .default, handler: { [weak self] _ in
            self?.openPdfSaveMenu()
        }))
        menu.addAction(UIAlertAction(title: "카메라 실행 및 촬영 후 저장(사진 및 비디오)", style: .default, handler: { [weak self] _ in
            self?.openMediaCaptureMenu()
        }))
        let nfcTitle = isNFCFeatureEnabled ? "NFC 스티커 스캔 및 링크 열기" : "NFC 스티커 스캔(권한 준비 후 사용)"
        menu.addAction(UIAlertAction(title: nfcTitle, style: .default, handler: { [weak self] _ in
            self?.startNFCStickerScan()
        }))
        menu.addAction(UIAlertAction(title: "취소", style: .cancel))
        if let pop = menu.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: 38, y: 38, width: 1, height: 1)
        }
        present(menu, animated: true)
    }

    private func startNFCStickerScan() {
        presentStatus(
            "NFC 기능 비활성 상태",
            message: "현재 빌드는 iPhone 설치와 TestFlight 배포를 위해 NFC Tag Reading 권한 없이 구성되어 있습니다."
        )
    }

    private func openPdfSaveMenu() {
        guard !isUploadBusy else {
            presentStatus("문서/사진 스캔", message: "현재 처리 중입니다. 잠시 후 다시 시도해 주세요.")
            return
        }

        let menu = UIAlertController(title: "문서 스캔", message: "문서를 OCR 후 PDF로 변환해 저장합니다.", preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: "PDF 파일로 저장", style: .default, handler: { [weak self] _ in
            self?.startDocumentScan()
        }))
        menu.addAction(UIAlertAction(title: "취소", style: .cancel))
        if let pop = menu.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: 38, y: 38, width: 1, height: 1)
        }
        present(menu, animated: true)
    }

    private func openMediaCaptureMenu() {
        guard !isUploadBusy else {
            presentStatus("문서/사진 스캔", message: "현재 처리 중입니다. 잠시 후 다시 시도해 주세요.")
            return
        }

        let menu = UIAlertController(title: "카메라 실행", message: "사진/비디오 촬영 후 파일 앱 또는 저장 갤러리에 저장합니다.", preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: "사진 촬영 후 저장", style: .default, handler: { [weak self] _ in
            self?.startMediaCapture(mode: .mediaPhoto)
        }))
        menu.addAction(UIAlertAction(title: "비디오 촬영 후 저장", style: .default, handler: { [weak self] _ in
            self?.startMediaCapture(mode: .mediaVideo)
        }))
        menu.addAction(UIAlertAction(title: "취소", style: .cancel))
        if let pop = menu.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: 38, y: 38, width: 1, height: 1)
        }
        present(menu, animated: true)
    }

    private func handleScannedImages(_ images: [UIImage], mode: ScanMode) {
        guard !isUploadBusy else {
            presentStatus("문서/사진 스캔", message: "현재 처리 중입니다. 완료 후 다시 시도해 주세요.")
            return
        }
        guard !images.isEmpty else {
            presentStatus("문서/사진 스캔", message: "캡처된 이미지가 없습니다.")
            pendingScanMode = .none
            return
        }

        isUploadBusy = true
        pendingScanMode = mode
        let scanMode = pendingScanMode
        let scanModeTitle = scanMode.scanType == "document" ? "문서 스캔" : "증빙 사진"
        presentStatus("문서/사진 스캔", message: "\(scanModeTitle) 촬영 완료. OCR 분석 후 PDF로 저장합니다.")

        Task { [weak self] in
            guard let self else { return }

            var uploadedPdfURL: URL?

            do {
                try Task.checkCancellation()
                let ocrText = extractOCRText(from: images)
                let pdfURL = try makePdfFromImages(images, fileTag: scanMode.scanType)
                _ = ocrText
                uploadedPdfURL = pdfURL
            } catch {
                if Task.isCancelled {
                    await MainActor.run {
                        self.isUploadBusy = false
                        self.pendingScanMode = .none
                    }
                    if let pdfURL = uploadedPdfURL {
                        try? FileManager.default.removeItem(at: pdfURL)
                    }
                    return
                }
                await MainActor.run {
                    self.presentStatus("문서 스캔", message: "문서 PDF 생성 실패: \(error.localizedDescription)")
                    self.isUploadBusy = false
                    self.pendingScanMode = .none
                }
                return
            }

            await MainActor.run {
                self.isUploadBusy = false
                self.pendingScanMode = .none
                if let pdfURL = uploadedPdfURL {
                    self.exportFileViaPicker(pdfURL, title: "PDF 파일 저장")
                    try? FileManager.default.removeItem(at: pdfURL)
                }
            }
        }
    }

    private func handlePhotoCapture(_ image: UIImage) {
        guard !isUploadBusy else {
            presentStatus("사진 촬영", message: "현재 처리 중입니다. 잠시 후 다시 시도해 주세요.")
            return
        }
        isUploadBusy = true
        pendingScanMode = .mediaPhoto

        Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let watermarkedImage = await self.makeWatermarkedPhoto(from: image)
                guard let data = watermarkedImage.jpegData(compressionQuality: 1.0) else {
                    throw NSError(domain: "VitAlGuard", code: -1, userInfo: [NSLocalizedDescriptionKey: "이미지 인코딩에 실패했습니다."])
                }
                let fileName = "vitalguard_photo_\(Int(Date().timeIntervalSince1970)).jpg"
                let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
                try data.write(to: fileURL, options: .atomic)
                UIImageWriteToSavedPhotosAlbum(watermarkedImage, nil, nil, nil)

                try? FileManager.default.removeItem(at: fileURL)
                await MainActor.run {
                    self.isUploadBusy = false
                    self.pendingScanMode = .none
                    self.presentStatus("사진 촬영", message: "사진이 사진 앱에 저장되었습니다.")
                }
            } catch {
                if Task.isCancelled {
                    await MainActor.run {
                        self.isUploadBusy = false
                        self.pendingScanMode = .none
                    }
                    return
                }
                await MainActor.run {
                    self.isUploadBusy = false
                    self.pendingScanMode = .none
                    self.presentStatus("사진 촬영", message: "사진 저장 실패: \(error.localizedDescription)")
                }
            }
        }
    }

    private func handleVideoCapture(_ videoURL: URL) {
        guard !isUploadBusy else {
            presentStatus("비디오 촬영", message: "현재 처리 중입니다. 잠시 후 다시 시도해 주세요.")
            return
        }
        isUploadBusy = true
        pendingScanMode = .mediaVideo

        Task { [weak self] in
            guard let self else { return }
            let outputURL = await self.makeWatermarkedVideo(from: videoURL)
            if Task.isCancelled {
                await MainActor.run {
                    self.isUploadBusy = false
                    self.pendingScanMode = .none
                }
                return
            }
            let finalVideoURL = outputURL ?? videoURL

            do {
                try await self.saveVideoToPhotoLibrary(finalVideoURL)
                await MainActor.run {
                    self.isUploadBusy = false
                    self.pendingScanMode = .none
                    self.presentStatus("동영상 촬영", message: "동영상이 사진 앱에 저장되었습니다.")
                }
            } catch {
                await MainActor.run {
                    self.isUploadBusy = false
                    self.pendingScanMode = .none
                    self.presentStatus("동영상 촬영", message: "동영상 저장 실패: \(error.localizedDescription)")
                }
            }

            if let outputURL, outputURL != videoURL {
                try? FileManager.default.removeItem(at: outputURL)
            }
            try? FileManager.default.removeItem(at: videoURL)
        }
    }

    private func saveVideoToPhotoLibrary(_ sourceURL: URL) async throws {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw NSError(domain: "VitAlGuard", code: -1, userInfo: [NSLocalizedDescriptionKey: "저장할 동영상 파일이 없습니다."])
        }

        try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: sourceURL)
            }) { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? NSError(
                        domain: "VitAlGuard",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "사진 앱 저장 실패"]
                    ))
                }
            }
        }
    }

    private func requestLocationPermissionForWatermark() {
        guard CLLocationManager.locationServicesEnabled() else { return }
        switch watermarkAuthorizationStatus() {
        case .notDetermined:
            if #available(iOS 14.0, *) {
                watermarkLocationManager.requestAlwaysAuthorization()
            } else {
                watermarkLocationManager.requestWhenInUseAuthorization()
            }
        case .authorizedWhenInUse, .authorizedAlways:
            if watermarkLocationManager.location == nil {
                watermarkLocationManager.startUpdatingLocation()
            } else {
                lastKnownWatermarkLocation = watermarkLocationManager.location
            }
        case .restricted, .denied:
            break
        @unknown default:
            break
        }
    }

    private func watermarkAuthorizationStatus() -> CLAuthorizationStatus {
        if #available(iOS 14.0, *) {
            return watermarkLocationManager.authorizationStatus
        }
        return CLLocationManager.locationServicesEnabled() ? .notDetermined : .restricted
    }

    private func currentWatermarkText() async -> String {
        let currentDate = Date()
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "ko_KR")
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        let defaults = UserDefaults.standard
        let showDate = defaults.object(forKey: PreviewSettingsKey.watermarkShowDate) as? Bool ?? true
        let showAddress = defaults.object(forKey: PreviewSettingsKey.watermarkShowAddress) as? Bool ?? true
        let showCoordinate = defaults.object(forKey: PreviewSettingsKey.watermarkShowCoordinate) as? Bool ?? true

        var address = "도로명주소: 위치 미확인"
        var coordinateText = "위치 미확인"
        if let location = lastKnownWatermarkLocation, (showAddress || showCoordinate) {
            let lat = String(format: "%.6f", location.coordinate.latitude)
            let lon = String(format: "%.6f", location.coordinate.longitude)
            coordinateText = "위도/경도: \(lat), \(lon)"
            if let cached = cachedWatermarkAddress {
                address = "도로명주소: \(cached)"
            } else {
                address = "도로명주소: \(await reverseGeocodeAddress(for: location))"
            }
        }

        let deviceInfo = "기기: \(UIDevice.current.name) / \(UIDevice.current.model) / \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        var lines: [String] = []
        if showDate {
            lines.append("[\(dateFormatter.string(from: currentDate))]")
        }
        if showAddress {
            lines.append(address)
        }
        if showCoordinate {
            lines.append(coordinateText)
        }
        lines.append(deviceInfo)

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func watermarkBackgroundColor() -> UIColor {
        let defaults = UserDefaults.standard
        let raw = defaults.string(forKey: PreviewSettingsKey.watermarkBackgroundColor) ?? WatermarkBackgroundColorPreset.black.rawValue
        return WatermarkBackgroundColorPreset.from(raw: raw).color
    }

    private func watermarkBackgroundAlpha() -> CGFloat {
        let value = UserDefaults.standard.object(forKey: PreviewSettingsKey.watermarkBackgroundAlpha) as? Double ?? 0.5
        return CGFloat(min(1, max(0, value)))
    }

    private func watermarkTextColor() -> UIColor {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.watermarkTextColor) ?? WatermarkTextColorPreset.white.rawValue
        if raw == "custom" {
            let savedHex = UserDefaults.standard.string(forKey: PreviewSettingsKey.watermarkTextColorCustom)
            return Self.decodeColor(fromHex: savedHex) ?? .systemRed
        }
        return WatermarkTextColorPreset.from(raw: raw).color
    }


    private static func decodeColor(fromHex hex: String?) -> UIColor? {
        guard let value = hex else { return nil }
        var cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard (cleaned.count == 6 || cleaned.count == 8), let num = Int64(cleaned, radix: 16) else {
            return nil
        }
        let r = CGFloat((num >> 16) & 0xFF) / 255
        let g = CGFloat((num >> 8) & 0xFF) / 255
        let b = CGFloat(num & 0xFF) / 255
        let a: CGFloat = cleaned.count == 8 ? CGFloat((num >> 24) & 0xFF) / 255 : 1
        return UIColor(red: r, green: g, blue: b, alpha: a)
    }

    private func watermarkFontScale() -> CGFloat {
        let value = UserDefaults.standard.object(forKey: PreviewSettingsKey.watermarkFontScale) as? Double ?? 1.0
        return CGFloat(min(2.0, max(0.6, value)))
    }

    private func watermarkPosition() -> WatermarkPosition {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.watermarkPosition) ?? WatermarkPosition.bottom.rawValue
        return WatermarkPosition(rawValue: raw) ?? .bottom
    }

    private func watermarkOverlayY(contentHeight: CGFloat, footerHeight: CGFloat) -> CGFloat {
        let position = watermarkPosition()
        switch position {
        case .top:
            return 0
        case .center:
            return max(0, (contentHeight - footerHeight) / 2)
        case .bottom:
            return max(0, contentHeight - footerHeight)
        }
    }

    private func dedupeConsecutiveTokens(_ values: [String]) -> [String] {
        var result: [String] = []
        for raw in values {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            if let last = result.last, last == token {
                continue
            }
            result.append(token)
        }
        return result
    }

    private func reverseGeocodeAddress(for location: CLLocation) async -> String {
        let cacheCheck: String? = watermarkCacheQueue.sync {
            guard let cached = cachedWatermarkAddress, let coordinate = cachedWatermarkCoordinate else {
                return nil
            }
            let cachedLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            return cachedLocation.distance(from: location) <= 120 ? cached : nil
        }
        if let cached = cacheCheck {
            return cached
        }
        return await withCheckedContinuation { continuation in
            watermarkGeocoder.cancelGeocode()
            watermarkGeocoder.reverseGeocodeLocation(location) { placemarks, error in
                if let error {
                    print("reverse geocode failed: \(error.localizedDescription)")
                }
                if let place = placemarks?.first {
                    var parts: [String] = []
                    if let country = place.country, !country.isEmpty { parts.append(country) }
                    if let administrativeArea = place.administrativeArea, !administrativeArea.isEmpty { parts.append(administrativeArea) }
                    if let locality = place.locality, !locality.isEmpty { parts.append(locality) }
                    if let subLocality = place.subLocality, !subLocality.isEmpty { parts.append(subLocality) }

                    var roadParts: [String] = []
                    if let thoroughfare = place.thoroughfare, !thoroughfare.isEmpty { roadParts.append(thoroughfare) }
                    if let subThoroughfare = place.subThoroughfare, !subThoroughfare.isEmpty {
                        roadParts.append("\(subThoroughfare)번지")
                    }
                    if let name = place.name, !name.isEmpty, place.name != roadParts.joined(separator: "") {
                        roadParts.append(name)
                    }
                    let roadAddress = self.dedupeConsecutiveTokens(roadParts).filter { !$0.isEmpty }.joined(separator: " ")
                    if !roadAddress.isEmpty {
                        parts.append(roadAddress)
                    }

                    let resolved = self.dedupeConsecutiveTokens(parts).filter { !$0.isEmpty }.joined(separator: " ")
                    if !resolved.isEmpty {
                        let text = resolved
                        self.watermarkCacheQueue.sync {
                            self.cachedWatermarkAddress = text
                            self.cachedWatermarkCoordinate = location.coordinate
                        }
                        continuation.resume(returning: text)
                        return
                    }
                }
                continuation.resume(returning: "주소 미확인")
            }
        }
    }

    private func makeWatermarkedPhoto(from source: UIImage) async -> UIImage {
        let normalizedSource = normalizedImage(source)
        let watermarkText = await currentWatermarkText()
        let trimmedWatermark = watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedWatermark.isEmpty {
            return normalizedSource
        }

        let size = normalizedSource.size
        let scale = max(1.0, normalizedSource.scale)
        let horizontalPadding = max(12, min(size.width, size.height) * 0.02)
        let availableWidth = size.width - (horizontalPadding * 2)
        let footerMaxHeight = min(320, max(64, size.height * 0.36))
        let textColor = watermarkTextColor()
        let text = trimmedWatermark
        let fontScale = watermarkFontScale()
        let baseFont = max(16.0, min(40.0, min(size.width, size.height) * 0.03))
        let fontSize = adjustedWatermarkFontSize(
            for: text,
            width: availableWidth,
            maxHeight: footerMaxHeight - 14,
            minFontSize: max(10, 12 * fontScale),
            maxFontSize: baseFont * fontScale
        )
        let textHeight = measuredWatermarkHeight(
            for: text,
            width: availableWidth,
            fontSize: fontSize
        )
        let footerHeight = min(footerMaxHeight, max(64, ceil(textHeight + 14)))
        let footerY = watermarkOverlayY(contentHeight: size.height, footerHeight: footerHeight)

        UIGraphicsBeginImageContextWithOptions(size, true, scale)
        defer { UIGraphicsEndImageContext() }
        normalizedSource.draw(in: CGRect(origin: .zero, size: size))

        let context = UIGraphicsGetCurrentContext()

        let textWidth = availableWidth
        let textRect = CGRect(
            x: horizontalPadding,
            y: footerY,
            width: textWidth,
            height: footerHeight
        )
        let bgRect = CGRect(x: 0, y: footerY, width: size.width, height: footerHeight)
        context?.setFillColor(watermarkBackgroundColor().withAlphaComponent(watermarkBackgroundAlpha()).cgColor)
        context?.fill(bgRect)

        text.draw(
            with: textRect.insetBy(dx: 8, dy: 8),
            options: [.usesLineFragmentOrigin],
            attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .medium),
                .foregroundColor: textColor,
                .paragraphStyle: paragraphStyle(fontSize: fontSize)
            ],
            context: nil
        )

        guard let result = UIGraphicsGetImageFromCurrentImageContext() else {
            return normalizedSource
        }
        return result
    }

    private func normalizedImage(_ source: UIImage) -> UIImage {
        if source.imageOrientation == .up {
            return source
        }
        UIGraphicsBeginImageContextWithOptions(source.size, false, source.scale)
        defer { UIGraphicsEndImageContext() }
        source.draw(in: CGRect(origin: .zero, size: source.size))
        return UIGraphicsGetImageFromCurrentImageContext() ?? source
    }

    private func paragraphStyle(fontSize: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        style.minimumLineHeight = floor(fontSize + 2)
        style.maximumLineHeight = floor(fontSize + 5)
        style.lineHeightMultiple = 1.04
        style.lineBreakMode = .byWordWrapping
        return style
    }

    private func watermarkAttributes(fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        return [
            .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraphStyle(fontSize: fontSize),
            .strokeWidth: -2.0,
            .strokeColor: UIColor.black
        ]
    }

    private func measuredWatermarkHeight(for text: String, width: CGFloat, fontSize: CGFloat) -> CGFloat {
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: max(width - 16, 80), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: watermarkAttributes(fontSize: fontSize),
            context: nil
        ).height
        return ceil(max(measured, fontSize + 4))
    }

    private func adjustedWatermarkFontSize(
        for text: String,
        width: CGFloat,
        maxHeight: CGFloat,
        minFontSize: CGFloat,
        maxFontSize: CGFloat
    ) -> CGFloat {
        var fontSize = maxFontSize
        while fontSize > minFontSize {
            if measuredWatermarkHeight(for: text, width: width, fontSize: fontSize) + 14 <= maxHeight {
                break
            }
            fontSize -= 1
        }
        return fontSize
    }

    private func makeWatermarkedVideo(from sourceURL: URL) async -> URL? {
        let watermarkText = await currentWatermarkText()
        let trimmedWatermark = watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedWatermark.isEmpty {
            return sourceURL
        }

        let asset = AVAsset(url: sourceURL)
        guard let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first else {
            return sourceURL
        }
        guard let duration = try? await asset.load(.duration) else {
            return sourceURL
        }
        let transform: CGAffineTransform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
        guard let naturalSize = try? await videoTrack.load(.naturalSize) else {
            return sourceURL
        }

        let composition = AVMutableComposition()
        guard let compositionTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            return sourceURL
        }
        do {
            let range = CMTimeRange(start: .zero, duration: duration)
            try compositionTrack.insertTimeRange(range, of: videoTrack, at: .zero)
        } catch {
            print("video compose insert failed: \(error.localizedDescription)")
            return sourceURL
        }

        let audioTracks = try? await asset.loadTracks(withMediaType: .audio)
        if let audioTrack = audioTracks?.first,
           let compositionAudioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            do {
                try compositionAudioTrack.insertTimeRange(
                    CMTimeRange(start: .zero, duration: duration),
                    of: audioTrack,
                    at: .zero
                )
            } catch {
                print("video audio insert failed: \(error.localizedDescription)")
            }
        }

        var renderSize = naturalSize.applying(transform)
        renderSize = CGSize(width: abs(renderSize.width), height: abs(renderSize.height))
        if renderSize.width == 0 || renderSize.height == 0 {
            renderSize = CGSize(width: abs(naturalSize.width), height: abs(naturalSize.height))
        }

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionTrack)
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]

        let videoComp = AVMutableVideoComposition()
        videoComp.instructions = [instruction]
        videoComp.renderSize = renderSize
        videoComp.frameDuration = CMTime(value: 1, timescale: 30)

        let videoLayer = CALayer()
        videoLayer.frame = CGRect(x: 0, y: 0, width: renderSize.width, height: renderSize.height)
        let backgroundLayer = CALayer()
        let footerMaxHeight = min(renderSize.height * 0.36, 340)
        let footerTextWidth = renderSize.width - 16
        let watermarkScale = watermarkFontScale()
        let footerFont = adjustedWatermarkFontSize(
            for: trimmedWatermark,
            width: footerTextWidth,
            maxHeight: footerMaxHeight - 14,
            minFontSize: max(10, 12 * watermarkScale),
            maxFontSize: max(14, min(28, renderSize.width / 34) * watermarkScale)
        )
        let footerMeasuredHeight = measuredWatermarkHeight(
            for: trimmedWatermark,
            width: footerTextWidth,
            fontSize: footerFont
        )
        let footerHeight = min(footerMaxHeight, max(56, ceil(footerMeasuredHeight + 14)))
        let footerY = watermarkOverlayY(contentHeight: renderSize.height, footerHeight: footerHeight)
        backgroundLayer.frame = CGRect(
            x: 0,
            y: footerY,
            width: renderSize.width,
            height: footerHeight
        )
        backgroundLayer.backgroundColor = watermarkBackgroundColor().withAlphaComponent(watermarkBackgroundAlpha()).cgColor

        let textLayer = CATextLayer()
        let watermarkStyle = NSMutableParagraphStyle()
        watermarkStyle.alignment = .left
        watermarkStyle.lineBreakMode = .byWordWrapping
        watermarkStyle.minimumLineHeight = floor(footerFont + 2)
        watermarkStyle.maximumLineHeight = floor(footerFont + 5)
        let watermarkTextColor = watermarkTextColor()
        textLayer.string = NSAttributedString(
            string: trimmedWatermark,
            attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: footerFont, weight: .medium),
                .foregroundColor: watermarkTextColor,
                .paragraphStyle: watermarkStyle
            ]
        )
        textLayer.foregroundColor = watermarkTextColor.cgColor
        textLayer.font = UIFont.monospacedSystemFont(ofSize: footerFont, weight: .medium)
        textLayer.fontSize = footerFont
        textLayer.alignmentMode = .left
        textLayer.truncationMode = .none
        textLayer.frame = CGRect(
            x: 8,
            y: footerY + 8,
            width: renderSize.width - 16,
            height: footerHeight - 16
        )
        textLayer.isWrapped = true
        textLayer.contentsScale = UIScreen.main.scale
        textLayer.zPosition = 2

        let overlayLayer = CALayer()
        overlayLayer.frame = CGRect(x: 0, y: 0, width: renderSize.width, height: renderSize.height)
        overlayLayer.addSublayer(videoLayer)
        overlayLayer.addSublayer(backgroundLayer)
        overlayLayer.addSublayer(textLayer)

        videoComp.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: overlayLayer)

        let outputName = "vitalguard_watermark_video_\(Int(Date().timeIntervalSince1970)).mp4"
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(outputName)
        try? FileManager.default.removeItem(at: outputURL)

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            return sourceURL
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        exporter.videoComposition = videoComp

        exporter.exportAsynchronously {
            // no-op completion handler; status is polled below.
        }

        while true {
            switch exporter.status {
            case .waiting, .exporting:
                try? await Task.sleep(for: .milliseconds(80))
                continue
            case .completed:
                return outputURL
            default:
                print("video watermark export failed: \(exporter.error?.localizedDescription ?? "unknown")")
                return sourceURL
            }
        }
    }

    private func exportFileViaPicker(_ fileURL: URL, title: String) {
        if #available(iOS 14.0, *) {
            let picker = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
            picker.shouldShowFileExtensions = true
            picker.title = title
            picker.delegate = self
            present(picker, animated: true)
            return
        }

        let sheet = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        sheet.setValue(title, forKey: "subject")
        present(sheet, animated: true)
    }

    private func extractOCRText(from images: [UIImage]) -> String {
        var perPageTexts: [String] = []
        for (index, image) in images.enumerated() {
            guard let cgImage = image.cgImage else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true

            do {
                try VNImageRequestHandler(
                    cgImage: cgImage,
                    orientation: image.cgOrientation,
                    options: [:]
                ).perform([request])

                let lines = request.results?
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n") ?? ""
                if !lines.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    perPageTexts.append("페이지 \(index + 1)\n\(lines)")
                } else {
                    perPageTexts.append("페이지 \(index + 1)\n[텍스트 미검출]")
                }
            } catch {
                perPageTexts.append("페이지 \(index + 1)\n[OCR 실패: \(error.localizedDescription)]")
            }
        }

        return perPageTexts.joined(separator: "\n\n")
    }

    private func makePdfFromImages(_ images: [UIImage], fileTag: String) throws -> URL {
        let pages = images.filter { $0.size.width > 0 && $0.size.height > 0 }
        guard !pages.isEmpty else {
            throw NSError(domain: "VitAlGuard", code: -1, userInfo: [NSLocalizedDescriptionKey: "유효한 이미지가 없습니다."])
        }

        let maxWidth = pages.map(\.size.width).max() ?? 612
        let maxHeight = pages.map(\.size.height).max() ?? 792
        let pageRect = CGRect(x: 0, y: 0, width: maxWidth, height: maxHeight)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: "VitAlGuard \(fileTag) Scan"]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)
        let data = renderer.pdfData { context in
            for image in pages {
                context.beginPage()
                let source = image.size
                let scale = min(pageRect.width / source.width, pageRect.height / source.height)
                let drawRect = CGRect(
                    x: (pageRect.width - source.width * scale) / 2,
                    y: (pageRect.height - source.height * scale) / 2,
                    width: source.width * scale,
                    height: source.height * scale
                )
                image.draw(in: drawRect)
            }
        }
        let fileName = "vitalguard_scan_\(fileTag)_\(Int(Date().timeIntervalSince1970)).pdf"
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private func startMediaCapture(mode: ScanMode) {
        guard !isUploadBusy else {
            presentStatus("문서/사진 스캔", message: "현재 처리 중입니다. 잠시 후 다시 시도해 주세요.")
            return
        }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            presentStatus("카메라 사용 불가", message: "기기에서 카메라를 사용할 수 없습니다.")
            return
        }
        requestLocationPermissionForWatermark()
        pendingScanMode = mode
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        if mode == .mediaVideo {
            if #available(iOS 14.0, *) {
                picker.mediaTypes = [UTType.movie.identifier]
            } else {
                picker.mediaTypes = ["public.movie"]
            }
            picker.videoQuality = .typeHigh
            picker.cameraCaptureMode = .video
            picker.videoMaximumDuration = 60
        } else {
            if #available(iOS 14.0, *) {
                picker.mediaTypes = [UTType.image.identifier]
            } else {
                picker.mediaTypes = ["public.image"]
            }
            picker.cameraCaptureMode = .photo
        }
        picker.allowsEditing = false
        picker.delegate = self
        picker.modalPresentationStyle = .fullScreen
        present(picker, animated: true)
    }

    private func startDocumentScan() {
        guard !isUploadBusy else {
            presentStatus("문서/사진 스캔", message: "현재 처리 중입니다. 잠시 후 다시 시도해 주세요.")
            return
        }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            presentStatus("카메라 사용 불가", message: "기기에서 카메라를 사용할 수 없습니다.")
            return
        }
        pendingScanMode = .documentOCR
        if #available(iOS 13.0, *), VNDocumentCameraViewController.isSupported {
            let scanner = VNDocumentCameraViewController()
            scanner.delegate = self
            scanner.modalPresentationStyle = .fullScreen
            present(scanner, animated: true)
            return
        }
        pendingScanMode = .documentOCR
        presentStatus("문서 스캔 미지원", message: "이 기기는 문서 카메라를 지원하지 않아 일반 카메라로 촬영합니다.")
        startMediaCapture(mode: .documentOCR)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        guard latest.horizontalAccuracy > 0 else { return }
        lastKnownWatermarkLocation = latest
        if latest.horizontalAccuracy <= 25 || locations.count >= 3 {
            manager.stopUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("location update failed: \(error.localizedDescription)")
        manager.stopUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            if manager.location == nil {
                manager.startUpdatingLocation()
            } else {
                lastKnownWatermarkLocation = manager.location
            }
        }
    }

    func locationManager(
        _ manager: CLLocationManager,
        didChangeAuthorization status: CLAuthorizationStatus
    ) {
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            if manager.location == nil {
                manager.startUpdatingLocation()
            } else {
                lastKnownWatermarkLocation = manager.location
            }
        }
    }

    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        let mediaType = info[.mediaType] as? String
        let isMovieType = if #available(iOS 14.0, *) {
            mediaType == UTType.movie.identifier
        } else {
            mediaType == "public.movie"
        }
        if isMovieType {
            picker.dismiss(animated: true) { [weak self] in
                guard let self, let url = info[.mediaURL] as? URL else { return }
                self.handleVideoCapture(url)
            }
            return
        }
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true) { [weak self] in
            guard let self, let image else { return }
            if self.pendingScanMode == .mediaPhoto {
                self.handlePhotoCapture(image)
            } else {
                self.handleScannedImages([image], mode: .documentOCR)
            }
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        pendingScanMode = .none
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
        let images: [UIImage] = (0..<scan.pageCount).compactMap { scan.imageOfPage(at: $0) }
        controller.dismiss(animated: true) { [weak self] in
            self?.handleScannedImages(images, mode: .documentOCR)
        }
    }

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        controller.dismiss(animated: true)
        pendingScanMode = .none
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
        controller.dismiss(animated: true)
        pendingScanMode = .none
        presentStatus("문서 스캔", message: "문서 스캔 실패: \(error.localizedDescription)")
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        controller.dismiss(animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        controller.dismiss(animated: true)
    }

    @objc private func openNaverWeather() {
        let browser = SFSafariViewController(url: naverWeatherURL)
        present(browser, animated: true)
    }

    @objc private func openSignup() {
        guard let url = URL(string: VitalGuardLinks.safetyMonitor) else {
            presentStatus("회원가입", message: "웹 주소를 열 수 없습니다.")
            return
        }
        let browser = SFSafariViewController(url: url)
        present(browser, animated: true)
    }

    @objc private func loginWithID() {
        view.endEditing(true)
        let id = (loginField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mode = modeForLoginID(id) else {
            presentStatus("로그인 실패", message: "관리자 ID 또는 근로자 ID 형식으로 입력해 주세요.")
            return
        }
        UserDefaults.standard.set(id, forKey: PreviewSettingsKey.loggedInId)
        UserDefaults.standard.set(mode.rawValue, forKey: PreviewSettingsKey.appMode)
        VitAlGuardSharedStorage.saveAppMode(mode)
        if mode == .worker {
            UserDefaults.standard.set(id, forKey: PreviewSettingsKey.employeeId)
        }
        PhoneWatchBridge.shared.publish(loginId: id, mode: mode, syncInterval: Double(syncIntervalSeconds))
        refreshLiveActivity(loginId: id, mode: mode)
        loginField.resignFirstResponder()
        buildInterface()
    }

    @objc private func setupPasskeyForLoginID() {
        view.endEditing(true)
        let id = (loginField.text ?? loggedInID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            presentStatus("패스키 설정", message: "먼저 관리자 ID 또는 근로자 ID를 입력해 주세요.")
            return
        }
        guard let relyingParty = passkeyRelyingPartyIdentifier() else {
            presentStatus(
                "패스키 서버 필요",
                message: "패스키는 Apple 암호 앱과 연결된 도메인(webcredentials) 및 서버 챌린지 검증이 필요합니다. 대시보드/서명 서버 도메인을 설정한 뒤 다시 시도해 주세요."
            )
            return
        }
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: relyingParty)
        let challenge = Data(UUID().uuidString.utf8)
        let request = provider.createCredentialRegistrationRequest(
            challenge: challenge,
            name: id,
            userID: Data(id.utf8)
        )
        request.displayName = id
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }

    private func passkeyRelyingPartyIdentifier() -> String? {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.endpoint)
        let normalized = DashboardSyncService.shared.normalizedEndpoint(from: raw)
        guard normalized != VitAlGuardDashboardShared.appAPI,
              let host = URL(string: normalized)?.host,
              !host.isEmpty
        else { return nil }
        return host
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        if let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration {
            let id = credential.credentialID.base64EncodedString()
            UserDefaults.standard.set(id, forKey: "preview.passkeyCredentialId")
            presentStatus("패스키 생성됨", message: "이 기기에서 VitAlGuard 로그인용 패스키가 생성되었습니다. 실제 서비스에서는 서버에 공개키를 등록해 다음 로그인부터 패스키 검증을 사용합니다.")
        } else {
            presentStatus("Apple 암호", message: "Apple 암호/패스키 작업이 완료되었습니다.")
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        presentStatus("패스키 설정 실패", message: error.localizedDescription)
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        view.window ?? ASPresentationAnchor()
    }

    private func modeForLoginID(_ id: String) -> AppMode? {
        let lowered = id.lowercased()
        if lowered.hasPrefix("admin") || lowered.hasPrefix("adm") || id.contains("관리자") || lowered.hasPrefix("manager") {
            return .admin
        }
        if lowered.hasPrefix("worker") || lowered.hasPrefix("wkr") || lowered.hasPrefix("emp") || id.contains("근로자") {
            return .worker
        }
        return nil
    }

    @objc private func logoutSession() {
        UserDefaults.standard.removeObject(forKey: PreviewSettingsKey.loggedInId)
        VitAlGuardSharedStorage.saveAppMode(.worker)
        PhoneWatchBridge.shared.publish(loginId: "", mode: .worker, syncInterval: Double(syncIntervalSeconds))
        if #available(iOS 16.2, *) {
            VitAlGuardLiveActivityManager.shared.end()
        }
        loginField.text = ""
        buildInterface()
    }

    @objc private func manualWatchSync() {
        PhoneWatchBridge.shared.publishCurrentSession()
        PhoneWatchBridge.shared.requestWatchManualSync()
        refreshLiveActivity()
        buildInterface()
        presentStatus(
            "Watch 업데이트 요청",
            message: "Apple Watch 실측 snapshot을 요청했습니다. 수신되지 않은 센서는 --로 표시됩니다."
        )
    }

    @objc private func handleWatchVitalsUpdated() {
        refreshLiveActivity()
        buildInterface()
    }

    @objc private func showWatchLoginApprovalMessage() {
        PhoneWatchBridge.shared.publishCurrentSession()
        presentStatus("로그인 연동", message: "AppleWatch용 앱에서 로그인합니다.")
    }

    @objc private func keyboardWillChangeFrame(_ note: Notification) {
        guard let scroll = rootScrollView,
              let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return }
        let keyboardFrame = view.convert(endFrame, from: nil)
        let overlap = max(0, view.bounds.maxY - keyboardFrame.minY)
        keyboardOverlap = overlap
        let bottomInset = overlap + 220
        scroll.contentInset.bottom = bottomInset
        scroll.verticalScrollIndicatorInsets.bottom = bottomInset
        if loginField.isFirstResponder {
            scrollLoginPanelAboveKeyboard(animated: true)
        }
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        guard let scroll = rootScrollView else { return }
        keyboardOverlap = 0
        scroll.contentInset.bottom = 0
        scroll.verticalScrollIndicatorInsets.bottom = 0
    }

    @objc private func loginFieldDidBeginEditing() {
        scrollLoginPanelAboveKeyboard(animated: true)
    }

    private func scrollLoginPanelAboveKeyboard(animated: Bool) {
        guard let scroll = rootScrollView, let panel = loginPanelView else { return }
        view.layoutIfNeeded()
        let panelFrame = panel.convert(panel.bounds, to: scroll)
        let visibleHeight = max(1, scroll.bounds.height - keyboardOverlap)
        let targetY = max(
            -scroll.adjustedContentInset.top,
            panelFrame.maxY - visibleHeight + 42
        )
        scroll.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
    }

    @objc private func setAdminMode() {
        UserDefaults.standard.set(AppMode.admin.rawValue, forKey: PreviewSettingsKey.appMode)
        VitAlGuardSharedStorage.saveAppMode(.admin)
        PhoneWatchBridge.shared.publishCurrentSession()
        buildInterface()
    }

    @objc private func setWorkerMode() {
        UserDefaults.standard.set(AppMode.worker.rawValue, forKey: PreviewSettingsKey.appMode)
        VitAlGuardSharedStorage.saveAppMode(.worker)
        PhoneWatchBridge.shared.publishCurrentSession()
        buildInterface()
    }

    @objc private func showSOS() {
        presentStatus("SOS", message: "iPhone 미리보기에서는 DB 저장을 만들지 않습니다. 실제 SOS 저장은 Apple Watch 실측 전송 경로를 사용합니다.")
    }

    @objc private func startDashboardCollection() {
        let configuredEndpoint = DashboardSyncService.shared.normalizedEndpoint(from: UserDefaults.standard.string(forKey: PreviewSettingsKey.endpoint))
        UserDefaults.standard.set(configuredEndpoint, forKey: PreviewSettingsKey.endpoint)
        UserDefaults.standard.set(true, forKey: PreviewSettingsKey.autoCollection)
        DashboardSyncService.shared.checkReceiverConnection(reason: "manual_connection_check") { [weak self] ok, message in
            self?.buildInterface()
            self?.presentStatus(ok ? "대시보드 연동" : "대시보드 연동 실패", message: message)
        }
    }

    @objc private func showFallDemo() {
        presentStatus("낙상 시연", message: "iPhone 미리보기에서는 낙상 샘플을 저장하지 않습니다. 실제 낙상 저장은 Apple Watch 감지 데이터로 전송됩니다.")
    }

    @objc private func showCall() {
        presentStatus("관리자 호출", message: "현재 위치와 Watch 데이터를 포함해 관리자 모드로 호출했습니다.")
    }

    @objc private func showShare() {
        presentStatus("위치 공유", message: "작업자 위치와 근처 CCTV 링크를 웹 대시보드와 동기화했습니다.")
    }

    @objc private func showAppleHealthWalletInfo() {
        presentStatus(
            "Apple Health / Wallet",
            message: "HealthKit 실측 데이터는 Watch 연동으로 사용합니다. Apple의 Add to Apple Wallet and Health 공식 배지는 SMART Health Cards 또는 EU Digital COVID Certificate 같은 검증 가능한 건강 기록 기능에만 노출합니다."
        )
    }

    @objc private func openWalletIdentityEditor() {
        let editor = WalletIdentityViewController(appMode: currentMode)
        editor.overrideUserInterfaceStyle = savedThemeMode.interfaceStyle
        let nav = UINavigationController(rootViewController: editor)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func presentStatus(_ title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "확인", style: .default))
        present(alert, animated: true)
    }

    private func startDashboardAutoSyncIfNeeded(force: Bool = false) {
        stopDashboardAutoSync()
    }

    private func stopDashboardAutoSync() {
        dashboardSyncTimer?.invalidate()
        dashboardSyncTimer = nil
    }

    private func refreshLiveActivity(loginId: String? = nil, mode: AppMode? = nil) {
        guard #available(iOS 16.2, *) else { return }
        VitAlGuardLiveActivityManager.shared.refresh(
            loginId: loginId ?? loggedInID ?? "",
            mode: mode ?? currentMode
        )
    }

    private func logoImageView() -> UIView {
        logoBox(size: 46, cornerRadius: 14, bleed: 5)
    }

    private func logoImageButton() -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = .clear
        button.isUserInteractionEnabled = true
        button.contentHorizontalAlignment = .fill
        button.contentVerticalAlignment = .fill

        let logo = logoImageView()
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.isUserInteractionEnabled = false
        button.addSubview(logo)

        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 46),
            button.heightAnchor.constraint(equalToConstant: 46),
            logo.topAnchor.constraint(equalTo: button.topAnchor),
            logo.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            logo.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            logo.bottomAnchor.constraint(equalTo: button.bottomAnchor)
        ])
        return button
    }

    private func logoBox(size: CGFloat, cornerRadius: CGFloat, bleed: CGFloat) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: container, cornerRadius: cornerRadius, fill: isDark ? glassDark : glassLight, borderColor: glassStroke)

        let name = isDark ? "vitalguard-logo-dark" : "vitalguard-logo-light"
        let path = Bundle.main.path(forResource: name, ofType: "png")
        let image = UIImage(named: name) ?? path.flatMap { UIImage(contentsOfFile: $0) }
        let imageView = UIImageView(image: image)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        container.addSubview(imageView)

        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: size),
            container.heightAnchor.constraint(equalToConstant: size),
            imageView.topAnchor.constraint(equalTo: container.topAnchor, constant: -bleed),
            imageView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: -bleed),
            imageView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: bleed),
            imageView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: bleed)
        ])
        return container
    }

    private func pill(_ text: String, foreground: UIColor, background: UIColor, width: CGFloat) -> UILabel {
        let capsule = label(text, size: 12, weight: .black, color: foreground)
        capsule.textAlignment = .center
        capsule.backgroundColor = background
        capsule.layer.cornerRadius = 18
        capsule.layer.cornerCurve = .continuous
        capsule.layer.borderColor = hairline.cgColor
        capsule.layer.borderWidth = 1
        capsule.layer.shadowColor = UIColor.black.cgColor
        capsule.layer.shadowOpacity = isDark ? 0.14 : 0.06
        capsule.layer.shadowRadius = 8
        capsule.layer.shadowOffset = CGSize(width: 0, height: 3)
        capsule.clipsToBounds = true
        NSLayoutConstraint.activate([
            capsule.widthAnchor.constraint(equalToConstant: width),
            capsule.heightAnchor.constraint(equalToConstant: 36)
        ])
        return capsule
    }

    private func buttonPill(_ text: String, foreground: UIColor, background: UIColor, width: CGFloat) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(text, for: .normal)
        button.setTitleColor(foreground, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .black)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.72
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        applyGlass(to: button, cornerRadius: 22, fill: background.withAlphaComponent(isDark ? 0.24 : 0.64), borderColor: glassStroke)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: 44)
        ])
        return button
    }

    private func buttonPillForActionRow(_ text: String, foreground: UIColor, background: UIColor, compact: Bool = false) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(text, for: .normal)
        button.setTitleColor(foreground, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: compact ? 12 : 16, weight: .black)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = compact ? 0.56 : 0.72
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        button.titleLabel?.textAlignment = .center
        button.contentEdgeInsets = compact
            ? UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            : .zero
        applyGlass(to: button, cornerRadius: 22, fill: background.withAlphaComponent(isDark ? 0.24 : 0.64), borderColor: glassStroke)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: compact ? 38 : 44)
        ])
        return button
    }
}

final class HomeLayoutViewController: UITableViewController {
    var onSave: (() -> Void)?

    private let mode: AppMode
    private var sections: [HomeSection]
    private let ink = UIColor(red: 0.067, green: 0.067, blue: 0.067, alpha: 1.0)

    init(mode: AppMode) {
        self.mode = mode
        self.sections = HomeSection.savedOrder(for: mode)
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        self.mode = .admin
        self.sections = HomeSection.savedOrder(for: .admin)
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "홈 화면 배치"
        tableView.backgroundColor = traitCollection.userInterfaceStyle == .dark ? ink : .systemBackground
        tableView.dragInteractionEnabled = true
        tableView.isEditing = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "저장", style: .done, target: self, action: #selector(saveLayout))
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "기본값", style: .plain, target: self, action: #selector(resetLayout))
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        mode == .admin ? "관리자 홈 섹션 순서" : "근로자 홈 섹션 순서"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let section = sections[indexPath.row]
        cell.textLabel?.text = section.title
        cell.textLabel?.font = UIFont.systemFont(ofSize: 17, weight: .black)
        cell.detailTextLabel?.text = "오른쪽 손잡이를 끌어서 원하는 위치로 이동"
        cell.detailTextLabel?.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        cell.showsReorderControl = true
        cell.backgroundColor = traitCollection.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : .secondarySystemGroupedBackground
        return cell
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        true
    }

    override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        let moved = sections.remove(at: sourceIndexPath.row)
        sections.insert(moved, at: destinationIndexPath.row)
    }

    @objc private func saveLayout() {
        HomeSection.save(sections, for: mode)
        onSave?()
        navigationController?.popViewController(animated: true)
    }

    @objc private func resetLayout() {
        sections = HomeSection.defaults(for: mode)
        tableView.reloadData()
    }
}

private struct WalletIdentityPayload {
    var role: AppMode
    var name: String
    var employeeId: String
    var phone: String
    var department: String
    var rank: String
    var jobTitle: String
    var workZone: String

    static func load(role: AppMode) -> WalletIdentityPayload {
        let defaults = UserDefaults.standard
        return WalletIdentityPayload(
            role: role,
            name: defaults.string(forKey: PreviewSettingsKey.walletPersonName)
                ?? defaults.string(forKey: PreviewSettingsKey.workerName)
                ?? "",
            employeeId: defaults.string(forKey: PreviewSettingsKey.walletEmployeeId)
                ?? defaults.string(forKey: PreviewSettingsKey.employeeId)
                ?? "",
            phone: defaults.string(forKey: PreviewSettingsKey.walletPhone) ?? "",
            department: defaults.string(forKey: PreviewSettingsKey.walletDepartment) ?? "",
            rank: defaults.string(forKey: PreviewSettingsKey.walletRank) ?? "",
            jobTitle: defaults.string(forKey: PreviewSettingsKey.walletJobTitle) ?? "",
            workZone: defaults.string(forKey: PreviewSettingsKey.walletWorkZone) ?? ""
        )
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(name, forKey: PreviewSettingsKey.walletPersonName)
        defaults.set(employeeId, forKey: PreviewSettingsKey.walletEmployeeId)
        defaults.set(phone, forKey: PreviewSettingsKey.walletPhone)
        defaults.set(department, forKey: PreviewSettingsKey.walletDepartment)
        defaults.set(rank, forKey: PreviewSettingsKey.walletRank)
        defaults.set(jobTitle, forKey: PreviewSettingsKey.walletJobTitle)
        defaults.set(workZone, forKey: PreviewSettingsKey.walletWorkZone)
    }

    var dictionary: [String: String] {
        [
            "app": "VitAlGuard",
            "role": role == .admin ? "admin" : "worker",
            "name": name,
            "employeeId": employeeId,
            "phone": phone,
            "department": department,
            "rank": rank,
            "jobTitle": jobTitle,
            "workZone": workZone
        ]
    }

    var encodedString: String {
        let data = (try? JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? dictionary.description
    }

    var hasEmployeeIdentity: Bool {
        [name, employeeId, phone, department, rank, jobTitle, workZone].contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

private final class StandardPassPreviewView: UIView {
    private let titleLabel = UILabel()
    private let roleLabel = UILabel()
    private let nameLabel = UILabel()
    private let employeeLabel = UILabel()
    private let departmentLabel = UILabel()
    private let jobLabel = UILabel()
    private let zoneLabel = UILabel()
    private let qrContainer = UIView()
    private let qrImageView = UIImageView()
    private let qrCaptionLabel = UILabel()
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        build()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
    }

    func update(payload: WalletIdentityPayload, qrImage: UIImage?) {
        titleLabel.text = "Standard"
        roleLabel.text = payload.role == .admin ? "ADMIN ID" : "WORKER ID"
        nameLabel.text = payload.name.isEmpty ? "이름 입력" : payload.name
        employeeLabel.text = payload.employeeId.isEmpty ? "사원번호 대기" : payload.employeeId
        departmentLabel.text = payload.department.isEmpty ? "부서 미입력" : payload.department
        let title = [payload.rank, payload.jobTitle]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
        jobLabel.text = title.isEmpty ? "직급/직책 미입력" : title
        zoneLabel.text = payload.workZone.isEmpty ? "작업 구역 미입력" : payload.workZone
        qrImageView.image = qrImage
    }

    private func build() {
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        gradient.colors = [
            UIColor(red: 0.72, green: 0.18, blue: 0.02, alpha: 1).cgColor,
            UIColor(red: 0.98, green: 0.50, blue: 0.02, alpha: 1).cgColor,
            UIColor(red: 1.00, green: 0.70, blue: 0.12, alpha: 1).cgColor
        ]
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        layer.insertSublayer(gradient, at: 0)

        let ring = UIView()
        ring.translatesAutoresizingMaskIntoConstraints = false
        ring.layer.borderWidth = 2
        ring.layer.borderColor = UIColor.white.withAlphaComponent(0.72).cgColor
        ring.layer.cornerRadius = 24
        ring.backgroundColor = UIColor.white.withAlphaComponent(0.12)

        let pencil = UIImageView(image: UIImage(systemName: "pencil"))
        pencil.translatesAutoresizingMaskIntoConstraints = false
        pencil.tintColor = .white
        pencil.contentMode = .scaleAspectFit
        ring.addSubview(pencil)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.systemFont(ofSize: 30, weight: .black)
        titleLabel.textColor = .white
        titleLabel.layer.shadowColor = UIColor.black.cgColor
        titleLabel.layer.shadowOpacity = 0.22
        titleLabel.layer.shadowRadius = 5

        roleLabel.translatesAutoresizingMaskIntoConstraints = false
        roleLabel.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .bold)
        roleLabel.textColor = UIColor.white.withAlphaComponent(0.82)
        roleLabel.textAlignment = .right

        let firstRow = infoPill(caption: "CUSTOM LABEL", valueLabel: nameLabel)
        let secondRow = infoPill(caption: "CUSTOM NUMBER", valueLabel: employeeLabel)
        let departmentRow = infoPill(caption: "DEPARTMENT", valueLabel: departmentLabel)
        let jobRow = infoPill(caption: "POSITION", valueLabel: jobLabel)
        let zoneRow = infoPill(caption: "WORK ZONE", valueLabel: zoneLabel)

        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        qrImageView.contentMode = .scaleAspectFit
        qrImageView.backgroundColor = .white
        qrImageView.layer.cornerRadius = 15
        qrImageView.clipsToBounds = true

        qrContainer.translatesAutoresizingMaskIntoConstraints = false
        qrContainer.backgroundColor = UIColor.black.withAlphaComponent(0.22)
        qrContainer.layer.borderWidth = 1.8
        qrContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.74).cgColor
        qrContainer.layer.cornerRadius = 18
        qrContainer.layer.cornerCurve = .continuous

        qrCaptionLabel.translatesAutoresizingMaskIntoConstraints = false
        qrCaptionLabel.text = "QR CODE"
        qrCaptionLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .bold)
        qrCaptionLabel.textColor = UIColor.white.withAlphaComponent(0.84)
        qrCaptionLabel.textAlignment = .center

        qrContainer.addSubview(qrImageView)
        qrContainer.addSubview(qrCaptionLabel)

        [ring, titleLabel, roleLabel, firstRow, secondRow, departmentRow, jobRow, zoneRow, qrContainer].forEach(addSubview)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 560),
            ring.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            ring.topAnchor.constraint(equalTo: topAnchor, constant: 22),
            ring.widthAnchor.constraint(equalToConstant: 48),
            ring.heightAnchor.constraint(equalToConstant: 48),
            pencil.centerXAnchor.constraint(equalTo: ring.centerXAnchor),
            pencil.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
            pencil.widthAnchor.constraint(equalToConstant: 25),
            pencil.heightAnchor.constraint(equalToConstant: 25),

            titleLabel.leadingAnchor.constraint(equalTo: ring.trailingAnchor, constant: 12),
            titleLabel.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
            roleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            roleLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            roleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),

            firstRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            firstRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            firstRow.topAnchor.constraint(equalTo: ring.bottomAnchor, constant: 28),
            firstRow.heightAnchor.constraint(equalToConstant: 62),
            secondRow.leadingAnchor.constraint(equalTo: firstRow.leadingAnchor),
            secondRow.trailingAnchor.constraint(equalTo: firstRow.trailingAnchor),
            secondRow.topAnchor.constraint(equalTo: firstRow.bottomAnchor, constant: 10),
            secondRow.heightAnchor.constraint(equalToConstant: 62),
            departmentRow.leadingAnchor.constraint(equalTo: firstRow.leadingAnchor),
            departmentRow.trailingAnchor.constraint(equalTo: centerXAnchor, constant: -5),
            departmentRow.topAnchor.constraint(equalTo: secondRow.bottomAnchor, constant: 10),
            departmentRow.heightAnchor.constraint(equalToConstant: 62),
            jobRow.leadingAnchor.constraint(equalTo: centerXAnchor, constant: 5),
            jobRow.trailingAnchor.constraint(equalTo: firstRow.trailingAnchor),
            jobRow.topAnchor.constraint(equalTo: departmentRow.topAnchor),
            jobRow.heightAnchor.constraint(equalTo: departmentRow.heightAnchor),
            zoneRow.leadingAnchor.constraint(equalTo: firstRow.leadingAnchor),
            zoneRow.trailingAnchor.constraint(equalTo: firstRow.trailingAnchor),
            zoneRow.topAnchor.constraint(equalTo: departmentRow.bottomAnchor, constant: 10),
            zoneRow.heightAnchor.constraint(equalToConstant: 62),

            qrContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            qrContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
            qrContainer.widthAnchor.constraint(equalToConstant: 158),
            qrContainer.heightAnchor.constraint(equalToConstant: 158),
            qrImageView.centerXAnchor.constraint(equalTo: qrContainer.centerXAnchor),
            qrImageView.topAnchor.constraint(equalTo: qrContainer.topAnchor, constant: 14),
            qrImageView.widthAnchor.constraint(equalToConstant: 118),
            qrImageView.heightAnchor.constraint(equalTo: qrImageView.widthAnchor)
            ,
            qrCaptionLabel.leadingAnchor.constraint(equalTo: qrContainer.leadingAnchor, constant: 10),
            qrCaptionLabel.trailingAnchor.constraint(equalTo: qrContainer.trailingAnchor, constant: -10),
            qrCaptionLabel.topAnchor.constraint(equalTo: qrImageView.bottomAnchor, constant: 7)
        ])
    }

    private func infoPill(caption: String, valueLabel: UILabel) -> UIView {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        wrapper.layer.borderWidth = 1.6
        wrapper.layer.borderColor = UIColor.white.withAlphaComponent(0.62).cgColor
        wrapper.layer.cornerRadius = 13
        wrapper.layer.cornerCurve = .continuous

        let captionLabel = UILabel()
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.text = caption
        captionLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .bold)
        captionLabel.textColor = UIColor.white.withAlphaComponent(0.78)
        captionLabel.adjustsFontSizeToFitWidth = true
        captionLabel.minimumScaleFactor = 0.65

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = UIFont.systemFont(ofSize: 20, weight: .bold)
        valueLabel.textColor = .white
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.58
        valueLabel.lineBreakMode = .byTruncatingTail

        wrapper.addSubview(captionLabel)
        wrapper.addSubview(valueLabel)
        NSLayoutConstraint.activate([
            captionLabel.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 12),
            captionLabel.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -12),
            captionLabel.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 8),
            valueLabel.leadingAnchor.constraint(equalTo: captionLabel.leadingAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: captionLabel.trailingAnchor),
            valueLabel.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 2)
        ])
        return wrapper
    }
}

final class WalletIdentityViewController: UIViewController, UITextFieldDelegate {
    private let appMode: AppMode
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let standardPreview = StandardPassPreviewView()
    private let fields: [(title: String, keyPath: WritableKeyPath<WalletIdentityPayload, String>, field: UITextField)] = [
        ("이름", \.name, UITextField()),
        ("사원번호", \.employeeId, UITextField()),
        ("전화번호", \.phone, UITextField()),
        ("부서", \.department, UITextField()),
        ("직급", \.rank, UITextField()),
        ("직책", \.jobTitle, UITextField()),
        ("작업 구역", \.workZone, UITextField())
    ]
    private let qrImageView = UIImageView()
    private let barcodeImageView = UIImageView()
    private let statusLabel = UILabel()
    private let ink = UIColor(red: 0.067, green: 0.067, blue: 0.067, alpha: 1.0)

    init(appMode: AppMode) {
        self.appMode = appMode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.appMode = .worker
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Wallet ID 패스"
        view.backgroundColor = traitCollection.userInterfaceStyle == .dark ? ink : .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "닫기", style: .plain, target: self, action: #selector(close))
        buildInterface()
        loadSavedValues()
        refreshCodes()
    }

    private func buildInterface() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        scrollView.keyboardDismissMode = .interactive

        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        stack.addArrangedSubview(standardPreview)

        let intro = UILabel()
        intro.text = "Standard 형식의 VitAlGuard 사원증을 iPhone 앱 안에서 만들고, 같은 QR/바코드를 Apple Watch 앱으로 동기화합니다. Apple Wallet 추가는 서버에서 서명된 .pkpass를 반환할 때 실행됩니다."
        intro.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        intro.textColor = .secondaryLabel
        intro.numberOfLines = 0
        stack.addArrangedSubview(intro)

        for item in fields {
            stack.addArrangedSubview(fieldRow(title: item.title, field: item.field))
        }

        let generateButton = actionButton("QR / 바코드 다시 생성", background: ink)
        generateButton.addTarget(self, action: #selector(generateCodes), for: .touchUpInside)
        let walletButton = actionButton("Apple Wallet에 추가", background: UIColor(red: 0.00, green: 0.49, blue: 0.28, alpha: 1.0))
        walletButton.addTarget(self, action: #selector(addToWallet), for: .touchUpInside)

        stack.addArrangedSubview(generateButton)
        stack.addArrangedSubview(walletButton)
        stack.addArrangedSubview(codePreview(title: "QR 코드", detail: "사원증 전체 정보를 담은 검증용 코드", imageView: qrImageView, height: 260))
        stack.addArrangedSubview(codePreview(title: "바코드", detail: "현장 단말 스캔용 사원번호 코드", imageView: barcodeImageView, height: 180))

        statusLabel.font = UIFont.systemFont(ofSize: 12, weight: .bold)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        stack.addArrangedSubview(statusLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -80)
        ])
    }

    private func fieldRow(title: String, field: UITextField) -> UIView {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.backgroundColor = traitCollection.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.secondarySystemGroupedBackground
        wrapper.layer.cornerRadius = 18
        wrapper.layer.cornerCurve = .continuous

        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = title
        label.font = UIFont.systemFont(ofSize: 12, weight: .black)
        label.textColor = .secondaryLabel

        field.translatesAutoresizingMaskIntoConstraints = false
        field.borderStyle = .none
        field.font = UIFont.systemFont(ofSize: 16, weight: .bold)
        field.textColor = .label
        field.clearButtonMode = .whileEditing
        field.autocorrectionType = .no
        field.returnKeyType = .done
        field.delegate = self
        field.addTarget(self, action: #selector(fieldChanged), for: .editingChanged)

        wrapper.addSubview(label)
        wrapper.addSubview(field)
        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: 62),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 16),
            label.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 9),
            field.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 3)
        ])
        return wrapper
    }

    private func actionButton(_ title: String, background: UIColor) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        configuration.baseBackgroundColor = background
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16)
        let button = UIButton(configuration: configuration)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .black)
        button.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return button
    }

    private func codePreview(title: String, detail: String, imageView: UIImageView, height: CGFloat) -> UIView {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.backgroundColor = .secondarySystemGroupedBackground
        wrapper.layer.cornerRadius = 20
        wrapper.layer.cornerCurve = .continuous

        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = title
        label.font = UIFont.systemFont(ofSize: 14, weight: .black)
        label.textColor = .label

        let detailLabel = UILabel()
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.text = detail
        detailLabel.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 2

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .white
        imageView.layer.cornerRadius = 14
        imageView.clipsToBounds = true

        wrapper.addSubview(label)
        wrapper.addSubview(detailLabel)
        wrapper.addSubview(imageView)
        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: height + 82),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 16),
            label.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 12),
            detailLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -16),
            detailLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 3),
            imageView.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 10),
            imageView.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 16),
            imageView.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -16),
            imageView.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -16)
        ])
        return wrapper
    }

    private func loadSavedValues() {
        var payload = WalletIdentityPayload.load(role: appMode)
        for item in fields {
            item.field.text = payload[keyPath: item.keyPath]
        }
    }

    private func currentPayload() -> WalletIdentityPayload {
        var payload = WalletIdentityPayload.load(role: appMode)
        for item in fields {
            payload[keyPath: item.keyPath] = item.field.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        return payload
    }

    @objc private func fieldChanged() {
        refreshCodes()
    }

    @objc private func generateCodes() {
        let payload = currentPayload()
        payload.save()
        refreshCodes()
        PhoneWatchBridge.shared.publishCurrentSession()
        statusLabel.text = "입력 정보가 저장되고 QR/바코드가 갱신되었습니다."
    }

    private func refreshCodes() {
        let payload = currentPayload()
        let qrImage = Self.makeQRCode(from: payload.encodedString)
        qrImageView.image = qrImage
        let barcodeImage = Self.makeCode128(from: payload.employeeId.isEmpty ? payload.encodedString : payload.employeeId)
        barcodeImageView.image = barcodeImage
        standardPreview.update(payload: payload, qrImage: qrImage)
        VitAlGuardSharedStorage.saveWalletIdentity(
            payload.dictionary,
            qrPNGData: qrImage?.pngData(),
            barcodePNGData: barcodeImage?.pngData()
        )
        WidgetCenter.shared.reloadAllTimelines()
        statusLabel.text = "Wallet 패스 payload: \(payload.employeeId.isEmpty ? "사원번호 대기" : payload.employeeId)"
    }

    @objc private func addToWallet() {
        view.endEditing(true)
        var payload = currentPayload()
        payload.save()
        PhoneWatchBridge.shared.publishCurrentSession()

        guard PKAddPassesViewController.canAddPasses() else {
            presentAlert("Apple Wallet", "이 기기에서는 Wallet 패스 추가를 사용할 수 없습니다.")
            return
        }
        guard let endpoint = signedPassEndpoint() else {
            presentAlert(
                "서명 서버 필요",
                "현재 QR/바코드는 VitAlGuard 앱과 Watch 앱 안에서 사용할 수 있지만, Apple Wallet에 추가하려면 Apple Developer Pass Type ID 인증서로 서명된 .pkpass를 반환하는 서버가 필요합니다. 설정에서 실제 Wallet 패스 서명 서버 URL을 연결한 뒤 다시 시도해 주세요."
            )
            statusLabel.text = "Apple Wallet 추가는 서명된 .pkpass 서버 연결 후 사용할 수 있습니다."
            return
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/vnd.apple.pkpass", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload.dictionary, options: [.sortedKeys])

        statusLabel.text = "서명된 Wallet 패스를 요청 중입니다..."
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.presentAlert("Wallet 패스 요청 실패", error.localizedDescription)
                    self.statusLabel.text = "서명된 .pkpass 요청 실패"
                    return
                }
                guard
                    let http = response as? HTTPURLResponse,
                    (200..<300).contains(http.statusCode),
                    let data,
                    let pass = try? PKPass(data: data)
                else {
                    self.presentAlert(
                        "서명 서버 응답 확인",
                        "서버가 Apple Wallet에서 열 수 있는 유효한 .pkpass를 반환하지 않았습니다. Pass Type ID 인증서로 서명된 패스 파일을 반환해야 Wallet에 추가할 수 있습니다."
                    )
                    self.statusLabel.text = "유효한 .pkpass 응답 대기"
                    return
                }
                guard let controller = PKAddPassesViewController(pass: pass) else {
                    self.presentAlert("Apple Wallet", "Wallet 추가 화면을 열 수 없습니다.")
                    return
                }
                self.present(controller, animated: true)
                self.statusLabel.text = "Apple Wallet 추가 화면을 열었습니다."
            }
        }.resume()
    }

    private func signedPassEndpoint() -> URL? {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.endpoint)
        let rawTrimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawTrimmed.isEmpty else { return nil }
        let normalized = DashboardSyncService.shared.normalizedEndpoint(from: raw)
        guard normalized != VitAlGuardDashboardShared.appAPI else { return nil }
        guard var components = URLComponents(string: normalized) else { return nil }
        if components.path.hasSuffix("/wallet/pass") || components.path.hasSuffix("/api/wallet/pass") {
            return components.url
        }
        components.path = "/api/wallet/pass"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func presentAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "확인", style: .default))
        present(alert, animated: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    fileprivate static func makeQRCode(from string: String) -> UIImage? {
        guard
            let data = string.data(using: .utf8),
            let filter = CIFilter(name: "CIQRCodeGenerator")
        else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        return outputImage(from: filter, scale: 10)
    }

    fileprivate static func makeCode128(from string: String) -> UIImage? {
        guard
            let data = string.data(using: .ascii),
            let filter = CIFilter(name: "CICode128BarcodeGenerator")
        else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue(0, forKey: "inputQuietSpace")
        return outputImage(from: filter, scale: 4)
    }

    private static func outputImage(from filter: CIFilter, scale: CGFloat) -> UIImage? {
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

final class PreviewSettingsViewController: UIViewController, UITextFieldDelegate {
    var onSave: (() -> Void)?
    var onThemeChange: (() -> Void)?
    var onLayoutChange: (() -> Void)?

    private let workerField = UITextField()
    private let employeeField = UITextField()
    private let endpointField = UITextField()
    private let syncIntervalField = UITextField()
    private let syncSlider = UISlider()
    private let autoSwitch = UISwitch()
    private let watermarkDateSwitch = UISwitch()
    private let watermarkAddressSwitch = UISwitch()
    private let watermarkCoordinateSwitch = UISwitch()
    private let watermarkPositionSegment = UISegmentedControl(items: WatermarkPosition.allCases.map { $0.title })
    private let watermarkTextColorSegment = UISegmentedControl(items: WatermarkTextColorPreset.allCases.map { $0.title })
    private let watermarkBackgroundColorSegment = UISegmentedControl(items: WatermarkBackgroundColorPreset.allCases.map { $0.title })
    private let watermarkFontScaleSlider = UISlider()
    private let watermarkFontScaleValueLabel = UILabel()
    private let watermarkBackgroundAlphaSlider = UISlider()
    private let watermarkBackgroundAlphaValueLabel = UILabel()
    private let watermarkTextColorWell = UIColorWell()
    private var usingCustomWatermarkTextColor = false
    private let watermarkPreviewImageView = UIImageView()
    private let scrollView = UIScrollView()
    private let formStack = UIStackView()

    private let ink = UIColor(red: 0.067, green: 0.067, blue: 0.067, alpha: 1.0)
    private let softCloud = UIColor(red: 0.961, green: 0.961, blue: 0.961, alpha: 1.0)
    private let hairline = UIColor(red: 0.898, green: 0.898, blue: 0.898, alpha: 1.0)
    private let mute = UIColor(red: 0.439, green: 0.439, blue: 0.447, alpha: 1.0)
    private let glassLight = UIColor.white.withAlphaComponent(0.66)
    private let glassDark = UIColor.white.withAlphaComponent(0.10)

    override func viewDidLoad() {
        super.viewDidLoad()
        applySavedTheme()
        title = "설정"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "닫기", style: .plain, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "저장", style: .done, target: self, action: #selector(save))
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        buildForm()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private var savedThemeMode: PreviewThemeMode {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.themeMode) ?? PreviewThemeMode.system.rawValue
        return PreviewThemeMode(rawValue: raw) ?? .system
    }

    private var isDarkTheme: Bool {
        switch savedThemeMode {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            return traitCollection.userInterfaceStyle == .dark
        }
    }

    private func applySavedTheme() {
        overrideUserInterfaceStyle = savedThemeMode.interfaceStyle
        navigationController?.overrideUserInterfaceStyle = savedThemeMode.interfaceStyle
        view.backgroundColor = isDarkTheme ? ink : .white
    }

    private var textColor: UIColor {
        isDarkTheme ? .white : ink
    }

    private var fieldColor: UIColor {
        isDarkTheme ? glassDark : glassLight
    }

    private var glassStroke: UIColor {
        isDarkTheme
            ? UIColor.white.withAlphaComponent(0.36)
            : UIColor.white.withAlphaComponent(0.74)
    }

    private func buildForm() {
        applySavedTheme()
        formStack.arrangedSubviews.forEach {
            formStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let defaults = UserDefaults.standard
        workerField.text = defaults.string(forKey: PreviewSettingsKey.workerName)
        employeeField.text = defaults.string(forKey: PreviewSettingsKey.employeeId)
        endpointField.text = DashboardSyncService.shared.normalizedEndpoint(from: defaults.string(forKey: PreviewSettingsKey.endpoint))

        let syncValue = defaults.object(forKey: PreviewSettingsKey.syncInterval) as? Double ?? 10
        syncIntervalField.text = "\(Int(min(3599, max(5, syncValue)).rounded()))"
        syncSlider.minimumValue = 5
        syncSlider.maximumValue = 3599
        syncSlider.value = Float(min(3599, max(5, syncValue)))
        syncSlider.addTarget(self, action: #selector(syncSliderChanged), for: .valueChanged)
        autoSwitch.isOn = defaults.object(forKey: PreviewSettingsKey.autoCollection) == nil
            ? true
            : defaults.bool(forKey: PreviewSettingsKey.autoCollection)

        watermarkDateSwitch.isOn = defaults.object(forKey: PreviewSettingsKey.watermarkShowDate) as? Bool ?? true
        watermarkAddressSwitch.isOn = defaults.object(forKey: PreviewSettingsKey.watermarkShowAddress) as? Bool ?? true
        watermarkCoordinateSwitch.isOn = defaults.object(forKey: PreviewSettingsKey.watermarkShowCoordinate) as? Bool ?? true
        watermarkDateSwitch.addTarget(self, action: #selector(watermarkSettingChanged), for: .valueChanged)
        watermarkAddressSwitch.addTarget(self, action: #selector(watermarkSettingChanged), for: .valueChanged)
        watermarkCoordinateSwitch.addTarget(self, action: #selector(watermarkSettingChanged), for: .valueChanged)
        watermarkBackgroundColorSegment.addTarget(self, action: #selector(watermarkSettingChanged), for: .valueChanged)
        watermarkPositionSegment.addTarget(self, action: #selector(watermarkSettingChanged), for: .valueChanged)

        let fontScale = defaults.object(forKey: PreviewSettingsKey.watermarkFontScale) as? Double ?? 1.0
        watermarkFontScaleSlider.minimumValue = 0.6
        watermarkFontScaleSlider.maximumValue = 2.0
        watermarkFontScaleSlider.value = Float(max(0.6, min(2.0, fontScale)))
        watermarkFontScaleSlider.addTarget(self, action: #selector(watermarkFontScaleChanged), for: .valueChanged)
        watermarkFontScaleValueLabel.text = String(format: "x%.2f", watermarkFontScaleSlider.value)
        watermarkFontScaleValueLabel.textColor = mute
        watermarkFontScaleValueLabel.font = UIFont.systemFont(ofSize: 12, weight: .black)

        let bgAlpha = defaults.object(forKey: PreviewSettingsKey.watermarkBackgroundAlpha) as? Double ?? 0.5
        watermarkBackgroundAlphaSlider.minimumValue = 0
        watermarkBackgroundAlphaSlider.maximumValue = 1
        watermarkBackgroundAlphaSlider.value = Float(max(0, min(1, bgAlpha)))
        watermarkBackgroundAlphaSlider.addTarget(self, action: #selector(watermarkBackgroundAlphaChanged), for: .valueChanged)
        watermarkBackgroundAlphaValueLabel.text = String(format: "%.0f%%", watermarkBackgroundAlphaSlider.value * 100)
        watermarkBackgroundAlphaValueLabel.textColor = mute
        watermarkBackgroundAlphaValueLabel.font = UIFont.systemFont(ofSize: 12, weight: .black)

        let position = WatermarkPosition(rawValue: defaults.string(forKey: PreviewSettingsKey.watermarkPosition) ?? "") ?? .bottom
        watermarkPositionSegment.removeAllSegments()
        WatermarkPosition.allCases.enumerated().forEach { index, item in
            watermarkPositionSegment.insertSegment(withTitle: item.title, at: index, animated: false)
        }
        watermarkPositionSegment.selectedSegmentIndex = position.index
        watermarkPositionSegment.backgroundColor = fieldColor

        let savedTextColorRaw = defaults.string(forKey: PreviewSettingsKey.watermarkTextColor) ?? WatermarkTextColorPreset.white.rawValue
        let textColorValue = WatermarkTextColorPreset.from(raw: savedTextColorRaw == "custom" ? WatermarkTextColorPreset.red.rawValue : savedTextColorRaw).index
        watermarkTextColorSegment.removeAllSegments()
        WatermarkTextColorPreset.allCases.enumerated().forEach { index, item in
            watermarkTextColorSegment.insertSegment(withTitle: item.title, at: index, animated: false)
        }
        watermarkTextColorSegment.selectedSegmentIndex = textColorValue
        watermarkTextColorSegment.backgroundColor = fieldColor
        watermarkTextColorSegment.addTarget(self, action: #selector(watermarkSegmentChanged), for: .valueChanged)

        if #available(iOS 14.0, *) {
            if savedTextColorRaw == "custom" {
                usingCustomWatermarkTextColor = true
            } else {
                usingCustomWatermarkTextColor = false
            }
            let savedCustom = Self.decodeHexColor(from: defaults.string(forKey: PreviewSettingsKey.watermarkTextColorCustom)) ?? .systemRed
            watermarkTextColorWell.selectedColor = savedCustom
            watermarkTextColorWell.supportsAlpha = false
            watermarkTextColorWell.addTarget(self, action: #selector(watermarkCustomTextColorChanged), for: .valueChanged)
        }

        let bgColorValue = WatermarkBackgroundColorPreset.from(raw: defaults.string(forKey: PreviewSettingsKey.watermarkBackgroundColor)).index
        watermarkBackgroundColorSegment.removeAllSegments()
        WatermarkBackgroundColorPreset.allCases.enumerated().forEach { index, item in
            watermarkBackgroundColorSegment.insertSegment(withTitle: item.title, at: index, animated: false)
        }
        watermarkBackgroundColorSegment.selectedSegmentIndex = bgColorValue
        watermarkBackgroundColorSegment.backgroundColor = fieldColor

        if formStack.superview == nil {
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.alwaysBounceVertical = true
            scrollView.keyboardDismissMode = .interactive
            view.addSubview(scrollView)

            formStack.translatesAutoresizingMaskIntoConstraints = false
            formStack.axis = .vertical
            formStack.spacing = 14
            scrollView.addSubview(formStack)

            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                formStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 22),
                formStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
                formStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
                formStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28)
            ])
        }

        formStack.addArrangedSubview(sectionTitle("화면 모드"))
        formStack.addArrangedSubview(themeModeRow())
        formStack.addArrangedSubview(homeLayoutButton())

        formStack.addArrangedSubview(sectionTitle("작업자 정보"))
        formStack.addArrangedSubview(input(workerField, placeholder: "작업자 이름"))
        formStack.addArrangedSubview(input(employeeField, placeholder: "사원번호"))

        formStack.addArrangedSubview(sectionTitle("대시보드 연동"))
        formStack.addArrangedSubview(input(endpointField, placeholder: VitalGuardLinks.appAPI))

        formStack.addArrangedSubview(sectionTitle("Watch 데이터 연동 주기"))
        formStack.addArrangedSubview(syncIntervalRow())
        formStack.addArrangedSubview(switchRow())

        formStack.addArrangedSubview(sectionTitle("메타데이터 워터마크"))
        formStack.addArrangedSubview(watermarkInfoRow())
        formStack.addArrangedSubview(watermarkSwitchRow(title: "촬영일시", subTitle: "표시할지 선택", control: watermarkDateSwitch))
        formStack.addArrangedSubview(watermarkSwitchRow(title: "주소", subTitle: "도로명주소 표시", control: watermarkAddressSwitch))
        formStack.addArrangedSubview(watermarkSwitchRow(title: "좌표", subTitle: "위도/경도 표시", control: watermarkCoordinateSwitch))
        formStack.addArrangedSubview(watermarkSegmentRow(title: "워터마크 위치", segment: watermarkPositionSegment, subTitle: "상단/중앙/하단 위치 선택"))
        formStack.addArrangedSubview(watermarkTextColorRow())
        formStack.addArrangedSubview(watermarkSegmentRow(title: "배경 색상", segment: watermarkBackgroundColorSegment, subTitle: "워터마크 배경 색상 선택"))
        formStack.addArrangedSubview(watermarkSliderRow(title: "글자 크기 배율", subTitle: "0.6배 ~ 2.0배", slider: watermarkFontScaleSlider, valueLabel: watermarkFontScaleValueLabel))
        formStack.addArrangedSubview(watermarkSliderRow(title: "배경 불투명도", subTitle: "0% ~ 100%", slider: watermarkBackgroundAlphaSlider, valueLabel: watermarkBackgroundAlphaValueLabel))
        formStack.addArrangedSubview(watermarkPreviewRow())

        refreshWatermarkPreview()
    }

    private func sectionTitle(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = textColor
        label.font = UIFont.systemFont(ofSize: 20, weight: .black)
        return label
    }

    private func input(_ field: UITextField, placeholder: String) -> UIView {
        field.translatesAutoresizingMaskIntoConstraints = false
        field.placeholder = placeholder
        field.textColor = textColor
        field.tintColor = textColor
        field.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.returnKeyType = .done
        field.enablesReturnKeyAutomatically = false
        if field === endpointField {
            field.keyboardType = .URL
            field.textContentType = .URL
        }

        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: wrapper, cornerRadius: 24)
        wrapper.addSubview(field)

        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: 52),
            field.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 18),
            field.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -18),
            field.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor)
        ])
        return wrapper
    }

    private func themeModeRow() -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        let segment = UISegmentedControl(items: PreviewThemeMode.allCases.map { $0.title })
        segment.translatesAutoresizingMaskIntoConstraints = false
        segment.selectedSegmentIndex = PreviewThemeMode.allCases.firstIndex(of: savedThemeMode) ?? 0
        segment.selectedSegmentTintColor = UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0)
        segment.backgroundColor = UIColor.white.withAlphaComponent(isDarkTheme ? 0.18 : 0.50)
        segment.layer.cornerRadius = 18
        segment.layer.cornerCurve = .continuous
        segment.layer.masksToBounds = true
        segment.layer.borderColor = UIColor.white.withAlphaComponent(isDarkTheme ? 0.22 : 0.30).cgColor
        segment.layer.borderWidth = 0.8
        segment.setTitleTextAttributes([
            .foregroundColor: textColor,
            .font: UIFont.systemFont(ofSize: 13, weight: .black)
        ], for: .normal)
        segment.setTitleTextAttributes([
            .foregroundColor: UIColor.white,
            .font: UIFont.systemFont(ofSize: 13, weight: .black)
        ], for: .selected)
        segment.addTarget(self, action: #selector(themeModeSegmentChanged(_:)), for: .valueChanged)

        row.addSubview(segment)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 56),
            segment.topAnchor.constraint(equalTo: row.topAnchor, constant: 8),
            segment.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            segment.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            segment.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -8)
        ])
        return row
    }

    private func homeLayoutButton() -> UIView {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle("홈 화면 배치", for: .normal)
        button.setTitleColor(textColor, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .black)
        button.backgroundColor = UIColor.white.withAlphaComponent(isDarkTheme ? 0.08 : 0.44)
        button.layer.cornerRadius = 22
        button.layer.cornerCurve = .continuous
        button.layer.borderColor = glassStroke.cgColor
        button.layer.borderWidth = 1
        button.addTarget(self, action: #selector(openHomeLayout), for: .touchUpInside)

        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: wrapper, cornerRadius: 24)
        wrapper.addSubview(button)

        NSLayoutConstraint.activate([
            wrapper.heightAnchor.constraint(equalToConstant: 62),
            button.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 9),
            button.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 10),
            button.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -10),
            button.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -9)
        ])
        return wrapper
    }

    private func syncIntervalRow() -> UIView {
        syncIntervalField.translatesAutoresizingMaskIntoConstraints = false
        syncIntervalField.placeholder = "초 단위 직접 입력"
        syncIntervalField.textColor = textColor
        syncIntervalField.tintColor = textColor
        syncIntervalField.font = UIFont.systemFont(ofSize: 16, weight: .black)
        syncIntervalField.keyboardType = .numberPad
        syncIntervalField.delegate = self

        syncSlider.translatesAutoresizingMaskIntoConstraints = false
        syncSlider.minimumTrackTintColor = UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0)

        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.text = "5초부터 59분 59초까지 선택"
        title.textColor = textColor
        title.font = UIFont.systemFont(ofSize: 16, weight: .black)

        let hint = UILabel()
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.text = "슬라이더 또는 직접 입력으로 Watch 데이터 동기화 주기를 조정합니다."
        hint.textColor = mute
        hint.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        hint.numberOfLines = 2

        let unit = UILabel()
        unit.translatesAutoresizingMaskIntoConstraints = false
        unit.text = "초"
        unit.textColor = mute
        unit.font = UIFont.systemFont(ofSize: 14, weight: .black)

        row.addSubview(title)
        row.addSubview(hint)
        row.addSubview(syncIntervalField)
        row.addSubview(unit)
        row.addSubview(syncSlider)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 124),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            title.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            syncIntervalField.trailingAnchor.constraint(equalTo: unit.leadingAnchor, constant: -4),
            syncIntervalField.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            syncIntervalField.widthAnchor.constraint(equalToConstant: 56),
            unit.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            unit.centerYAnchor.constraint(equalTo: syncIntervalField.centerYAnchor),
            hint.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            hint.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            syncSlider.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            syncSlider.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            syncSlider.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14)
        ])
        return row
    }

    private func watermarkInfoRow() -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.text = "기기 정보"
        title.textColor = textColor
        title.font = UIFont.systemFont(ofSize: 16, weight: .black)

        let sub = UILabel()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.numberOfLines = 2
        sub.text = "기기 정보(모델/OS)는 보안상 변경되지 않으며 항상 표시됩니다."
        sub.textColor = mute
        sub.font = UIFont.systemFont(ofSize: 12, weight: .semibold)

        row.addSubview(title)
        row.addSubview(sub)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 82),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            title.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            sub.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6)
        ])
        return row
    }

    private func watermarkSwitchRow(title: String, subTitle: String, control: UISwitch) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = title
        titleLabel.textColor = textColor
        titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .black)

        let sub = UILabel()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.text = subTitle
        sub.textColor = mute
        sub.font = UIFont.systemFont(ofSize: 12, weight: .semibold)

        control.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(titleLabel)
        row.addSubview(sub)
        row.addSubview(control)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 70),
            titleLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            titleLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            sub.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -14),
            sub.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func watermarkSegmentRow(title: String, segment: UISegmentedControl, subTitle: String) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = title
        titleLabel.textColor = textColor
        titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .black)

        let sub = UILabel()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.text = subTitle
        sub.textColor = mute
        sub.font = UIFont.systemFont(ofSize: 12, weight: .semibold)

        segment.translatesAutoresizingMaskIntoConstraints = false
        segment.selectedSegmentTintColor = UIColor(red: 0.067, green: 0.318, blue: 1.0, alpha: 1.0)

        row.addSubview(titleLabel)
        row.addSubview(sub)
        row.addSubview(segment)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 108),
            titleLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            titleLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            sub.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            sub.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            segment.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 8),
            segment.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            segment.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            segment.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -10)
        ])
        return row
    }

    @objc private func watermarkSegmentChanged(_ sender: UISegmentedControl) {
        usingCustomWatermarkTextColor = false
        refreshWatermarkPreview()
    }

    @objc private func watermarkCustomTextColorChanged() {
        usingCustomWatermarkTextColor = true
        refreshWatermarkPreview()
    }

    @objc private func watermarkSettingChanged() {
        refreshWatermarkPreview()
    }

    @objc private func watermarkFontScaleChanged() {
        watermarkFontScaleValueLabel.text = String(format: "x%.2f", watermarkFontScaleSlider.value)
        refreshWatermarkPreview()
    }

    @objc private func watermarkBackgroundAlphaChanged() {
        watermarkBackgroundAlphaValueLabel.text = String(format: "%.0f%%", watermarkBackgroundAlphaSlider.value * 100)
        refreshWatermarkPreview()
    }

    @objc private func syncSliderChanged() {
        let value = Int(min(3599, max(5, round(Double(syncSlider.value)))))
        syncIntervalField.text = "\(value)"
    }

    private func watermarkFontScale() -> CGFloat {
        CGFloat(max(0.6, min(2.0, Double(watermarkFontScaleSlider.value))))
    }

    private func watermarkOverlayY(contentHeight: CGFloat, footerHeight: CGFloat) -> CGFloat {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.watermarkPosition) ?? WatermarkPosition.bottom.rawValue
        let position = WatermarkPosition(rawValue: raw) ?? .bottom
        switch position {
        case .top:
            return 0
        case .center:
            return max(0, (contentHeight - footerHeight) / 2)
        case .bottom:
            return max(0, contentHeight - footerHeight)
        }
    }

    private func watermarkBackgroundColor() -> UIColor {
        let raw = UserDefaults.standard.string(forKey: PreviewSettingsKey.watermarkBackgroundColor) ?? WatermarkBackgroundColorPreset.black.rawValue
        return WatermarkBackgroundColorPreset.from(raw: raw).color
    }

    private func watermarkBackgroundAlpha() -> CGFloat {
        let value = UserDefaults.standard.object(forKey: PreviewSettingsKey.watermarkBackgroundAlpha) as? Double ?? 0.5
        return CGFloat(min(1, max(0, value)))
    }

    private func adjustedWatermarkFontSize(
        for text: String,
        width: CGFloat,
        maxHeight: CGFloat,
        minFontSize: CGFloat,
        maxFontSize: CGFloat
    ) -> CGFloat {
        var fontSize = maxFontSize
        while fontSize > minFontSize {
            if measuredWatermarkHeight(for: text, width: width, fontSize: fontSize) + 14 <= maxHeight {
                break
            }
            fontSize = max(minFontSize, fontSize - 0.5)
        }
        return max(minFontSize, fontSize)
    }

    private func watermarkAttributes(fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        [
            .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: watermarkTextColorCurrent(),
            .paragraphStyle: paragraphStyle(fontSize: fontSize),
            .strokeWidth: -2.0,
            .strokeColor: UIColor.black
        ]
    }

    private func measuredWatermarkHeight(for text: String, width: CGFloat, fontSize: CGFloat) -> CGFloat {
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: max(width - 16, 80), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: watermarkAttributes(fontSize: fontSize),
            context: nil
        ).height
        return ceil(max(measured, fontSize + 4))
    }

    private func paragraphStyle(fontSize: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        style.minimumLineHeight = floor(fontSize + 2)
        style.maximumLineHeight = floor(fontSize + 5)
        style.lineHeightMultiple = 1.04
        style.lineBreakMode = .byWordWrapping
        return style
    }

    private func watermarkTextColorRow() -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.text = "텍스트 색상"
        title.textColor = textColor
        title.font = UIFont.systemFont(ofSize: 16, weight: .black)

        let sub = UILabel()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.text = "워터마크 텍스트 색상(프리셋/직접 선택)"
        sub.textColor = mute
        sub.font = UIFont.systemFont(ofSize: 12, weight: .semibold)

        let controlRow = UIStackView()
        controlRow.translatesAutoresizingMaskIntoConstraints = false
        controlRow.axis = .horizontal
        controlRow.spacing = 10
        controlRow.alignment = .center

        controlRow.addArrangedSubview(watermarkTextColorSegment)
        if #available(iOS 14.0, *) {
            watermarkTextColorWell.translatesAutoresizingMaskIntoConstraints = false
            watermarkTextColorWell.supportsAlpha = false
            watermarkTextColorWell.layer.cornerRadius = 16
            controlRow.addArrangedSubview(watermarkTextColorWell)
            NSLayoutConstraint.activate([
                watermarkTextColorWell.widthAnchor.constraint(equalToConstant: 32),
                watermarkTextColorWell.heightAnchor.constraint(equalToConstant: 32)
            ])
        }

        row.addSubview(title)
        row.addSubview(sub)
        row.addSubview(controlRow)

        watermarkTextColorSegment.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 126),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            title.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            sub.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            controlRow.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            controlRow.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            controlRow.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 8),
            controlRow.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -10)
        ])
        return row
    }

    private func watermarkTextColorCurrent() -> UIColor {
        if usingCustomWatermarkTextColor, #available(iOS 14.0, *) {
            return watermarkTextColorWell.selectedColor ?? .systemRed
        }
        let index = max(0, min(watermarkTextColorSegment.selectedSegmentIndex, WatermarkTextColorPreset.allCases.count - 1))
        return WatermarkTextColorPreset.from(index: index).color
    }

    private func watermarkPreviewSampleText() -> String {
        var sample: [String] = []
        if watermarkDateSwitch.isOn {
            sample.append("[2026-06-23 12:34:56]")
        }
        if watermarkAddressSwitch.isOn {
            sample.append("도로명주소: 대한민국 서울특별시 용산구 한남동 1-1번지")
        }
        if watermarkCoordinateSwitch.isOn {
            sample.append("위도/경도: 37.534000, 127.001200")
        }
        sample.append("기기: iPhone 16 Pro / iOS 17.6")
        return sample.joined(separator: "\n")
    }

    private func watermarkPreviewImage() -> UIImage {
        let size = CGSize(width: 520, height: 260)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            UIColor(white: 0.9, alpha: 1).setFill()
            UIRectFill(CGRect(origin: .zero, size: size))

            let text = watermarkPreviewSampleText()
            if text.isEmpty {
                return
            }
            let fontScale = watermarkFontScale()
            let availableWidth = size.width - 24
            let maxFont = max(14.0, min(30.0, min(size.width, size.height) * 0.04))
            let fontSize = adjustedWatermarkFontSize(
                for: text,
                width: availableWidth,
                maxHeight: (min(size.height * 0.36, 320.0) - 14),
                minFontSize: max(10, 12 * fontScale),
                maxFontSize: maxFont * fontScale
            )
            let textHeight = measuredWatermarkHeight(for: text, width: availableWidth, fontSize: fontSize)
            let footerHeight = min(min(size.height * 0.36, 320.0), max(64, ceil(textHeight + 14)))
            let footerY = watermarkOverlayY(contentHeight: size.height, footerHeight: footerHeight)

            let bgRect = CGRect(x: 0, y: footerY, width: size.width, height: footerHeight)
            watermarkBackgroundColor().withAlphaComponent(watermarkBackgroundAlpha()).setFill()
            UIRectFill(bgRect)

            let textColor = watermarkTextColorCurrent()
            (text as NSString).draw(
                with: CGRect(x: 8, y: footerY + 8, width: size.width - 16, height: footerHeight - 16),
                options: [.usesLineFragmentOrigin],
                attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .medium),
                    .foregroundColor: textColor,
                    .paragraphStyle: paragraphStyle(fontSize: fontSize)
                ],
                context: nil
            )
        }
    }

    private func refreshWatermarkPreview() {
        watermarkPreviewImageView.image = watermarkPreviewImage()
        watermarkPreviewImageView.contentMode = .scaleAspectFit
        watermarkPreviewImageView.layer.cornerRadius = 16
        watermarkPreviewImageView.clipsToBounds = true
    }

    private func watermarkPreviewRow() -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        watermarkPreviewImageView.translatesAutoresizingMaskIntoConstraints = false
        watermarkPreviewImageView.image = watermarkPreviewImage()
        watermarkPreviewImageView.contentMode = .scaleAspectFit
        watermarkPreviewImageView.clipsToBounds = true
        watermarkPreviewImageView.layer.cornerRadius = 12
        watermarkPreviewImageView.backgroundColor = .clear

        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.text = "워터마크 실시간 미리보기"
        title.textColor = textColor
        title.font = UIFont.systemFont(ofSize: 14, weight: .black)

        row.addSubview(title)
        row.addSubview(watermarkPreviewImageView)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 310),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            title.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            watermarkPreviewImageView.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            watermarkPreviewImageView.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
            watermarkPreviewImageView.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12),
            watermarkPreviewImageView.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12)
        ])
        return row
    }

    private static func encodeHex(from color: UIColor) -> String? {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        let ri = Int(round(r * 255))
        let gi = Int(round(g * 255))
        let bi = Int(round(b * 255))
        return String(format: "%02X%02X%02X", ri, gi, bi)
    }

    private static func decodeHexColor(from hex: String?) -> UIColor? {
        decodeColor(fromHex: hex)
    }

    private static func decodeColor(fromHex hex: String?) -> UIColor? {
        guard let value = hex else { return nil }
        var cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard (cleaned.count == 6 || cleaned.count == 8), let num = Int64(cleaned, radix: 16) else {
            return nil
        }
        let r = CGFloat((num >> 16) & 0xFF) / 255.0
        let g = CGFloat((num >> 8) & 0xFF) / 255.0
        let b = CGFloat(num & 0xFF) / 255.0
        let a: CGFloat = cleaned.count == 8 ? CGFloat((num >> 24) & 0xFF) / 255.0 : 1.0
        return UIColor(red: r, green: g, blue: b, alpha: a)
    }


    private func watermarkSliderRow(title: String, subTitle: String, slider: UISlider, valueLabel: UILabel) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = title
        titleLabel.textColor = textColor
        titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .black)

        let sub = UILabel()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.text = subTitle
        sub.textColor = mute
        sub.font = UIFont.systemFont(ofSize: 12, weight: .semibold)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        slider.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(titleLabel)
        row.addSubview(sub)
        row.addSubview(slider)
        row.addSubview(valueLabel)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 96),
            titleLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            titleLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            sub.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            sub.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            valueLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            valueLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            slider.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            slider.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12)
        ])
        return row
    }

    private func switchRow() -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        applyGlass(to: row, cornerRadius: 24)

        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.text = "자동 수집"
        title.textColor = textColor
        title.font = UIFont.systemFont(ofSize: 16, weight: .black)

        let sub = UILabel()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.text = "앱 실행 시 생체 데이터 수집 상태를 유지합니다."
        sub.textColor = mute
        sub.font = UIFont.systemFont(ofSize: 12, weight: .semibold)

        autoSwitch.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(title)
        row.addSubview(sub)
        row.addSubview(autoSwitch)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 70),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18),
            title.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            sub.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: autoSwitch.leadingAnchor, constant: -14),
            sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            autoSwitch.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -18),
            autoSwitch.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    @objc private func save() {
        view.endEditing(true)
        let defaults = UserDefaults.standard
        defaults.set(workerField.text ?? "", forKey: PreviewSettingsKey.workerName)
        defaults.set(employeeField.text ?? "", forKey: PreviewSettingsKey.employeeId)
        defaults.set(DashboardSyncService.shared.normalizedEndpoint(from: endpointField.text), forKey: PreviewSettingsKey.endpoint)
        let entered = Double(syncIntervalField.text ?? "") ?? Double(syncSlider.value)
        defaults.set(min(3599, max(5, entered.rounded())), forKey: PreviewSettingsKey.syncInterval)
        defaults.set(autoSwitch.isOn, forKey: PreviewSettingsKey.autoCollection)

        defaults.set(watermarkDateSwitch.isOn, forKey: PreviewSettingsKey.watermarkShowDate)
        defaults.set(watermarkAddressSwitch.isOn, forKey: PreviewSettingsKey.watermarkShowAddress)
        defaults.set(watermarkCoordinateSwitch.isOn, forKey: PreviewSettingsKey.watermarkShowCoordinate)

        let positionIndex = max(0, min(watermarkPositionSegment.selectedSegmentIndex, WatermarkPosition.allCases.count - 1))
        defaults.set(WatermarkPosition.from(index: positionIndex).rawValue, forKey: PreviewSettingsKey.watermarkPosition)

        let textColorIndex = max(0, min(watermarkTextColorSegment.selectedSegmentIndex, WatermarkTextColorPreset.allCases.count - 1))
        if usingCustomWatermarkTextColor,
           let selectedCustom = Self.encodeHex(from: watermarkTextColorWell.selectedColor ?? WatermarkTextColorPreset.red.color) {
            defaults.set("custom", forKey: PreviewSettingsKey.watermarkTextColor)
            defaults.set(selectedCustom, forKey: PreviewSettingsKey.watermarkTextColorCustom)
        } else {
            defaults.set(WatermarkTextColorPreset.from(index: textColorIndex).rawValue, forKey: PreviewSettingsKey.watermarkTextColor)
            defaults.removeObject(forKey: PreviewSettingsKey.watermarkTextColorCustom)
        }

        let bgColorIndex = max(0, min(watermarkBackgroundColorSegment.selectedSegmentIndex, WatermarkBackgroundColorPreset.allCases.count - 1))
        defaults.set(WatermarkBackgroundColorPreset.from(index: bgColorIndex).rawValue, forKey: PreviewSettingsKey.watermarkBackgroundColor)

        defaults.set(Double(watermarkFontScaleSlider.value), forKey: PreviewSettingsKey.watermarkFontScale)
        defaults.set(Double(watermarkBackgroundAlphaSlider.value), forKey: PreviewSettingsKey.watermarkBackgroundAlpha)

        PhoneWatchBridge.shared.publishCurrentSession()
        onSave?()
        dismiss(animated: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        if textField === endpointField {
            endpointField.text = DashboardSyncService.shared.normalizedEndpoint(from: endpointField.text)
        }
        return true
    }

    @objc private func keyboardFrameChanged(_ notification: Notification) {
        guard let userInfo = notification.userInfo else { return }
        let duration = userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval ?? 0.25
        let frame = (userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
        let converted = view.convert(frame, from: nil)
        let overlap = max(0, view.bounds.maxY - converted.minY)
        UIView.animate(withDuration: duration) {
            self.scrollView.contentInset.bottom = overlap + 24
            self.scrollView.verticalScrollIndicatorInsets.bottom = overlap + 24
        }
    }

    @objc private func themeModeTapped(_ sender: UIButton) {
        let mode = PreviewThemeMode.allCases[min(sender.tag, PreviewThemeMode.allCases.count - 1)]
        UserDefaults.standard.set(mode.rawValue, forKey: PreviewSettingsKey.themeMode)
        applySavedTheme()
        buildForm()
        onThemeChange?()
    }

    @objc private func themeModeSegmentChanged(_ sender: UISegmentedControl) {
        let index = max(0, min(sender.selectedSegmentIndex, PreviewThemeMode.allCases.count - 1))
        let mode = PreviewThemeMode.allCases[index]
        UserDefaults.standard.set(mode.rawValue, forKey: PreviewSettingsKey.themeMode)
        applySavedTheme()
        buildForm()
        onThemeChange?()
    }

    @objc private func openHomeLayout() {
        let modeRaw = VitAlGuardSharedStorage.loadAppMode()?.rawValue
            ?? UserDefaults.standard.string(forKey: PreviewSettingsKey.appMode)
            ?? AppMode.admin.rawValue
        let mode = AppMode(rawValue: modeRaw) ?? .admin
        let controller = HomeLayoutViewController(mode: mode)
        controller.overrideUserInterfaceStyle = savedThemeMode.interfaceStyle
        controller.onSave = { [weak self] in
            self?.onLayoutChange?()
        }
        navigationController?.pushViewController(controller, animated: true)
    }

    @objc private func close() {
        dismiss(animated: true)
    }

private func applyGlass(to view: UIView, cornerRadius: CGFloat) {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: isDarkTheme ? .systemThinMaterialDark : .systemThinMaterialLight))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.isUserInteractionEnabled = false
        blur.layer.cornerRadius = cornerRadius
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        view.insertSubview(blur, at: 0)

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: view.topAnchor),
            blur.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            blur.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        view.backgroundColor = fieldColor
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.borderColor = glassStroke.cgColor
        view.layer.borderWidth = 1.2
        view.clipsToBounds = true
    }
}

private extension UIImage {
    var cgOrientation: CGImagePropertyOrientation {
        switch imageOrientation {
        case .up:
            return .up
        case .upMirrored:
            return .upMirrored
        case .down:
            return .down
        case .downMirrored:
            return .downMirrored
        case .left:
            return .left
        case .leftMirrored:
            return .leftMirrored
        case .right:
            return .right
        case .rightMirrored:
            return .rightMirrored
        @unknown default:
            return .up
        }
    }
}
