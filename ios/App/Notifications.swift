import Foundation
import UserNotifications
import CompanionCore

final class NotificationCoordinator: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationCoordinator()
    private let center = UNUserNotificationCenter.current()
    private var lastBadgeCount: Int?
    /// Set by `Session`; kept as an id-only value so the notification layer
    /// does not know about SwiftUI navigation or mutable fleet state.
    var responseHandler: ((PhoneAlert, Bool) -> Void)?

    private override init() {
        super.init()
        center.delegate = self
        let review = UNNotificationAction(identifier: "review", title: String(localized: "Review and approve"), options: [.foreground, .authenticationRequired])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "OPENMAUS_APPROVAL", actions: [review], intentIdentifiers: [])
        ])
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) == true
    }

    func deliver(_ notification: NotificationFrame, sequence: Int?, pairing: String) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        content.categoryIdentifier = notification.kind == "approval" ? "OPENMAUS_APPROVAL" : "OPENMAUS_UPDATE"
        content.threadIdentifier = notification.threadId
        content.userInfo = [
            "threadId": notification.threadId,
            "botId": notification.botId,
            "kind": notification.kind,
            "pairing": pairing,
        ]
        if notification.isBlocking { content.interruptionLevel = .timeSensitive }

        // A replay after a short disconnect must reconcile a missed alert,
        // but a repeated frame must not draw it twice.
        let identifier = "openmaus.\(notification.threadId).\(sequence.map(String.init) ?? notification.title)"
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    @MainActor
    func updateBriefing(_ session: Session, enabling: Bool = false) async throws {
        let key = "dingy.briefing"
        guard enabling || UserDefaults.standard.bool(forKey: key) else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Daily briefing")
        if session.status == .live {
            let active = session.state.bots.filter { $0.hidden != true && Chat.bot($0).busy }.count
            let pending = session.state.pendingApprovals.count
            let done = session.workspace.data.items.filter { $0.completed.map(Calendar.current.isDateInToday) == true }.count
            let date = Date.now.formatted(date: .abbreviated, time: .shortened)
            content.body = String(localized: "Last update \(date) · \(active) working · \(pending) approvals · \(done) completed that day")
        } else {
            content.body = String(localized: "Review agent activity, approvals and today’s board.")
        }
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: 9, minute: 0), repeats: true)
        try await center.add(UNNotificationRequest(identifier: key, content: content, trigger: trigger))
        if enabling { UserDefaults.standard.set(true, forKey: key) }
    }

    func removeBriefing() {
        UserDefaults.standard.removeObject(forKey: "dingy.briefing")
        center.removePendingNotificationRequests(withIdentifiers: ["dingy.briefing"])
        center.removeDeliveredNotifications(withIdentifiers: ["dingy.briefing"])
    }

    func setBadge(_ count: Int) {
        let count = max(0, count)
        guard count != lastBadgeCount else { return }
        lastBadgeCount = count
        center.setBadgeCount(count) { [weak self] error in
            if error != nil {
                DispatchQueue.main.async { self?.lastBadgeCount = nil }
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.identifier == "dingy.briefing" {
            Task { @MainActor in OperationRouter.shared.route = .dashboard }
        } else if let alert = PhoneAlert(payload: response.notification.request.content.userInfo) {
            responseHandler?(alert, response.actionIdentifier == "review")
        }
        completionHandler()
    }
}
