import CompanionCore
import CryptoKit
import LocalAuthentication
import SwiftUI
import UIKit

@MainActor
final class MobileDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        PhonePush.shared.token = token.map { String(format: "%02x", $0) }.joined()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PhonePush.shared.status = "Apple could not register this device. Check the build’s push entitlement."
    }
}

@MainActor
final class PhonePush: ObservableObject {
    static let shared = PhonePush()
    @Published var status = ""
    @Published private(set) var enabled = false
    weak var session: Session?
    var token: String? { didSet { sync() } }
    private var registered: String?
    private var awayConfirmed = false
    private var request: Task<Void, Never>?
    private var presence: Task<Void, Never>?

    static func tag(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func activate(_ id: String) {
        request?.cancel()
        registered = nil
        awayConfirmed = false
        status = ""
        enabled = UserDefaults.standard.bool(forKey: "push." + Self.tag(id))
        if enabled { UIApplication.shared.registerForRemoteNotifications() }
    }

    func setEnabled(_ value: Bool) async {
        guard let session, let client = session.client else { return }
        let id = client.connection.id
        if value {
            await session.enableNotifications()
            guard session.connection?.id == id,
                  [.authorized, .provisional, .ephemeral].contains(session.notificationAuthorization) else { return }
        } else {
            request?.cancel()
            do { try await client.unregisterPush() }
            catch { status = "Reconnect to remove this registration."; return }
        }
        UserDefaults.standard.set(value, forKey: "push." + Self.tag(id))
        guard session.connection?.id == id else { return }
        activate(id)
        sync()
    }

    func sync() {
        guard enabled, let session, session.status == .live, let client = session.client else { return }
        guard session.phoneCredentialTransportIsProtected else {
            status = "Connect over HTTPS or Tailscale to register for push."
            return
        }
        guard let token else { UIApplication.shared.registerForRemoteNotifications(); return }
        let tag = Self.tag(client.connection.id)
        guard registered != tag + token else { return }
        request?.cancel()
        request = Task {
            do {
                let sandbox = Bundle.main.object(forInfoDictionaryKey: "PushEnvironment") as? String == "development"
                let result = try await client.registerPush(token: token, sandbox: sandbox, pairing: tag)
                guard !Task.isCancelled, self.enabled, session.connection?.id == client.connection.id else { return }
                switch (result.push, result.relay) {
                case ("on", "registered"):
                    registered = tag + token
                    status = "Registered with the notification relay."
                case ("no-account", _): status = "The computer needs a push relay account."
                case ("off", _): status = "Push is disabled on this computer."
                default: status = "The relay has not confirmed registration yet."
                }
            } catch {
                if !Task.isCancelled { status = "Registration failed. Reconnect to retry." }
            }
        }
    }

    func handlesInBackground(_ frame: NotificationFrame) -> Bool {
        enabled && registered != nil && awayConfirmed &&
            ["approval", "question", "sign-in", "done", "routine-failed", "turn-failed"].contains(frame.kind)
    }

    func away(_ value: Bool) {
        if !value { awayConfirmed = false }
        guard enabled, let client = session?.client else { return }
        let previous = presence
        presence = Task {
            await previous?.value
            do {
                try await client.pushPresence(away: value)
                if client.connection.id == session?.connection?.id {
                    awayConfirmed = value && UIApplication.shared.applicationState == .background
                }
            } catch { awayConfirmed = false }
        }
    }
}

extension Session {
    func verifyOwner(_ reason: String) async -> Bool {
        guard let id = connection?.id else { return false }
        let context = LAContext()
        do {
            let verified = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard verified, !Task.isCancelled, connection?.id == id else { return false }
            workspace.change { $0.record("Authenticated · " + reason) }
            return true
        } catch {
            actionError = "Authentication required. No change was made."
            return false
        }
    }
}

struct DeviceAccessView: View {
    @EnvironmentObject private var session: Session
    @State private var devices = [PairedSessions.Device]()
    @State private var selected: PairedSessions.Device?
    @State private var error: String?
    var body: some View {
        List {
            if let error { Text(error) }
            if devices.isEmpty && error == nil { Text("No other sessions found.") }
            ForEach(devices) { device in
                VStack(alignment: .leading) {
                    Text(device.label)
                    Text(Date(timeIntervalSince1970: device.lastSeenAt / 1000), style: .relative).font(.caption)
                    Button("Revoke access", role: .destructive) { selected = device }
                }
            }
        }
        .navigationTitle("Other sessions")
        .task(id: session.connection?.id) { await refresh() }
        .confirmationDialog("Revoke this session?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), presenting: selected) { device in
            Button("Revoke \(device.label)", role: .destructive) {
                Task {
                    guard let client = session.client, await session.verifyOwner("Revoke access for \(device.label)") else { return }
                    do {
                        let fresh = try await client.pairedSessions()
                        guard fresh.current != device.id, fresh.sessions.contains(where: { $0.id == device.id }) else { return }
                        guard client.connection.id == session.connection?.id else { return }
                        try await client.revokeSession(device.id)
                        guard client.connection.id == session.connection?.id else { return }
                        session.workspace.change { $0.record("Session revoked") }
                        await refresh()
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func refresh() async {
        devices = []
        error = nil
        guard let client = session.client else { return }
        do {
            let result = try await client.pairedSessions()
            guard !Task.isCancelled, client.connection.id == session.connection?.id else { return }
            devices = result.sessions.filter { $0.id != result.current }
        } catch { self.error = error.localizedDescription }
    }
}

struct PermissionReview: Identifiable {
    let id = UUID()
    let chat: Chat
    let card: OptionCard
    let choice: String
    let connectionID: String
}

struct AgentPermissionsView: View {
    @EnvironmentObject private var session: Session
    @State private var busy = false

    var body: some View {
        List {
            ForEach(session.state.bots.filter { $0.hidden != true }) { bot in
                Section {
                    LabeledContent("Approval mode", value: bot.approvalMode ?? (bot.autoApprove == true ? "auto" : "ask"))
                    if (bot.alwaysAllow ?? []).isEmpty { Text("No remembered tools").foregroundStyle(.secondary) }
                    ForEach(bot.alwaysAllow ?? [], id: \.self) { key in
                        Button("Revoke \(key)", role: .destructive) {
                            busy = true
                            Task {
                                defer { busy = false }
                                await session.revokeGrant(bot: bot, key: key)
                            }
                        }.disabled(busy)
                    }
                } header: { Text(bot.name) }
            }
            if let error = session.actionError { Text(error).foregroundStyle(.red) }
        }.navigationTitle("Remembered tools")
    }
}
