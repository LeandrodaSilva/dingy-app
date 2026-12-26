import CompanionCore
import SwiftUI

struct BudgetView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var store: MobileStore
    @State private var original: SpendingLimits?
    @State private var limits: SpendingLimits?
    @State private var models = [String]()
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(.red) }
            if let limits {
                Section {
                    Picker("Stop new work", selection: Binding(get: { limits.savedStops }, set: { self.limits?.savedStops = $0 })) {
                        Text("Unattended only").tag("unattended")
                        Text("Everything").tag("everything")
                    }
                    if original?.stops != original?.savedStops { Text("The server environment overrides this choice.") }
                } footer: {
                    Text("UTC days. Zero means unlimited. Cost is an estimate. Use tokens for models without a price. Running work can exceed a limit.")
                }
                Section("Per agent") {
                    ForEach(session.state.bots.filter { $0.hidden != true }) { bot in
                        fields(bot.name, id: bot.id, model: false)
                    }
                }
                Section("Per model across agents") {
                    ForEach(models, id: \.self) { id in fields(id, id: id, model: true) }
                }
                Button("Save limits") { Task { await save() } }
                    .disabled(busy || limits == original)
            }
            Button("Reload") { Task { await load() } }.disabled(busy)
        }
        .navigationTitle("Spending limits")
        .task(id: session.connection?.id) { await load() }
    }

    private func fields(_ name: String, id: String, model: Bool) -> some View {
        DisclosureGroup(name) {
            ForEach(["dailyUsd", "dailyTokens"], id: \.self) { field in
                LabeledContent(field == "dailyUsd" ? "USD per day" : "Tokens per day") {
                    TextField("0", value: amount(id, model, field), format: .number)
                        .keyboardType(field == "dailyUsd" ? .decimalPad : .numberPad)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
    }

    private func amount(_ id: String, _ model: Bool, _ key: String) -> Binding<Double> {
        Binding(get: {
            let values = model ? limits?.models?[id] : limits?.bots[id]
            return values?[key] ?? 0
        }, set: { value in
            guard var next = limits, value.isFinite, value >= 0 else { return }
            if model {
                var entries = next.models ?? [:]
                entries[id, default: [:]][key] = value
                next.models = entries
            } else { next.bots[id, default: [:]][key] = value }
            limits = next
        })
    }

    private func load() async {
        guard let client = session.client else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let result = try await client.spendingLimits()
            let providers = try? await client.instances()
            guard !Task.isCancelled, client.connection.id == session.connection?.id else { return }
            var ids = Set(session.state.bots.map { $0.modelSelection.model })
            for provider in providers ?? [] { ids.formUnion(provider.models.options.map(\.id)) }
            ids.formUnion((result.models ?? [:]).keys)
            models = ids.filter { !$0.isEmpty }.sorted()
            limits = result
            original = result
        } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard let client = session.client, let limits, let original else { return }
        busy = true
        defer { busy = false }
        guard await session.verifyOwner("Change server spending limits") else { error = session.actionError; return }
        do {
            let saved = try await client.saveLimits(limits, replacing: original)
            guard client.connection.id == session.connection?.id else { return }
            self.limits = saved
            self.original = saved
            error = nil
            store.change { $0.record("Updated server budgets") }
        } catch { self.error = error.localizedDescription }
    }
}
