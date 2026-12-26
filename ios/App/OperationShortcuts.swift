import AppIntents

struct OperationShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewWorkIntent(), phrases: ["New task in \(.applicationName)", "Criar tarefa no \(.applicationName)"],
                    shortTitle: "New task", systemImageName: "plus.square")
        AppShortcut(intent: OperationsIntent(), phrases: ["Open operations in \(.applicationName)", "Resumo do dia no \(.applicationName)"],
                    shortTitle: "Operations", systemImageName: "chart.bar")
    }
}
