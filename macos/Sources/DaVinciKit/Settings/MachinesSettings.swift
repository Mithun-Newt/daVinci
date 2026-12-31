import AppKit
import SwiftUI

/// The machine controller a Settings pane can drive. The app assigns the
/// shared `MachineWorkspaceController`; tests use a small stand-in so add,
/// connect and remove wiring is checked without opening an SSH window.
@MainActor
public protocol RemoteHostWorkspace: AnyObject {
    var remoteMachines: [Machine] { get }
    func addRemoteHost(from parent: NSWindow?)
    @discardableResult func connect(to host: MachineHost) -> NSWindow
    func disconnect(_ host: MachineHost)
}

extension MachineWorkspaceController: RemoteHostWorkspace {
    public var remoteMachines: [Machine] { workspace.remoteMachines }

    public func disconnect(_ host: MachineHost) {
        guard let machine = workspace.remoteMachines.first(where: { $0.host == host }) else {
            return
        }
        disconnect(machine.id)
    }
}

/// What a Remote Hosts row reports. A saved host has no connection until the
/// app opens one; a disconnected machine keeps the reason the app recorded so
/// the row can show the same cause as the toast.
public enum RemoteHostStatus: Equatable, Sendable {
    case connected
    case connecting
    case failed(MachineDisconnectReason)
    case idle

    public init(state: MachineConnectionState?) {
        switch state {
        case .connected: self = .connected
        case .connecting, .reconnecting, .suspended: self = .connecting
        case .disconnected(let reason): self = .failed(reason)
        case nil: self = .idle
        }
    }

    public var label: String {
        switch self {
        case .connected:
            "Connected"
        case .connecting:
            "Connecting\u{2026}"
        case .failed(let reason):
            Self.failureText(reason)
        case .idle:
            "Not connected"
        }
    }

    /// The failure sentence uses the same causes the connection toast shows.
    private static func failureText(_ reason: MachineDisconnectReason) -> String {
        switch reason {
        case .authentication: "Authentication failed."
        case .hostKeyChanged: "The saved host key does not match this machine."
        case .network: "Couldn't reach the host."
        case .sleep: "The Mac went to sleep."
        case .appQuit: "daVinci quit the connection."
        case .daemonRestarted: "The remote daemon restarted."
        case .stopped: "The container or VM stopped."
        case .closed: "Not connected."
        }
    }

    /// The dot's system tint. Idle stays in the tertiary text colour so a
    /// saved but unused host is quiet.
    @MainActor public var color: NSColor {
        switch self {
        case .connected: DesignTokens.Color.settingsStatusConnected
        case .connecting: DesignTokens.Color.settingsStatusConnecting
        case .failed: DesignTokens.Color.settingsStatusFailed
        case .idle: DesignTokens.Text.tertiary
        }
    }

    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    public var isConnected: Bool {
        self == .connected
    }

    public var isConnecting: Bool {
        self == .connecting
    }
}

/// The small connection dot in front of a Remote Hosts row. Its label is
/// carried by the row's status text, so the dot itself is not announced. A
/// connecting dot pulses in place, unless Reduce Motion is on.
struct SettingsStatusDot: View {
    let status: RemoteHostStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(Color(nsColor: status.color))
            .frame(
                width: DesignTokens.SettingsRemoteHosts.statusDot,
                height: DesignTokens.SettingsRemoteHosts.statusDot
            )
            .opacity(pulsing ? DesignTokens.SettingsRemoteHosts.pulseLowOpacity : 1)
            .accessibilityHidden(true)
            .onAppear(perform: startPulse)
            .onChange(of: status) { _, _ in startPulse() }
    }

    private func startPulse() {
        guard status.isConnecting, !reduceMotion else {
            pulsing = false
            return
        }
        withAnimation(
            .easeInOut(duration: DesignTokens.SettingsRemoteHosts.pulsePeriod)
                .repeatForever(autoreverses: true)
        ) {
            pulsing = true
        }
    }
}

/// Saved SSH hosts as the Hosts pane shows them. The list lives in
/// `machines.toml`, the same file the title-bar machine menu reads, so an
/// edit here shows up the next time that menu opens. File access stays off
/// the main actor.
@MainActor
public final class MachineListModel: ObservableObject {
    /// How often the pane refreshes connection state while it is visible.
    /// The workspace itself lives in memory, so the read is tiny.
    public static let refreshInterval: TimeInterval = 2

    @Published public private(set) var machines: [SavedMachine] = []
    @Published public private(set) var error: String?
    @Published public private(set) var statuses: [MachineHost: MachineConnectionState] = [:]
    /// When a host last became connected in this run. It is live state, never
    /// written to the host file.
    @Published public private(set) var lastConnected: [MachineHost: Date] = [:]

    /// The controller behind add and connect. The pane attaches the app's
    /// shared controller; a test can attach a stand-in.
    public weak var workspace: (any RemoteHostWorkspace)?

    private let url: URL
    private let queue = DispatchQueue(label: "davinci.settings.machines")

    public init(url: URL = SavedMachineStore.defaultURL()) {
        self.url = url
    }

    public func reload() {
        let url = self.url
        queue.async { [weak self] in
            let loaded = SavedMachineStore.load(from: url)
            DispatchQueue.main.async { [weak self] in
                self?.machines = loaded
                self?.refreshStatus()
            }
        }
    }

    /// Copy the live connection state of every remote machine. The workspace
    /// is in-memory, so this is cheap enough to repeat while Settings is open.
    public func refreshStatus() {
        var next: [MachineHost: MachineConnectionState] = [:]
        for machine in workspace?.remoteMachines ?? [] {
            guard let host = machine.host else { continue }
            next[host] = machine.state
        }
        var connections = lastConnected
        for (host, state) in next where state == .connected {
            if statuses[host] != .connected {
                connections[host] = Date()
            }
        }
        if connections != lastConnected {
            lastConnected = connections
        }
        if next != statuses {
            statuses = next
        }
    }

    public func status(for host: MachineHost) -> RemoteHostStatus {
        RemoteHostStatus(state: statuses[host])
    }

    public func connectionState(for host: MachineHost) -> MachineConnectionState? {
        statuses[host]
    }

    /// Opens the app's one add-host surface (the quick-connect panel) and
    /// connects when it returns a host. The controller also saves it, so the
    /// next reload shows the new row.
    public func addRemoteHost(from window: NSWindow?) {
        guard let workspace else {
            AddSSHHostSheet.present(on: window) { [weak self] machine in
                guard let machine else { return }
                self?.add(machine)
            }
            return
        }
        workspace.addRemoteHost(from: window)
        refreshStatus()
    }

    public func connect(_ machine: SavedMachine) {
        workspace?.connect(to: machine.host)
        refreshStatus()
    }

    public func disconnect(_ machine: SavedMachine) {
        workspace?.disconnect(machine.host)
        refreshStatus()
    }

    public func add(_ machine: SavedMachine) {
        let url = self.url
        queue.async { [weak self] in
            let saved = SavedMachineStore.save(machine, to: url)
            let loaded = SavedMachineStore.load(from: url)
            DispatchQueue.main.async { [weak self] in
                self?.machines = loaded
                self?.error = saved ? nil : "Could not save \(machine.host.displayName)."
            }
        }
    }

    /// Rewrites one saved entry in place. The row keeps its position; a
    /// changed host starts with no connection state until the app reaches it.
    public func update(_ original: SavedMachine, to replacement: SavedMachine) {
        guard let index = machines.firstIndex(of: original) else { return }
        var list = machines
        list[index] = replacement
        persist(list)
    }

    /// Moves one row before or after another and keeps the file order.
    public func move(_ host: MachineHost, relativeTo target: MachineHost, after: Bool) {
        guard host != target else { return }
        var list = machines
        guard let from = list.firstIndex(where: { $0.host == host }) else { return }
        let item = list.remove(at: from)
        guard let targetIndex = list.firstIndex(where: { $0.host == target }) else { return }
        list.insert(item, at: after ? targetIndex + 1 : targetIndex)
        persist(list)
    }

    public func remove(_ host: MachineHost) {
        let url = self.url
        queue.async { [weak self] in
            let removed = Self.remove(host, from: url)
            let loaded = SavedMachineStore.load(from: url)
            DispatchQueue.main.async { [weak self] in
                self?.machines = loaded
                self?.error = removed ? nil : "Could not remove \(host.displayName)."
            }
        }
    }

    private func persist(_ list: [SavedMachine]) {
        machines = list
        let url = self.url
        queue.async { [weak self] in
            do {
                try ConfigFile.write(Data(SavedMachineStore.render(list).utf8), to: url)
                DispatchQueue.main.async { [weak self] in
                    self?.error = nil
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.error = "Could not save the host list."
                    self?.reload()
                }
            }
        }
    }

    /// Rewrites the file without `host`. Other entries are re-rendered from
    /// what parsed, matching how `SavedMachineStore.save` rewrites the file.
    public nonisolated static func remove(_ host: MachineHost, from url: URL) -> Bool {
        let kept = SavedMachineStore.load(from: url).filter { $0.host != host }
        do {
            try ConfigFile.write(Data(SavedMachineStore.render(kept).utf8), to: url)
            return true
        } catch {
            return false
        }
    }
}
