import Foundation
import VaultCore
#if canImport(UserNotifications)
    // UNUserNotificationCenter 계열은 아직 Sendable로 선언되지 않았습니다.
    // 센터는 시스템 싱글턴을 그때그때 조회하고, 델리게이트는 잠금 없이
    // 콜백만 보관하므로 @preconcurrency로 격리 경고를 낮춥니다.
    @preconcurrency import UserNotifications
#endif

/// 플랫폼에 맞는 구독 알림 스케줄러를 만듭니다(미지원 환경에서는 Noop).
public func makeSubscriptionNotificationScheduler() -> any SubscriptionNotificationScheduling {
    #if canImport(UserNotifications)
        UserNotificationSubscriptionScheduler()
    #else
        NoopSubscriptionNotificationScheduler()
    #endif
}

#if canImport(UserNotifications)
    /// `UNUserNotificationCenter` 기반 구독 알림 스케줄러입니다.
    ///
    /// 알림에는 "내일 다시 알림" 액션이 붙습니다. 액션 처리는
    /// `SubscriptionNotificationDelegate`를 앱이 설치해 연결하세요.
    public struct UserNotificationSubscriptionScheduler: SubscriptionNotificationScheduling {
        public init() {}

        public func requestAuthorization() async throws -> Bool {
            await registerCategory()
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        }

        public func replaceSubscriptionNotifications(
            _ requests: [SubscriptionNotificationRequest]
        ) async throws {
            await registerCategory()
            await removeExistingSubscriptionNotifications()
            for request in requests {
                try await UNUserNotificationCenter.current().add(
                    notificationRequest(for: request)
                )
            }
        }

        public func cancelSubscriptionNotifications() async throws {
            await removeExistingSubscriptionNotifications()
        }

        /// 기존 카테고리를 지우지 않고 구독 카테고리만 합칩니다.
        private func registerCategory() async {
            let snoozeAction = UNNotificationAction(
                identifier: SubscriptionNotificationRequest.snoozeActionIdentifier,
                title: "내일 다시 알림",
                options: []
            )
            let category = UNNotificationCategory(
                identifier: SubscriptionNotificationRequest.categoryIdentifier,
                actions: [snoozeAction],
                intentIdentifiers: [],
                options: []
            )
            let center = UNUserNotificationCenter.current()
            var categories = await center.notificationCategories()
            categories = categories.filter {
                $0.identifier != SubscriptionNotificationRequest.categoryIdentifier
            }
            categories.insert(category)
            center.setNotificationCategories(categories)
        }

        private func removeExistingSubscriptionNotifications() async {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            let prefix = SubscriptionNotificationRequest.identifierPrefix
            center.removePendingNotificationRequests(
                withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
            )
            center.removeDeliveredNotifications(
                withIdentifiers: delivered.map(\.request.identifier)
                    .filter { $0.hasPrefix(prefix) }
            )
        }

        private func notificationRequest(
            for request: SubscriptionNotificationRequest
        ) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.title = request.title
            content.body = request.body
            content.sound = .default
            content.categoryIdentifier = SubscriptionNotificationRequest.categoryIdentifier
            content.threadIdentifier = SubscriptionNotificationRequest.categoryIdentifier
            content.userInfo = ["subscriptionAlertKind": request.kind.rawValue]

            let trigger: UNNotificationTrigger
            if let fireDate = request.fireDate, fireDate > Date() {
                let components = Calendar.current.dateComponents(
                    [.year, .month, .day, .hour, .minute, .second],
                    from: fireDate
                )
                trigger = UNCalendarNotificationTrigger(
                    dateMatching: components,
                    repeats: false
                )
            } else {
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            }
            return UNNotificationRequest(
                identifier: request.id,
                content: content,
                trigger: trigger
            )
        }
    }

    /// 구독 알림 액션을 앱 로직으로 연결하는 델리게이트입니다.
    ///
    /// 앱 시작 시 한 번 만들어 보관하고 `install()`을 호출하세요.
    /// "내일 다시 알림"은 `onSnoozeTomorrow`, 알림 본문 탭은 `onOpen`으로 갑니다.
    public final class SubscriptionNotificationDelegate: NSObject, @unchecked Sendable {
        private let onSnoozeTomorrow: @Sendable () async -> Void
        private let onOpen: @Sendable () async -> Void

        public init(
            onSnoozeTomorrow: @escaping @Sendable () async -> Void,
            onOpen: @escaping @Sendable () async -> Void = {}
        ) {
            self.onSnoozeTomorrow = onSnoozeTomorrow
            self.onOpen = onOpen
            super.init()
        }

        /// 알림 센터 델리게이트로 설치합니다. 객체는 앱이 계속 보관해야 합니다.
        public func install() {
            UNUserNotificationCenter.current().delegate = self
        }

        public func userNotificationCenter(
            _: UNUserNotificationCenter,
            willPresent _: UNNotification,
            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
        ) {
            completionHandler([.banner, .sound, .list])
        }

        public func userNotificationCenter(
            _: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse,
            withCompletionHandler completionHandler: @escaping () -> Void
        ) {
            let actionIdentifier = response.actionIdentifier
            let onSnoozeTomorrow = onSnoozeTomorrow
            let onOpen = onOpen
            let completionBox = SendableBox(completionHandler)
            Task {
                let snoozeID = SubscriptionNotificationRequest.snoozeActionIdentifier
                if actionIdentifier == snoozeID {
                    await onSnoozeTomorrow()
                } else if actionIdentifier == UNNotificationDefaultActionIdentifier {
                    await onOpen()
                }
                completionBox.value()
            }
        }
    }

    extension SubscriptionNotificationDelegate: UNUserNotificationCenterDelegate {}

    /// `@Sendable`이 아닌 완료 핸들러를 `Task`로 넘기기 위한 박스입니다.
    ///
    /// 알림 센터 완료 핸들러는 프레임워크가 스레드 안전하게 호출할 수
    /// 있는 값이라, 캡처 자체는 안전합니다.
    private final class SendableBox<Value>: @unchecked Sendable {
        let value: Value

        init(_ value: Value) {
            self.value = value
        }
    }
#endif
