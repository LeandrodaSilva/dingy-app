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
    @Published private(set) var changing = false
    private var generation = UUID()
    private var pendingPresence: Bool?
    private var registering: String?
    weak var session: Session?
    var token: String? { didSet { sync() } }
    private var registered: String?
    private var awayConfirmed = false
    private var failureAlerts = false
    private var request: Task<Void, Never>?
    private var presence: Task<Void, Never>?

    static func tag(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func deactivate() {
        generation = UUID()
        request?.cancel()
        request = nil
        presence?.cancel()
        presence = nil
        pendingPresence = nil
        registering = nil
        changing = false
        enabled = false
        registered = nil
        awayConfirmed = false
        failureAlerts = false
        status = ""
    }

    func activate(_ id: String) {
        deactivate()
        enabled = UserDefaults.standard.bool(forKey: "push." + Self.tag(id))
        if enabled { UIApplication.shared.registerForRemoteNotifications() }
    }

    func setEnabled(_ value: Bool) async {
        guard !changing, value != enabled, let session, let client = session.client,
              session.phoneCredentialTransportIsProtected else { return }
        let ticket = generation
        changing = true
        defer { if generation == ticket { changing = false } }
        let id = client.connection.id
        if value {
            await session.enableNotifications()
            guard [.authorized, .provisional, .ephemeral].contains(session.notificationAuthorization) else { return }
        } else {
            await request?.value
            guard generation == ticket, session.accepts(client) else { return }
            do { try await client.unregisterPush() }
            catch {
                if generation == ticket, session.accepts(client) { status = "Reconnect to remove this registration." }
                return
            }
        }
        guard generation == ticket, session.accepts(client) else { return }
        UserDefaults.standard.set(value, forKey: "push." + Self.tag(id))
        activate(id)
        sync()
    }

    func sync() {
        guard enabled, !changing, let session, session.status == .live, let client = session.client else { return }
        guard session.phoneCredentialTransportIsProtected else {
            status = "Connect over HTTPS or Tailscale to register for push."
            return
        }
        guard let token else { UIApplication.shared.registerForRemoteNotifications(); return }
        let tag = Self.tag(client.connection.id)
        guard registered != tag + token, registering != tag + token else { return }
        if registering != nil { return }
        registering = tag + token
        registered = nil
        let ticket = generation
        request = Task {
            defer {
                if ticket == generation {
                    registering = nil
                    request = nil
                    if self.token != token { sync() }
                }
            }
            do {
                let sandbox = Bundle.main.object(forInfoDictionaryKey: "PushEnvironment") as? String == "development"
                let result = try await client.registerPush(token: token, sandbox: sandbox, pairing: tag)
                guard generation == ticket, enabled, session.accepts(client), self.token == token else { return }
                switch (result.push, result.relay) {
                case ("on", "registered"):
                    registered = tag + token
                    failureAlerts = result.failureAlerts
                    away(UIApplication.shared.applicationState == .background)
                    status = "Registered with the notification relay."
                case ("no-account", _): status = "The computer needs a push relay account."
                case ("off", _): status = "Push is disabled on this computer."
                default: status = "The relay has not confirmed registration yet."
                }
            } catch {
                if generation == ticket, session.accepts(client) { status = "Registration failed. Reconnect to retry." }
            }
        }
    }

    func handlesInBackground(_ frame: NotificationFrame) -> Bool {
        guard enabled, registered != nil, awayConfirmed else { return false }
        if ["routine-failed", "turn-failed"].contains(frame.kind) { return failureAlerts }
        return ["approval", "question", "sign-in", "done"].contains(frame.kind)
    }

    func away(_ value: Bool) {
        if !value { awayConfirmed = false }
        guard enabled, registered != nil, session?.phoneCredentialTransportIsProtected == true else { return }
        pendingPresence = value
        guard presence == nil else { return }
        let ticket = generation
        presence = Task {
            defer { if generation == ticket { presence = nil } }
            while ticket == generation, let desired = pendingPresence,
                  let session, let client = session.client, session.phoneCredentialTransportIsProtected {
                pendingPresence = nil
                do {
                    try await client.pushPresence(away: desired)
                    guard ticket == generation, session.accepts(client) else { return }
                    awayConfirmed = desired && pendingPresence != false && UIApplication.shared.applicationState == .background
                } catch {
                    guard ticket == generation else { return }
                    awayConfirmed = false
                }
            }
        }
    }
}

extension Session {
    func verifyOwner(_ reason: String) async -> Bool {
        guard let client else { return false }
        let context = LAContext()
        do {
            let verified = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard verified, accepts(client) else { return false }
            workspace.change { $0.record("Authenticated · " + reason) }
            return true
        } catch {
            guard accepts(client) else { return false }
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
                        guard session.accepts(client) else { return }
                        try await client.revokeSession(device.id)
                        guard session.accepts(client) else { return }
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
            guard session.accepts(client) else { return }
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
