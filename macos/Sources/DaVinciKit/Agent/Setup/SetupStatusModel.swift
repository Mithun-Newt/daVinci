import Combine
import Foundation

/// Live setup status for Settings › Agents. Disk reads and the socket probe
/// run on a detached task; only the finished snapshot touches the main actor.
@MainActor
public final class SetupStatusModel: ObservableObject {
    public static let refreshInterval: TimeInterval = 2

    @Published public private(set) var status: SetupStatus = .empty
    private var refreshing = false

    public init() {}

    public func refresh(commands: [String: String]) {
        guard !refreshing else { return }
        refreshing = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        let environment = ProcessInfo.processInfo.environment
        Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                SetupStatusReader.snapshot(
                    commands: commands,
                    home: home,
                    environment: environment,
                    cliPath: SetupStatusReader.bundledCLIPath(),
                    skillData: SetupStatusReader.bundledSkillData()
                )
            }.value
            guard let self else { return }
            self.status = snapshot
            self.refreshing = false
        }
    }
}
