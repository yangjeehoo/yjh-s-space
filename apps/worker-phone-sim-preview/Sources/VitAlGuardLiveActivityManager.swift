import ActivityKit
import Foundation

@available(iOS 16.2, *)
final class VitAlGuardLiveActivityManager {
    static let shared = VitAlGuardLiveActivityManager()
    private var activity: Activity<VitAlGuardActivityAttributes>?

    private init() {}

    func refresh(loginId: String, mode: AppMode) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = contentState(loginId: loginId, mode: mode)
        Task {
            if let activity {
                await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)))
                return
            }
            do {
                activity = try Activity.request(
                    attributes: VitAlGuardActivityAttributes(userId: loginId.isEmpty ? "vitalguard" : loginId),
                    content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)),
                    pushType: nil
                )
            } catch {
                print("VitAlGuard live activity request failed: \(error.localizedDescription)")
            }
        }
    }

    func end() {
        guard let activity else { return }
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        self.activity = nil
    }

    private func contentState(loginId: String, mode: AppMode) -> VitAlGuardActivityAttributes.ContentState {
        switch mode {
        case .admin:
            return .init(
                mode: mode.rawValue,
                title: "현장 통합 안전 신호등",
                status: "종합 위험",
                detail: "현장 기상 대기 · 작업자 대기 · 가스 감지 위험 · AED 위험",
                safetyIndex: 68,
                updatedAt: Date()
            )
        case .worker:
            return .init(
                mode: mode.rawValue,
                title: "작업 안전지수",
                status: "86 정상",
                detail: "SOS · 관리자 호출 · 위치 공유",
                safetyIndex: 86,
                updatedAt: Date()
            )
        }
    }
}
