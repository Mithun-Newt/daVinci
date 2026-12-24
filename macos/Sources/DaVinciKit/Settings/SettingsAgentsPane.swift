import AppKit
import Combine
import SwiftUI

/// Agents: the MCP server status and a Set Up button for each installed
/// harness. Set Up opens a visible pane running `davinci setup <name> --apply`.
struct AgentsPane: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var status = SetupStatusModel()

    private let refresh = Timer.publish(
        every: SetupStatusModel.refreshInterval,
        on: .main,
        in: .common
    ).autoconnect()

    private var commands: [String: String] { model.config.agentCommands }

    var body: some View {
        SettingsForm(model: model) {
            SettingsSection("MCP Server") {
                SettingsRowLabel("App endpoint", detail: status.status.endpointDetail)
                SettingsPathRow(
                    title: "Socket",
                    path: status.status.socketPath,
                    copyLabel: "Copy the app endpoint socket path"
                )
            } footer: {
                SettingsFooterNote(
                    "davinci mcp speaks MCP over stdio and talks only to this Mac's daemon and app endpoint."
                )
            }

            SettingsSection("Harnesses") {
                SettingsToggle(
                    model: model,
                    flag: .agentsAutoSetup,
                    title: "Set up agents automatically",
                    detail: "Installs the MCP server and skill for every agent found on this Mac."
                )
                ForEach(status.status.harnesses) { harness in
                    SettingsControlRow(title: harness.title, detail: harness.detail) {
                        if harness.installed {
                            Button("Set Up") {
                                runSetup(for: harness)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.regular)
                            .accessibilityLabel("Set up \(harness.title)")
                        }
                    }
                }
            } footer: {
                SettingsFooterNote(
                    "Automatic setup runs when daVinci starts and when an agent appears. Set Up opens a new pane and runs davinci setup for that harness there, so you can watch each change."
                )
            }

            SettingsSection("Preview") {
                SettingsRowLabel("Agents", detail: "Preview")
            }
        }
        .task { status.refresh(commands: commands) }
        .onReceive(refresh) { _ in status.refresh(commands: commands) }
    }

    private func runSetup(for harness: HarnessStatus) {
        let name = "'" + harness.name.replacingOccurrences(of: "'", with: "'\\''") + "'"
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        delegate.runInNewPane("davinci setup \(name) --apply")
    }
}
