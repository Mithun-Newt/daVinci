import AppKit
import DaVinciKit
import Foundation

@MainActor
enum MachineChecks {
    static func run(_ check: (String, Bool) -> Void) {
        hostChecks(check)
        stateChecks(check)
        sessionChecks(check)
        workspaceChecks(check)
        finderChecks(check)
        windowChecks(check)
        remoteWindowChecks(check)
        savedMachineChecks(check)
        quickConnectChecks(check)
        menuModelChecks(check)
        sessionMenuChecks(check)
        localRuntimeChecks(check)
    }

    private static func menuModelChecks(_ check: (String, Bool) -> Void) {
        let localID = MachineID()
        let remoteID = MachineID()
        let otherID = MachineID()
        guard let host = MachineHost(rawValue: "deploy@build.example"),
              let otherHost = MachineHost(rawValue: "ops@web.example"),
              let savedHost = MachineHost(rawValue: "saved.example")
        else {
            check("sessions menu: test hosts parse", false)
            return
        }

        let currentWindow = WindowID()
        let otherWindow = WindowID()
        let remoteWindow = WindowID()
        let localSessions = [
            MachineSessionSummary(
                machine: localID, windowID: currentWindow, title: "sirius",
                tabIndex: 0, isSelected: true, isVisible: true
            ),
            MachineSessionSummary(
                machine: localID, windowID: currentWindow, title: "vega",
                tabIndex: 1, isSelected: false, isVisible: true
            ),
            MachineSessionSummary(
                machine: localID, windowID: otherWindow, title: "altair",
                tabIndex: nil, isSelected: true, isVisible: false
            ),
        ]
        let remoteSessions = [
            MachineSessionSummary(
                machine: remoteID, windowID: remoteWindow, title: "andromeda",
                tabIndex: nil, isSelected: true, isVisible: true
            ),
        ]
        let devices = [
            MachineMenuDevice(
                id: localID, displayName: "This Mac", state: .connected,
                isLocal: true, host: nil, sessions: localSessions
            ),
            MachineMenuDevice(
                id: remoteID, displayName: host.displayName, state: .connected,
                isLocal: false, host: host, sessions: remoteSessions
            ),
            MachineMenuDevice(
                id: otherID, displayName: otherHost.displayName,
                state: .connecting(attempt: 1), isLocal: false, host: otherHost,
                sessions: []
            ),
        ]

        let sections = MachineMenuModel.sections(
            currentMachine: localID,
            devices: devices,
            savedHosts: [host, savedHost],
            currentWindow: currentWindow
        )
        check("sessions menu: the current machine comes first", sections.first?.title == "This Mac")
        check(
            "sessions menu: the current machine lists every session and window",
            sections[0].items.map(\.title) == ["sirius", "vega", "altair"]
        )
        check(
            "sessions menu: only the current window's selected session is checked",
            sections[0].items.map(\.isChecked) == [true, false, false]
        )
        check(
            "sessions menu: the current local section offers no disconnect",
            !sections[0].items.contains {
                $0.command == .disconnect(localID) || $0.command == .connect(localID)
            }
        )
        check(
            "sessions menu: another connected machine follows with its session",
            sections[1].title == host.displayName
                && sections[1].items.map(\.title) == ["andromeda", MachineMenuModel.disconnectTitle]
        )
        check(
            "sessions menu: a connecting machine shows its state before its sessions",
            sections[2].items.map(\.title)
                == ["Connecting\u{2026}", MachineMenuModel.noSessionsTitle, MachineMenuModel.disconnectTitle]
                && sections[2].items.first?.command == nil
                && sections[2].items.first?.isEnabled == false
        )
        check(
            "sessions menu: saved hosts exclude the machines already open",
            sections.contains { section in
                section.title == MachineMenuModel.savedHostsTitle
                    && section.items.map(\.title) == ["saved.example"]
                    && section.items.first?.command == .connectHost(savedHost)
            }
        )
        check(
            "sessions menu: the last group offers Add Remote Host",
            sections.last?.items.map(\.title) == [MachineMenuModel.addRemoteHostTitle]
                && sections.last?.items.first?.command == .addRemoteHost
        )

        let remoteCurrent = MachineMenuModel.sections(
            currentMachine: remoteID,
            devices: devices,
            savedHosts: [],
            currentWindow: remoteWindow
        )
        check("sessions menu: the current remote machine moves to the top", remoteCurrent.first?.title == host.displayName)
        check(
            "sessions menu: the current remote session is checked",
            remoteCurrent.first?.items.first?.isChecked == true
        )
        check(
            "sessions menu: the current remote machine offers Disconnect",
            remoteCurrent.first?.items.contains {
                $0.title == MachineMenuModel.disconnectTitle
                    && $0.command == .disconnect(remoteID)
            } == true
        )

        let closedRemote = [
            devices[0],
            MachineMenuDevice(
                id: remoteID, displayName: host.displayName,
                state: .disconnected(reason: .closed), isLocal: false, host: host,
                sessions: []
            ),
        ]
        let closed = MachineMenuModel.sections(
            currentMachine: remoteID,
            devices: closedRemote,
            savedHosts: [],
            currentWindow: nil
        )
        check(
            "sessions menu: a disconnected machine shows its quiet state and no sessions",
            closed.first?.items.map(\.title)
                == ["Disconnected", MachineMenuModel.noSessionsTitle, MachineMenuModel.connectTitle]
        )
        check(
            "sessions menu: a disconnected current machine offers Connect",
            closed.first?.items.contains {
                $0.title == MachineMenuModel.connectTitle && $0.command == .connect(remoteID)
            } == true
        )
        check(
            "sessions menu: a disconnected machine elsewhere can be connected",
            {
                let elsewhere = MachineMenuModel.sections(
                    currentMachine: localID,
                    devices: closedRemote,
                    savedHosts: [],
                    currentWindow: currentWindow
                )
                return elsewhere.contains { section in
                    section.title == host.displayName
                        && section.items.contains {
                            $0.title == MachineMenuModel.connectTitle
                                && $0.command == .connect(remoteID)
                        }
                }
            }()
        )
    }

    private static func sessionMenuChecks(_ check: (String, Bool) -> Void) {
        let controller = MachineWorkspaceController(version: "test", windowMenu: nil)
        let window = AppWindow.make(version: "test")
        controller.adopt(window)
        check(
            "sessions menu: adopting a window adds no title bar accessory",
            window.titlebarAccessoryViewControllers.isEmpty
        )
        check(
            "sessions menu: an unbound window belongs to This Mac",
            controller.machine(for: window).isLocal
        )
        check(
            "sessions menu: the current window has one session row",
            controller.sessions(for: controller.localMachineID).count == 1
        )

        let file = NSMenu(title: "File")
        let sessions = NSMenu(title: "Sessions")
        let sessionsItem = NSMenuItem(title: "Sessions", action: nil, keyEquivalent: "")
        sessionsItem.submenu = sessions
        file.addItem(sessionsItem)
        controller.rebuildSessionsMenu(sessions, currentWindow: window)
        let headers = sessions.items
            .filter { $0.isSeparatorItem == false && $0.action == nil && $0.isEnabled }
            .map(\.title)
        check(
            "sessions menu: the local machine leads the live menu",
            headers.first == Machine.localDisplayName
        )
        check(
            "sessions menu: the live menu keeps Add Remote Host last",
            sessions.items.last?.title == MachineMenuModel.addRemoteHostTitle
        )
        let numbered = sessions.items.filter {
            $0.identifier.map { ShortcutAction(rawValue: $0.rawValue) != nil } ?? false
        }
        check(
            "sessions menu: the live session rows keep the number keys",
            numbered.contains {
                $0.identifier?.rawValue == ShortcutAction.openSession1.rawValue
                    && $0.keyEquivalent == "1"
            }
        )
        let count = sessions.items.count
        controller.rebuildSessionsMenu(sessions, currentWindow: window)
        check(
            "sessions menu: a rebuild replaces rather than appends",
            sessions.items.count == count
        )

        let second = AppWindow.make(version: "test")
        second.title = "rigel"
        controller.adopt(second)
        check(
            "sessions menu: a second local window joins the session list",
            controller.sessions(for: controller.localMachineID).map(\.title).contains("rigel")
        )
        if let summary = controller.sessions(for: controller.localMachineID)
            .first(where: { $0.title == "rigel" }) {
            check(
                "sessions menu: selecting a session brings its window forward",
                controller.selectSession(windowID: summary.windowID, tabIndex: summary.tabIndex)
            )
        } else {
            check("sessions menu: selecting a session brings its window forward", false)
        }
        second.orderOut(nil)

        let host = MachineHost(rawValue: "guest;invalid@build.example")!
        let remoteWindow = controller.connect(to: host, from: window)
        let remoteID = controller.machine(for: remoteWindow).id
        check(
            "sessions menu: a connected host joins the machine order",
            controller.machinesInOrder.contains { $0.id == remoteID && $0.host == host }
        )
        check(
            "sessions menu: the remote window has no title bar accessory",
            remoteWindow.titlebarAccessoryViewControllers.isEmpty
        )

        controller.disconnect(remoteID)
        check(
            "sessions menu: disconnecting releases the remote session",
            controller.sessions(for: remoteID).isEmpty
        )
        check(
            "sessions menu: disconnecting marks the machine disconnected",
            controller.machinesInOrder.first { $0.id == remoteID }?.state
                == .disconnected(reason: .closed)
        )
        check("sessions menu: disconnecting hides the remote window", !remoteWindow.isVisible)
        check(
            "sessions menu: a disconnected machine stays in the menu",
            controller.machinesInOrder.contains { $0.id == remoteID && $0.host == host }
        )
        window.orderOut(nil)
    }

    private static func quickConnectChecks(_ check: (String, Bool) -> Void) {
        let parse = QuickConnectPanel.machine(fromDestination:)
        let full = parse("deploy@build.example:2222")
        check("quick connect: destination forms a host", full?.host.sshDestination == "deploy@build.example")
        check("quick connect: port is kept", full?.host.port == 2222)
        check("quick connect: a bare host is accepted", parse("build.example")?.host.address == "build.example")
        check("quick connect: user and host are accepted", parse("me@a.example")?.host.sshDestination == "me@a.example")
        check("quick connect: ssh URL is accepted", parse("ssh://me@a.example/")?.host.sshDestination == "me@a.example")
        check("quick connect: ssh URL keeps a port", parse("ssh://me@a.example:2200")?.host.port == 2200)
        check("quick connect: IPv6 is accepted", parse("me@[fe80::1]:2200")?.host.address == "fe80::1")
        check("quick connect: option-like host is rejected", parse("-oProxyCommand=x") == nil)
        check("quick connect: bad port is rejected", parse("a.example:70000") == nil)
        check("quick connect: empty is rejected", parse("  ") == nil)

        let panel = QuickConnectPanel()
        check("quick connect: the placeholder names the accepted forms",
            panel.placeholder == "user@host or a saved host")
        check(
            "quick connect: the field is a large native search field",
            panel.fieldControlSize == .large
        )
        check("quick connect: the field has no focus ring", panel.fieldFocusRingType == .none)
        check("quick connect: an empty query has no rows", panel.rows.isEmpty)
        check(
            "quick connect: an empty query shows the SSH hint",
            panel.hint == "Type an SSH destination, like user@host:22"
        )
        panel.enter("a.example")
        check(
            "quick connect: a typed host shows the destination row first",
            panel.rows.first == .connect(MachineHost(rawValue: "a.example")!)
                && panel.selectedRow == panel.rows.first
        )
        check(
            "quick connect: the row names the SSH destination",
            panel.rows.first?.title == "SSH to \u{201C}a.example\u{201D}"
        )
        panel.enter("deploy@build.example:2222")
        check(
            "quick connect: Return connects to the typed host",
            panel.activateSelected() == parse("deploy@build.example:2222")
        )

        let invalid = QuickConnectPanel()
        invalid.enter("bad host")
        check("quick connect: invalid text shows no rows", invalid.rows.isEmpty)
        check(
            "quick connect: invalid text shows the error line",
            invalid.hint == "Not an SSH destination. Use user@host or ssh://user@host:port"
        )
        invalid.enter("")
        check("quick connect: clearing the field returns the hint", invalid.hint != nil && invalid.rows.isEmpty)

        guard let saved = SavedMachine.make(
            address: "build.example", user: "deploy", port: "2222", identityFile: "~/.ssh/id_ed25519"
        ) else {
            check("quick connect: a saved host is built", false)
            return
        }
        let withSaved = QuickConnectPanel(savedMachines: [saved])
        check(
            "quick connect: saved hosts wait until the user types",
            withSaved.rows.isEmpty && withSaved.hint != nil
        )
        withSaved.enter("bad host")
        check(
            "quick connect: text that is not a destination shows the error line",
            withSaved.rows.isEmpty && withSaved.hint?.hasPrefix("Not an SSH destination") == true
        )
        withSaved.enter("build")
        check(
            "quick connect: a substring matches a saved host below the typed row",
            withSaved.rows.count == 2 && withSaved.rows.last?.isSaved == true
        )
        withSaved.enter("build.example")
        check(
            "quick connect: a matching saved host follows the typed row",
            withSaved.rows == [.connect(MachineHost(rawValue: "build.example")!), .saved(saved)]
        )
        check(
            "quick connect: the saved row shows its name and the quiet saved label",
            withSaved.rows.last?.title == "build.example" && withSaved.rows.last?.isSaved == true
        )
        check(
            "quick connect: the typed row stays selected first",
            withSaved.selectedRow == .connect(MachineHost(rawValue: "build.example")!)
        )
        withSaved.hover(row: 1)
        check("quick connect: hover moves the selection", withSaved.selectedRow == .saved(saved))
        withSaved.moveSelection(by: -1)
        check("quick connect: the keyboard still moves the selection", withSaved.selection == 0)
        check(
            "quick connect: the saved host keeps its key",
            {
                withSaved.hover(row: 1)
                return withSaved.activateSelected() == saved
            }()
        )

        let many = (0..<9).compactMap { index in
            SavedMachine.make(address: "host\(index).example", user: "", port: "", identityFile: "")
        }
        let capped = QuickConnectPanel(savedMachines: many)
        capped.enter("host")
        check(
            "quick connect: at most five saved hosts match",
            capped.rows.filter(\.isSaved).count == 5
        )

        let tracking = QuickConnectPanel()
        tracking.enter("a.example")
        check(
            "quick connect: every row tracks the pointer",
            tracking.rowHasTrackingArea(0)
        )

        check(
            "quick connect: the panel uses the token width",
            abs(panel.contentSize.width - DesignTokens.QuickConnect.width) < 0.5
        )
        check(
            "quick connect: the outer radius is concentric with the field",
            abs(
                panel.outerCornerRadius
                    - (panel.fieldHeight / 2 + DesignTokens.Space.m)
            ) < 0.01
                && panel.fieldHeight > 0
        )
        check(
            "quick connect: the panel stays compact",
            panel.contentSize.height <= DesignTokens.Height.quickConnectRow * 6 + 120
        )
    }

    private static func savedMachineChecks(_ check: (String, Bool) -> Void) {
        let full = SavedMachine.make(
            address: "build.example", user: "deploy", port: "2222", identityFile: "~/.ssh/id_ed25519"
        )
        check("saved machines: fields form a host", full?.host.sshDestination == "deploy@build.example")
        check("saved machines: port is kept", full?.host.port == 2222)
        check("saved machines: port 22 is implied", SavedMachine.make(
            address: "a.example", user: "", port: "22", identityFile: ""
        )?.host.port == nil)
        check("saved machines: IPv6 is bracketed", SavedMachine.make(
            address: "fe80::1", user: "me", port: "2200", identityFile: ""
        )?.host.address == "fe80::1")
        check("saved machines: option-like host is rejected", SavedMachine.make(
            address: "-oProxyCommand=x", user: "", port: "", identityFile: ""
        ) == nil)
        check("saved machines: bad port is rejected", SavedMachine.make(
            address: "a.example", user: "", port: "70000", identityFile: ""
        ) == nil)
        check("saved machines: relative key path is rejected", SavedMachine.make(
            address: "a.example", user: "", port: "", identityFile: "id_rsa"
        ) == nil)

        guard let full else { return }
        let text = SavedMachineStore.render([full])
        check("saved machines: render round-trips", SavedMachineStore.parse(text) == [full])
        check("saved machines: junk is skipped", SavedMachineStore.parse(
            "[[host]]\naddress = \"-bad\"\n[[host]]\naddress = \"ok.example\"\n"
        ).map(\.host.address) == ["ok.example"])

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-machines-\(UUID().uuidString).toml")
        defer { try? FileManager.default.removeItem(at: url) }
        SavedMachineStore.save(full, to: url)
        SavedMachineStore.save(full, to: url)
        check("saved machines: save replaces the same host", SavedMachineStore.load(from: url) == [full])
    }

    private static func hostChecks(_ check: (String, Bool) -> Void) {
        check("machines: user and host parse", MachineHost(rawValue: "you@other-mac.local")?.address == "other-mac.local")
        check("machines: user is kept", MachineHost(rawValue: "you@other-mac.local")?.user == "you")
        check("machines: plain host parses", MachineHost(rawValue: "build-mac")?.user == nil)
        check("machines: port parses", MachineHost(rawValue: "you@mac:2222")?.port == 2222)
        check("machines: bracketed host parses", MachineHost(rawValue: "you@[fe80::1]:22")?.address == "fe80::1")
        check("machines: empty host is rejected", MachineHost(rawValue: "") == nil)
        check("machines: leading dash is rejected", MachineHost(rawValue: "-oProxyCommand=bad") == nil)
        check("machines: whitespace is rejected", MachineHost(rawValue: "user@host name") == nil)
        check("machines: control characters are rejected", MachineHost(rawValue: "user@ho\tst") == nil)
        check("machines: path separator is rejected", MachineHost(rawValue: "user@host/path") == nil)
        check("machines: empty user is rejected", MachineHost(rawValue: "@host") == nil)
        check("machines: empty address is rejected", MachineHost(rawValue: "user@") == nil)
        check("machines: display omits the account", MachineHost(rawValue: "you@mac")?.displayName == "mac")

        let named = MachineHost(rawValue: "you@other-mac.local")
        check("machines: the SSH destination keeps the account", named?.sshDestination == "you@other-mac.local")
        check("machines: the SSH destination leaves the port separate", named?.port == nil)
        let bare = MachineHost(rawValue: "build-mac")
        check("machines: the SSH destination is a bare host without a user", bare?.sshDestination == "build-mac")
        let ipv6 = MachineHost(rawValue: "you@[fe80::1]:2222")
        check(
            "machines: the SSH destination brackets IPv6 and omits the port",
            ipv6?.sshDestination == "you@[fe80::1]" && ipv6?.port == 2222
        )

        check("machines: a bare word is not a candidate", MachineHost.candidate(from: "finder") == nil)
        check("machines: dotted text is a candidate", MachineHost.candidate(from: "mac.local") != nil)
        check("machines: user@ text is a candidate", MachineHost.candidate(from: "you@mac") != nil)
        check("machines: spaces prevent a candidate", MachineHost.candidate(from: "user@host name") == nil)
    }

    private static func stateChecks(_ check: (String, Bool) -> Void) {
        check("machines: only connected accepts input", MachineConnectionState.connected.acceptsInput)
        check("machines: connecting rejects input", !MachineConnectionState.connecting(attempt: 1).acceptsInput)
        check(
            "machines: reconnecting rejects input",
            !MachineConnectionState.reconnecting(attempt: 1, delayMilliseconds: 250).acceptsInput
        )
        check(
            "machines: reconnect label names the delay",
            MachineConnectionState.reconnecting(attempt: 1, delayMilliseconds: 250).label.contains("250")
        )
        check(
            "machines: quit has its own label",
            MachineConnectionState.disconnected(reason: .appQuit).label == "App quit"
        )
    }

    private static func sessionChecks(_ check: (String, Bool) -> Void) {
        let machine = MachineID()
        let pane = UUID()
        let size = MachineViewSize(cols: 120, rows: 40)
        let remote = MachineScreen(
            paneID: pane,
            viewSize: size,
            sequence: 42,
            cells: [1, 2, 3, 4]
        )

        var session = MachineSession(machine: machine, paneID: pane, viewSize: size, state: .connected)
        var attachEffects = session.apply(.attachSucceeded(remote))
        check("machines: an attach adopts the exact snapshot", attachEffects.isEmpty && session.screen == remote)
        check("machines: attach leaves the session connected", session.state == .connected)
        check("machines: connected input is sent", session.sendInput([65]))

        attachEffects = session.apply(.appQuit)
        check(
            "machines: app quit detaches but keeps the screen",
            attachEffects == [.detach, .keepScreen]
                && session.screen == remote
                && session.state == .disconnected(reason: .appQuit)
        )
        check("machines: quit rejects input without queueing it", !session.sendInput([66]) && session.droppedInputBytes == 1)

        var effects = session.apply(.appLaunch)
        check(
            "machines: app launch reattaches the same pane and size",
            effects == [.attach(MachineAttachRequest(machine: machine, paneID: pane, viewSize: size, lastSequence: 42))]
        )
        _ = session.apply(.attachSucceeded(remote))
        check("machines: app relaunch returns the exact remote screen", session.screen == remote && session.state == .connected)

        session.apply(.networkLost)
        check(
            "machines: network loss keeps the last screen",
            session.screen == remote && session.state.isReconnecting && session.showsLastScreen
        )
        check("machines: loss rejects input", !session.sendInput([67]))
        effects = session.apply(.networkRestored)
        guard case let .attach(request) = effects.first else {
            check("machines: network return asks for the same pane", false)
            return
        }
        check(
            "machines: network return asks for the same pane and screen",
            request.paneID == pane && request.viewSize == size && request.lastSequence == 42
        )
        _ = session.apply(.attachSucceeded(remote))
        check("machines: network return restores the exact screen", session.screen == remote)

        session.apply(.sleep)
        check("machines: sleep keeps the screen and suspends", session.screen == remote && session.state == .suspended)
        effects = session.apply(.wake)
        check(
            "machines: wake reattaches the same pane",
            effects == [.attach(MachineAttachRequest(machine: machine, paneID: pane, viewSize: size, lastSequence: 42))]
        )
        _ = session.apply(.attachSucceeded(remote))
        check("machines: wake restores the exact screen", session.screen == remote && session.state == .connected)

        let wrong = MachineScreen(paneID: UUID(), viewSize: size, sequence: 99, cells: [9])
        let rejected = session.apply(.attachSucceeded(wrong))
        check(
            "machines: a snapshot for another pane is rejected",
            rejected == [.keepScreen] && session.screen == remote && session.state.isReconnecting
        )
        let older = MachineScreen(paneID: pane, viewSize: size, sequence: 1, cells: [8])
        let stale = session.apply(.attachSucceeded(older))
        check(
            "machines: an older snapshot cannot go backwards",
            stale == [.keepScreen] && session.screen == remote
        )
    }

    private static func workspaceChecks(_ check: (String, Bool) -> Void) {
        var workspace = MachineWorkspace()
        let first = MachineHost(rawValue: "you@build-mac.local")!
        let second = MachineHost(rawValue: "you@web-mac.local")!
        let build = workspace.connect(to: first)
        check("machines: a host becomes one machine", workspace.machines.count == 2)
        check("machines: connecting the same host reuses it", workspace.connect(to: first) == build)
        let web = workspace.connect(to: second)
        check("machines: a second host is a second machine", web != build)

        let local = WindowID()
        let buildWindow = WindowID()
        let webWindow = WindowID()
        try? workspace.bind(window: local, to: workspace.localMachineID)
        try? workspace.bind(window: buildWindow, to: build)
        try? workspace.bind(window: webWindow, to: web)
        check("machines: a window resolves to its machine", workspace.machine(for: buildWindow).id == build)
        check("machines: an unbound window is local", workspace.machine(for: WindowID()).isLocal)
        workspace.setState(.connected, for: build)
        check(
            "machines: a remote window title names the machine",
            workspace.title(tabTitle: "Terminal", for: buildWindow) == "Terminal — build-mac.local"
        )
        check(
            "machines: a local window title stays unchanged",
            workspace.title(tabTitle: "Terminal", for: local) == "Terminal"
        )
        check(
            "machines: an unnamed remote window names its machine, never Terminal",
            workspace.title(tabTitle: "", for: buildWindow) == "build-mac.local"
        )

        workspace.setState(.reconnecting(attempt: 2, delayMilliseconds: 500), for: build)
        check(
            "machines: a reconnect state enters the title",
            workspace.title(tabTitle: "Terminal", for: buildWindow).contains("build-mac.local")
                && workspace.title(tabTitle: "Terminal", for: buildWindow).contains("Reconnecting")
        )

        let entries = [
            HiddenWindowEntry(id: local, title: "Local", isFullScreen: false),
            HiddenWindowEntry(id: buildWindow, title: "Build", isFullScreen: false),
            HiddenWindowEntry(id: webWindow, title: "Web", isFullScreen: true),
        ]
        let groups = workspace.hiddenGroups(from: entries)
        check("machines: hidden windows form one group per machine", groups.count == 3)
        check("machines: this Mac is the first group", groups.first?.isLocal == true)
        check(
            "machines: each group carries its machine name",
            groups.map(\.displayName) == [Machine.localDisplayName, "build-mac.local", "web-mac.local"]
        )
        check("machines: each group keeps its windows", groups.map { $0.windows.map(\.title) } == [["Local"], ["Build"], ["Web"]])
        check(
            "machines: the local name is the computer's name",
            Machine.localDisplayName == (Host.current().localizedName ?? "This Mac")
        )

        check("machines: finder rows list every machine", workspace.finderItems().count == 3)
        check(
            "machines: finder rows target the machine",
            workspace.finderItems().contains { $0.action == .focusMachine(build) }
        )

        workspace.removeMachine(build)
        check("machines: removing a machine unbinds its windows", workspace.machine(for: buildWindow).isLocal)
    }

    private static func finderChecks(_ check: (String, Bool) -> Void) {
        let host = MachineHost(rawValue: "you@build-mac.local")!
        var model = FinderModel(items: [])
        check(
            "machines: the finder opens with a connect row",
            FinderWorkspaceSnapshot().items.first?.action == .promptConnectMachine
        )
        model.setConnectionCandidate(.connectMachine(host: host))
        check(
            "machines: a typed host becomes the first row",
            model.selectedResult?.item.action == .connectMachine(host)
        )
        model.setQuery("build")
        check("machines: a typed host stays reachable while matching", model.results.contains { $0.item.action == .connectMachine(host) })

        let snapshot = FinderWorkspaceSnapshot(machines: [], query: "you@web-mac.local")
        check(
            "machines: the snapshot offers the typed host",
            snapshot.items.contains { $0.action == .connectMachine(.init(rawValue: "you@web-mac.local")!) }
        )
        check(
            "machines: a bare search is not treated as a host",
            !FinderWorkspaceSnapshot(query: "build").items.contains {
                if case .connectMachine = $0.action { return true }
                return false
            }
        )
    }

    private static func windowChecks(_ check: (String, Bool) -> Void) {
        let window = AppWindow.make(version: "1.2.3", title: "Terminal — build-mac.local")
        check("machines: a machine title replaces the version title", window.title == "Terminal — build-mac.local")

        let menu = NSMenu(title: "Window")
        let controller = WindowMenuController(menu: menu)
        let first = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let second = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        first.title = "Build"
        second.title = "Build"
        let firstID = ObjectIdentifier(first)
        let secondID = ObjectIdentifier(second)
        controller.machineName = { window in
            if ObjectIdentifier(window) == firstID { return "build-mac.local" }
            if ObjectIdentifier(window) == secondID { return "web-mac.local" }
            return nil
        }
        controller.register(first)
        controller.register(second)
        first.makeKeyAndOrderFront(nil)
        second.makeKeyAndOrderFront(nil)
        first.orderOut(nil)
        second.orderOut(nil)
        controller.refresh()

        let hidden = menu.items.first { $0.title == "Hidden Windows" }
        let groups = hidden?.submenu?.items ?? []
        check("machines: the Window menu groups hidden windows by machine", groups.map(\.title) == ["build-mac.local", "web-mac.local"])
        check(
            "machines: each machine group lists its window",
            groups.allSatisfy { $0.submenu?.items.map(\.title) == ["Build"] }
        )
        controller.reveal(first)
        check("machines: revealing a grouped window removes it", controller.hiddenWindows.map(\.title) == ["Build"])
    }

    /// The machine window is a real pane target, not an empty AppKit window.
    /// The transport-invalid host makes the setup fail before any SSH process
    /// exists while still exercising the connect-path wiring.
    private static func remoteWindowChecks(_ check: (String, Bool) -> Void) {
        let host = MachineHost(rawValue: "guest@build-mac.local")!
        guard let session = try? TerminalWindowSession(endpoint: .remote(host)) else {
            check("machines: a remote session allocates", false)
            return
        }
        let window = AppWindow.make(version: "test")
        session.attach(to: window)
        check("machines: a remote session keeps its host", session.endpoint == .remote(host))
        check(
            "machines: a remote window installs a terminal pane",
            window.contentView.map { contains(TerminalPaneView.self, in: $0) } == true
        )
        check(
            "machines: a remote window has no window-level failure page",
            window.contentView.map { contains(TerminalStatusOverlay.self, in: $0) } == false
        )
        session.presentFailure(.interrupted(detail: "The test connection ended."))
        check(
            "machines: a remote failure is a toast",
            ConnectionToast.toasts(in: window).count == 1
        )
        ConnectionToast.dismiss(cause: .session, in: window)
        window.orderOut(nil)

        let controller = MachineWorkspaceController(version: "test", windowMenu: nil)
        let unroutable = MachineHost(rawValue: "guest;invalid@build-mac.local")!
        let remoteWindow = controller.connect(to: unroutable)
        check(
            "machines: connecting opens a window named for the machine",
            remoteWindow.title.contains("build-mac.local")
        )
        check(
            "machines: connecting installs a terminal pane",
            remoteWindow.contentView.map { contains(TerminalPaneView.self, in: $0) } == true
        )
        remoteWindow.orderOut(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    private static func localRuntimeChecks(_ check: (String, Bool) -> Void) {
        let dockerJSON = """
        {"ID":"abc123def456","Names":"dev-box","Image":"ubuntu:24.04","State":"running"}
        {"ID":"dead0000","Names":"old-box","Image":"alpine","State":"exited"}
        {"ID":"-flag","Names":"bad-flag","State":"running"}
        {"ID":"bad;name","Names":"bad","State":"running"}
        """
        let podmanJSON = """
        [{"Id":"pod01","Names":["/api-server"],"Image":"fedora:41","State":"running"}]
        """
        let limaJSON = """
        {"name":"ubuntu-dev","status":"Running"}
        {"name":"stopped-vm","status":"Stopped"}
        """
        let orbJSON = """
        [{"name":"fedora","state":"running","distro":"fedora"},{"name":"debian","state":"stopped"}]
        """
        let tartJSON = """
        [{"Name":"macos-ci","State":"running"},{"Name":"idle-vm","State":"stopped"}]
        """

        let runner = FakeLocalCommandRunner(responses: [
            "docker": .success(LocalCommandOutput(stdout: Data(dockerJSON.utf8))),
            "podman": .success(LocalCommandOutput(stdout: Data(podmanJSON.utf8))),
            "limactl": .success(LocalCommandOutput(stdout: Data(limaJSON.utf8))),
            "orbctl": .success(LocalCommandOutput(stdout: Data(orbJSON.utf8))),
            "tart": .success(LocalCommandOutput(stdout: Data(tartJSON.utf8))),
        ])
        let discovery = LocalRuntimeDiscovery(runner: runner)
        let found = discovery.discoverAll()
        check(
            "local runtimes: parses running targets and rejects stopped or hostile entries",
            found.count == 5
                && found.contains { $0.runtime == .docker && $0.identifier == "abc123def456" && $0.displayName == "dev-box" }
                && found.contains { $0.runtime == .podman && $0.identifier == "pod01" && $0.displayName == "api-server" }
                && found.contains { $0.runtime == .lima && $0.identifier == "ubuntu-dev" }
                && found.contains { $0.runtime == .orbstack && $0.identifier == "fedora" }
                && found.contains { $0.runtime == .tart && $0.identifier == "macos-ci" }
                && !found.contains { $0.identifier == "dead0000" || $0.identifier == "-flag" || $0.identifier == "bad;name" }
        )

        let missingRunner = FakeLocalCommandRunner(responses: [
            "docker": .failure(.executableNotFound),
            "podman": .success(LocalCommandOutput(stdout: Data("{bad json".utf8))),
            "limactl": .success(LocalCommandOutput(stdout: Data(repeating: 0x61, count: LocalRuntimeDiscovery.maxOutputBytes + 16))),
            "orbctl": .failure(.timedOut),
            "tart": .success(LocalCommandOutput(exitCode: 1)),
        ])
        check(
            "local runtimes: skips missing, malformed, oversized, timed-out and failing CLIs",
            LocalRuntimeDiscovery(runner: missingRunner).discoverAll().isEmpty
        )

        let target = LocalRuntimeTarget(runtime: .docker, identifier: "abc123def456", displayName: "dev-box")!
        check(
            "local runtimes: builds explicit argv without a shell",
            target.execArguments() == ["exec", "-i", "abc123def456", "davincid", "bridge"]
                && LocalRuntimeTarget(runtime: .lima, identifier: "ubuntu-dev")!.execArguments()
                    == ["shell", "ubuntu-dev", "--", "davincid", "bridge"]
                && LocalRuntimeTarget(runtime: .orbstack, identifier: "fedora")!.execArguments()
                    == ["run", "-m", "fedora", "--", "davincid", "bridge"]
        )

        // Open container machine -> persistent pane -> target stops -> Stopped title, no retry, input rejected.
        var workspace = MachineWorkspace()
        let machineID = workspace.connect(to: target)
        let duplicateID = workspace.connect(to: target)
        let windowID = WindowID()
        try? workspace.bind(window: windowID, to: machineID)
        var session = MachineSession(machine: machineID, paneID: UUID())
        let snapshot = MachineScreen.blank(paneID: session.paneID, sequence: 1)
        _ = session.apply(.attachSucceeded(snapshot))
        let stopEffects = session.apply(.targetStopped)
        let lateRetry = session.apply(.attachFailed)
        let inputAccepted = session.sendInput([0x61])
        workspace.markStopped(machineID)
        let stoppedTitle = workspace.title(tabTitle: "Terminal", for: windowID)
        let stoppedMachine = workspace.machine(machineID)
        let stopReason = LocalRuntimeDiscovery.disconnectReason(
            stderr: "Error response from daemon: container dev-box is not running",
            exitCode: 1
        )
        check(
            "local runtimes: stopped container marks machine Stopped, stops retries, rejects input and names window",
            machineID == duplicateID
                && stoppedMachine?.isLocal == false
                && stoppedMachine?.state == .disconnected(reason: .stopped)
                && stoppedMachine?.state.isReconnecting == false
                && stoppedMachine?.state.acceptsInput == false
                && stopEffects == [.detach, .keepScreen]
                && lateRetry.isEmpty
                && !inputAccepted
                && session.droppedInputBytes == 1
                && session.showsLastScreen
                && stoppedTitle == "Terminal — dev-box — Stopped"
                && stopReason == .stopped
                && workspace.finderItems().contains { $0.action == .focusMachine(machineID) }
        )
    }

    private struct FakeLocalCommandRunner: LocalCommandRunning {
        let responses: [String: Result<LocalCommandOutput, LocalCommandError>]

        func run(
            executable: String,
            arguments: [String],
            timeoutSeconds: TimeInterval,
            maxOutputBytes: Int
        ) throws -> LocalCommandOutput {
            guard let response = responses[executable] else {
                throw LocalCommandError.executableNotFound
            }
            return try response.get()
        }
    }

    private static func contains<T: NSView>(
        _ type: T.Type,
        in view: NSView
    ) -> Bool {
        if view is T { return true }
        return view.subviews.contains { contains(type, in: $0) }
    }
}
