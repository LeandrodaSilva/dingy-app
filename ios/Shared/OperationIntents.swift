import AppIntents
import Combine
import Foundation

enum OperationRoute: String, Identifiable {
    case dashboard, newTask
    var id: String { rawValue }
}

@MainActor
final class OperationRouter: ObservableObject {
    static let shared = OperationRouter()
    @Published var route: OperationRoute?
}

struct NewWorkIntent: AppIntent {
    static var title: LocalizedStringResource = "New workflow task"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor
    func perform() async throws -> some IntentResult {
        OperationRouter.shared.route = .newTask
        return .result()
    }
}

struct OperationsIntent: AppIntent {
    static var title: LocalizedStringResource = "Open operations"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor
    func perform() async throws -> some IntentResult {
        OperationRouter.shared.route = .dashboard
        return .result()
    }
}
