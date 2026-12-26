import Combine
import Foundation
import MetricKit
import SwiftUI
import UIKit

final class DeviceHealth: NSObject, MXMetricManagerSubscriber {
    static let shared = DeviceHealth()

    func start() {
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        guard let latest = payloads.max(by: { $0.timeStampEnd < $1.timeStampEnd }) else { return }
        let defaults = UserDefaults.standard
        defaults.set(latest.cpuMetrics?.cumulativeCPUTime.converted(to: .seconds).value, forKey: "health.cpu")
        defaults.set(latest.memoryMetrics?.peakMemoryUsage.converted(to: .megabytes).value, forKey: "health.memory")
        defaults.set(latest.timeStampEnd.timeIntervalSince1970, forKey: "health.end")
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let defaults = UserDefaults.standard
        for payload in payloads {
            defaults.set(defaults.integer(forKey: "health.hangs") + (payload.hangDiagnostics?.count ?? 0), forKey: "health.hangs")
            defaults.set(defaults.integer(forKey: "health.crashes") + (payload.crashDiagnostics?.count ?? 0), forKey: "health.crashes")
        }
    }
}

struct DeviceHealthView: View {
    @AppStorage("health.cpu") private var cpu = -1.0
    @AppStorage("health.memory") private var memory = -1.0
    @AppStorage("health.end") private var end = 0.0
    @AppStorage("health.hangs") private var hangs = 0
    @AppStorage("health.crashes") private var crashes = 0
    @State private var thermal = ProcessInfo.processInfo.thermalState
    @State private var battery = UIDevice.current.batteryLevel
    @State private var previouslyMonitoring = false
    @Environment(\.conservePower) private var conserving

    var body: some View {
        Form {
            Section("Now") {
                LabeledContent("Thermal state", value: thermalName)
                LabeledContent("Reduced activity", value: conserving ? "On" : "Off")
                if battery >= 0 { LabeledContent("Device battery", value: battery.formatted(.percent)) }
            }
            Section {
                if end > 0 {
                    LabeledContent("Period ending", value: Date(timeIntervalSince1970: end).formatted())
                    if cpu >= 0 { LabeledContent("CPU time", value: "\(Int(cpu)) s") }
                    if memory >= 0 { LabeledContent("Peak memory", value: "\(Int(memory)) MB") }
                } else { Text("Waiting for the first daily report from iOS.") }
                LabeledContent("Hang reports", value: String(hangs))
                LabeledContent("Crash reports", value: String(crashes))
            } header: {
                Text("MetricKit")
            } footer: {
                Text("CPU and memory cover the last report. Diagnostic counts accumulate on this device. No report is uploaded.")
            }
        }
        .navigationTitle("Device health")
        .onAppear {
            previouslyMonitoring = UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled = true
            battery = UIDevice.current.batteryLevel
        }
        .onDisappear { UIDevice.current.isBatteryMonitoringEnabled = previouslyMonitoring }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            battery = UIDevice.current.batteryLevel
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in thermal = ProcessInfo.processInfo.thermalState }
    }

    private var thermalName: String {
        switch thermal {
        case .nominal: return String(localized: "Normal")
        case .fair: return String(localized: "Warm")
        case .serious: return String(localized: "Serious")
        case .critical: return String(localized: "Critical")
        @unknown default: return String(localized: "Unknown")
        }
    }
}
