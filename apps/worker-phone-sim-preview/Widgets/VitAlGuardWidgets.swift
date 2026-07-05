import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

struct RefreshDashboardIntent: AppIntent {
    static var title: LocalizedStringResource = "실시간 새로고침"
    static var description = IntentDescription("위젯과 실시간 현황을 새로고침합니다. 관제 저장은 Apple Watch 실측 데이터만 사용합니다.")

    func perform() async throws -> some IntentResult {
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

enum WorkerDashboardAction: String, AppEnum {
    case sos
    case callManager
    case shareLocation

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "근로자 액션")
    static var caseDisplayRepresentations: [WorkerDashboardAction: DisplayRepresentation] = [
        .sos: "SOS",
        .callManager: "관리자 호출",
        .shareLocation: "위치 공유"
    ]

    var reason: String {
        switch self {
        case .sos: return "live_activity_sos"
        case .callManager: return "live_activity_manager_call"
        case .shareLocation: return "live_activity_location_share"
        }
    }
}

struct WorkerDashboardActionIntent: AppIntent {
    static var title: LocalizedStringResource = "작업자 안전 액션"
    static var description = IntentDescription("잠금화면과 Dynamic Island에서 작업자 안전 액션 상태를 갱신합니다.")

    @Parameter(title: "액션")
    var action: WorkerDashboardAction

    init() {
        action = .sos
    }

    init(action: WorkerDashboardAction) {
        self.action = action
    }

    func perform() async throws -> some IntentResult {
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

struct VitAlGuardEntry: TimelineEntry {
    let date: Date
    let mode: AppMode
    let safetyIndex: Int
    let heartRate: String
    let spo2: String
    let steps: String
    let status: String
    let walletName: String
    let walletEmployeeId: String
    let walletQRPNGData: Data?
    let walletBarcodePNGData: Data?
}

private func watchValue(_ values: [String: Any], key: String) -> String {
    if let intValue = values[key] as? Int { return "\(intValue)" }
    if let doubleValue = values[key] as? Double { return String(format: "%.0f", doubleValue) }
    if let stringValue = values[key] as? String, !stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, stringValue != "--" {
        return stringValue
    }
    return "--"
}

private func widgetVitalsSnapshot() -> VitAlGuardEntry {
    let shared = VitAlGuardSharedStorage.loadWatchSnapshot()
    let values = shared?.values ?? [:]
    let updated = shared?.receivedAt
    let mode = VitAlGuardSharedStorage.loadAppMode() ?? .worker
    let heartRate = watchValue(values, key: "heartRate")
    let spo2 = watchValue(values, key: "spo2")
    let steps = watchValue(values, key: "steps")
    let wallet = VitAlGuardSharedStorage.loadWalletIdentity()
    let walletPayload = wallet?.payload ?? [:]
    let safetyIndex = 86
    var status = "대기"
    if heartRate == "--" && spo2 == "--" && steps == "--" {
        status = updated == nil ? "대기" : "연결 대기"
    } else {
        status = "실시간"
    }
    return VitAlGuardEntry(
        date: Date(),
        mode: mode,
        safetyIndex: safetyIndex,
        heartRate: heartRate,
        spo2: spo2,
        steps: steps,
        status: status,
        walletName: walletPayload["name"]?.isEmpty == false ? walletPayload["name"]! : "VitAlGuard ID",
        walletEmployeeId: walletPayload["employeeId"]?.isEmpty == false ? walletPayload["employeeId"]! : "사원번호 대기",
        walletQRPNGData: wallet?.qrPNGData,
        walletBarcodePNGData: wallet?.barcodePNGData
    )
}

struct VitAlGuardTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> VitAlGuardEntry {
        widgetVitalsSnapshot()
    }

    func getSnapshot(in context: Context, completion: @escaping (VitAlGuardEntry) -> Void) {
        completion(widgetVitalsSnapshot())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VitAlGuardEntry>) -> Void) {
        let entry = widgetVitalsSnapshot()
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(60))))
    }
}

struct VitAlGuardHomeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: VitAlGuardEntry

    var body: some View {
        switch family {
        case .systemSmall:
            small
        case .systemMedium:
            medium
        case .systemLarge:
            large
        case .accessoryRectangular:
            accessory
        default:
            medium
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 8) {
            BrandRow(compact: true)
            Text(entry.status == "대기" ? "Watch 데이터 대기" : "생체정보")
                .font(.system(size: 14, weight: .black))
            MetricLine(title: "심박", value: entry.heartRate == "--" ? "--" : "\(entry.heartRate)bpm", color: .red)
            MetricLine(title: "SpO₂", value: entry.spo2 == "--" ? "--" : "\(entry.spo2)%", color: .blue)
            MetricLine(title: "걸음", value: entry.steps == "--" ? "--" : "\(entry.steps)보", color: .green)
            Text(entry.status)
                .font(.system(size: 11, weight: .black))
                .foregroundStyle(entry.status == "실시간" ? .green : .orange)
                .padding(.top, 2)
            Spacer(minLength: 0)
            Text("VitAlGuard 생체정보")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .widgetBackground()
    }

    private var medium: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                BrandRow(compact: false)
                Text("작업 안전지수")
                    .font(.system(size: 14, weight: .black))
                Text("\(entry.safetyIndex)")
                    .font(.system(size: 42, weight: .black))
                Text(entry.status)
                    .font(.system(size: 12, weight: .black))
                    .foregroundStyle(.green)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                MetricLine(title: "심박", value: entry.heartRate == "--" ? "--" : "\(entry.heartRate)bpm", color: .red)
                MetricLine(title: "SpO₂", value: entry.spo2 == "--" ? "--" : "\(entry.spo2)%", color: .blue)
                MetricLine(title: "걸음", value: entry.steps == "--" ? "--" : "\(entry.steps)보", color: .green)
                MetricLine(title: "위젯", value: "실시간", color: .orange)
                Button(intent: RefreshDashboardIntent()) {
                    Label("새로고침", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
        }
        .widgetBackground()
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 14) {
            BrandRow(compact: false)
            HStack(alignment: .firstTextBaseline) {
                Text("\(entry.safetyIndex)")
                    .font(.system(size: 58, weight: .black))
                Text("작업 안전지수")
                    .font(.system(size: 16, weight: .black))
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                MetricCard(title: "심박", value: entry.heartRate, unit: entry.heartRate == "--" ? "" : "bpm", color: .red)
                MetricCard(title: "SpO₂", value: entry.spo2, unit: entry.spo2 == "--" ? "" : "%", color: .blue)
                MetricCard(title: "걸음", value: entry.steps, unit: entry.steps == "--" ? "" : "보", color: .green)
                MetricCard(title: "상태", value: entry.status, unit: "", color: .orange)
            }
            Button(intent: RefreshDashboardIntent()) {
                Label("웹 관제 대시보드 실시간 업데이트", systemImage: "arrow.clockwise")
                    .font(.system(size: 13, weight: .black))
            }
            .buttonStyle(.borderedProminent)
        }
        .widgetBackground()
    }

    private var accessory: some View {
        HStack {
            BrandLogo(size: 20)
            Text("안전 \(entry.safetyIndex) · HR \(entry.heartRate)")
                .font(.system(size: 13, weight: .black))
        }
    }
}

struct VitAlGuardLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VitAlGuardActivityAttributes.self) { context in
            LiveActivityLockView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.86))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
                DynamicIsland {
                    DynamicIslandExpandedRegion(.leading) {
                    HStack(alignment: .top) {
                        LiveActivityLogo(size: 42)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 2)
                    .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: RefreshDashboardIntent()) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .black))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .controlSize(.mini)
                }
                DynamicIslandExpandedRegion(.center) {
                    LiveActivitySummary(state: context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.mode == AppMode.admin.rawValue {
                        SafetyLightRows()
                    } else {
                        WorkerActionButtons()
                    }
            }
        } compactLeading: {
                LiveActivityLogo(size: 24)
            } compactTrailing: {
                Button(intent: RefreshDashboardIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .black))
                }
                .buttonStyle(.plain)
                .controlSize(.mini)
            } minimal: {
                LiveActivityLogo(size: 24)
            }
        }
    }
}

struct VitAlGuardWalletWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: VitAlGuardEntry

    var body: some View {
        switch family {
        case .systemSmall:
            small
        case .systemMedium:
            medium
        case .systemLarge:
            large
        default:
            medium
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 8) {
            BrandRow(compact: true)
            Text(entry.walletName)
                .font(.system(size: 14, weight: .black))
                .lineLimit(1)
            Text(entry.walletEmployeeId)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let qr = CodeImage(data: entry.walletQRPNGData) {
                qr
                    .frame(maxWidth: .infinity, maxHeight: 72)
                    .padding(6)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                EmptyCodePlaceholder(title: "QR 대기")
            }
        }
        .widgetBackground()
    }

    private var medium: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                BrandRow(compact: false)
                Text("사원증 코드")
                    .font(.system(size: 15, weight: .black))
                Text(entry.walletName)
                    .font(.system(size: 14, weight: .black))
                    .lineLimit(1)
                Text(entry.walletEmployeeId)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let barcode = CodeImage(data: entry.walletBarcodePNGData) {
                    barcode
                        .frame(height: 38)
                        .padding(5)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            Spacer(minLength: 0)
            if let qr = CodeImage(data: entry.walletQRPNGData) {
                qr
                    .frame(width: 108, height: 108)
                    .padding(8)
                    .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                EmptyCodePlaceholder(title: "QR 생성 필요")
                    .frame(width: 116)
            }
        }
        .widgetBackground()
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 12) {
            BrandRow(compact: false)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("VitAlGuard 사원증")
                        .font(.system(size: 18, weight: .black))
                    Text("\(entry.walletName) · \(entry.walletEmployeeId)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "wallet.pass.fill")
                    .font(.system(size: 24, weight: .black))
                    .foregroundStyle(.orange)
            }
            if let qr = CodeImage(data: entry.walletQRPNGData) {
                qr
                    .frame(maxWidth: .infinity, maxHeight: 170)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            } else {
                EmptyCodePlaceholder(title: "iPhone 앱에서 ID 정보 입력 / QR 생성")
                    .frame(maxWidth: .infinity, minHeight: 170)
            }
            if let barcode = CodeImage(data: entry.walletBarcodePNGData) {
                barcode
                    .frame(height: 52)
                    .padding(7)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .widgetBackground()
    }
}

func CodeImage(data: Data?) -> Image? {
    guard let data, let image = UIImage(data: data) else { return nil }
    return Image(uiImage: image)
}

struct EmptyCodePlaceholder: View {
    let title: String

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: "qrcode")
                .font(.system(size: 26, weight: .black))
            Text(title)
                .font(.system(size: 11, weight: .black))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(10)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct LiveActivityLockView: View {
    let state: VitAlGuardActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                BrandRow(compact: true)
                Spacer()
                Button(intent: RefreshDashboardIntent()) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .controlSize(.small)
                .imageScale(.small)
            }
            LiveActivitySummary(state: state)
            if state.mode == AppMode.admin.rawValue {
                SafetyLightRows()
            } else {
                WorkerActionButtons()
            }
        }
        .padding()
    }
}

struct LiveActivitySummary: View {
    let state: VitAlGuardActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.title)
                .font(.system(size: 16, weight: .black))
            Text(state.status)
                .font(.system(size: 14, weight: .black))
                .foregroundStyle(state.mode == AppMode.admin.rawValue ? .red : .green)
            Text(state.detail)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}

struct SafetyLightRows: View {
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                SafetyLightRow(title: "현장 기상", state: "대기", color: .gray, compact: true)
                SafetyLightRow(title: "작업자", state: "대기", color: .gray, compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                SafetyLightRow(title: "가스 감지", state: "위험", color: .red, compact: true)
                SafetyLightRow(title: "AED", state: "위험", color: .red, compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }
}

struct WorkerActionButtons: View {
    var body: some View {
        HStack(spacing: 8) {
            Button(intent: WorkerDashboardActionIntent(action: .sos)) { Text("SOS") }
            Button(intent: WorkerDashboardActionIntent(action: .callManager)) { Text("관리자 호출") }
            Button(intent: WorkerDashboardActionIntent(action: .shareLocation)) { Text("위치 공유") }
        }
        .buttonStyle(.bordered)
        .font(.system(size: 12, weight: .black))
    }
}

struct SafetyLightRow: View {
    let title: String
    let state: String
    let color: Color
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: compact ? 10 : 11, weight: .black))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Circle().fill(color).frame(width: 7, height: 7)
            Text(state)
                .font(.system(size: compact ? 10 : 11, weight: .black))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

struct BrandLogo: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var logoAssetName: String {
        colorScheme == .dark ? "vitalguard-logo-dark" : "vitalguard-logo-light"
    }

    var body: some View {
        Image(logoAssetName, bundle: .main)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFill()
        .frame(width: size, height: size)
        .background(colorScheme == .dark ? Color.black : Color.white)
        .clipShape(RoundedRectangle(cornerRadius: max(6, size * 0.24), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: max(6, size * 0.24), style: .continuous)
                .stroke(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.0), lineWidth: 0.5)
        )
        .unredacted()
        .accessibilityLabel("VitAlGuard 로고")
    }
}

struct LiveActivityLogo: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var logoAssetName: String {
        colorScheme == .dark ? "vitalguard-logo-dark" : "vitalguard-logo-light"
    }

    var body: some View {
        Image(logoAssetName, bundle: .main)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .padding(size * 0.08)
            .frame(width: size, height: size)
            .background(colorScheme == .dark ? Color.black : Color.white)
            .clipShape(RoundedRectangle(cornerRadius: max(7, size * 0.22), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: max(7, size * 0.22), style: .continuous)
                    .stroke(Color.white.opacity(colorScheme == .dark ? 0.22 : 0.0), lineWidth: 0.6)
            )
            .unredacted()
            .accessibilityLabel("VitAlGuard 로고")
    }
}

struct BrandRow: View {
    let compact: Bool

    var body: some View {
        HStack(spacing: 7) {
            BrandLogo(size: compact ? 22 : 28)
            Text("VitAlGuard")
                .font(.system(size: compact ? 13 : 16, weight: .black))
        }
    }
}

struct MetricLine: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        HStack {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.system(size: 12, weight: .black))
            Spacer()
            Text(value).font(.system(size: 13, weight: .black))
        }
    }
}

struct MetricCard: View {
    let title: String
    let value: String
    let unit: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title).font(.system(size: 12, weight: .black))
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 22, weight: .black))
                Text(unit).font(.system(size: 11, weight: .black)).foregroundStyle(color)
            }
        }
        .padding(10)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    func widgetBackground() -> some View {
        padding()
            .containerBackground(for: .widget) {
                LinearGradient(
                    colors: [Color.black, Color(red: 0.13, green: 0.13, blue: 0.14)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .foregroundStyle(.white)
    }
}

struct VitAlGuardHomeWidget: Widget {
    let kind = "VitAlGuardHomeWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: VitAlGuardTimelineProvider()) { entry in
            VitAlGuardHomeWidgetView(entry: entry)
        }
        .configurationDisplayName("VitAlGuard 생체정보")
        .description("Watch 및 iPhone 생체 데이터와 작업 안전 상태를 홈 화면에서 확인합니다.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
    }
}

struct VitAlGuardWalletWidget: Widget {
    let kind = "VitAlGuardWalletWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: VitAlGuardTimelineProvider()) { entry in
            VitAlGuardWalletWidgetView(entry: entry)
        }
        .configurationDisplayName("VitAlGuard 사원증")
        .description("iPhone 앱에서 생성한 사원증 QR코드와 바코드를 홈 화면에서 확인합니다.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct VitAlGuardWidgetBundle: WidgetBundle {
    var body: some Widget {
        VitAlGuardHomeWidget()
        VitAlGuardWalletWidget()
        VitAlGuardLiveActivityWidget()
    }
}
