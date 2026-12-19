import DaVinciKit
import Foundation

/// App-runner checks for P17.5 and P17.7. They use fake ports, hosts and
/// processes so no SSH connection, socket or WebView is needed. The hostile
/// cases prove a remote value cannot become an SSH option, a local scheme, a
/// path escape, or an extra shell word.
@MainActor
public enum RemoteChecks {
    public static func run(_ check: (String, Bool) -> Void) {
        hostChecks(check)
        loopbackChecks(check)
        commandChecks(check)
        forwarderChecks(check)
        coordinatorChecks(check)
        profileChecks(check)
        fileDropChecks(check)
        uploadSessionChecks(check)
        connectionReasonChecks(check)
        remoteDiagnosticChecks(check)
    }

    private static func connectionReasonChecks(_ check: (String, Bool) -> Void) {
        func reason(_ detail: String, port: UInt16? = nil) -> String {
            TerminalFailure.remoteUnreachable(detail: detail).connectionReason(port: port)
        }

        check(
            "remote reason: an unresolved host becomes one sentence",
            reason("ssh: Could not resolve hostname build.example: nodename nor servname provided, or not known")
                == "The host name could not be found."
        )
        check(
            "remote reason: a refused connection names the port",
            reason("ssh: connect to host build.example port 2222: Connection refused", port: 2222)
                == "The connection was refused on port 2222."
        )
        check(
            "remote reason: a refused connection without a port stays short",
            reason("ssh: connect to host build.example port 22: Connection refused")
                == "The connection was refused."
        )
        check(
            "remote reason: a timeout becomes one sentence",
            reason("ssh: connect to host build.example port 22: Operation timed out")
                == "The connection timed out."
        )
        check(
            "remote reason: a changed host key is named",
            reason("Host key verification failed.") == "The saved host key does not match this machine."
        )
        check(
            "remote reason: a rejected login is named",
            reason("Permission denied (publickey).") == "The server rejected the login."
        )
        check(
            "remote reason: unknown text passes through unchanged",
            reason("The SSH transport could not start.")
                == "The SSH transport could not start."
        )
        check(
            "remote reason: an engine mismatch keeps its own detail",
            TerminalFailure.versionMismatch(detail: "The terminal engines differ.")
                .connectionReason() == "The terminal engines differ."
        )
    }

    private static func remoteDiagnosticChecks(_ check: (String, Bool) -> Void) {
        func reason(_ detail: String, port: UInt16? = nil) -> String {
            TerminalFailure.remoteUnreachable(detail: detail).connectionReason(port: port)
        }

        check(
            "remote diagnostic: an unknown host key is named",
            reason("The authenticity of host 'build.example (192.0.2.1)' can't be established.")
                == "This machine's host key is not yet trusted."
        )
        check(
            "remote diagnostic: a host key prompt is classified as untrusted",
            reason("Are you sure you want to continue connecting (yes/no/[fingerprint])?")
                == "This machine's host key is not yet trusted."
        )
        check(
            "remote diagnostic: DNS spoofing is classified as changed host key",
            reason("POSSIBLE DNS SPOOFING DETECTED!")
                == "The saved host key does not match this machine."
        )
        check(
            "remote diagnostic: a changed host key banner line is named",
            reason("@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @")
                == "The saved host key does not match this machine."
        )
        check(
            "remote diagnostic: unknown host key is not misclassified as unresolved host",
            reason("Unknown host key for build.example.")
                == "The saved host key does not match this machine."
        )
        check(
            "remote diagnostic: too many auth failures is named",
            reason("Too many authentication failures for guest")
                == "The server rejected the login."
        )
        check(
            "remote diagnostic: authentication failed is named",
            reason("Authentication failed.") == "The server rejected the login."
        )
        check(
            "remote diagnostic: generic timeout is classified",
            reason("ssh: connect to host build.example port 22: timeout")
                == "The connection timed out."
        )
        check(
            "remote diagnostic: unknown multiline text normalizes to one clean line",
            reason("  \u{1b}ssh: kex failed\r\n\treset by peer\u{07}  ")
                == "ssh: kex failed reset by peer"
        )
        check(
            "remote diagnostic: enum raw values match the C ABI",
            RemoteDiagnostic.Kind.stderr.rawValue == 1
                && RemoteDiagnostic.Kind.hostKeyChanged.rawValue == 2
                && RemoteDiagnostic.Kind.hostKeyUnknown.rawValue == 3
                && RemoteDiagnostic.Kind.authenticationFailed.rawValue == 4
        )
        check(
            "remote diagnostic: value equality compares kind and text",
            RemoteDiagnostic(kind: .stderr, text: "Connection refused")
                == RemoteDiagnostic(kind: .stderr, text: "Connection refused")
        )
        if let client = try? DavinciClient(onWake: {}) {
            check(
                "remote diagnostic: a fresh client reports no diagnostic",
                client.remoteDiagnostic() == nil
            )
        } else {
            check("remote diagnostic: a fresh client can be created", false)
        }
    }

    private static func hostChecks(_ check: (String, Bool) -> Void) {
        check("remote host: user@host is accepted", RemoteSSHHost("guest@mac.local") != nil)
        check("remote host: an option-like name is rejected", RemoteSSHHost("-oProxyCommand=bad") == nil)
        check("remote host: an empty name is rejected", RemoteSSHHost("") == nil)
        check("remote host: whitespace is rejected", RemoteSSHHost("user name") == nil)
        check("remote host: a newline is rejected", RemoteSSHHost("host\ncommand") == nil)
        check("remote host: a control character is rejected", RemoteSSHHost("host\u{7}") == nil)
        check(
            "remote host: the length bound is enforced",
            RemoteSSHHost(String(repeating: "a", count: RemoteSSHHost.maximumLength + 1)) == nil
        )
        check(
            "remote host: the exact length bound is accepted",
            RemoteSSHHost(String(repeating: "a", count: RemoteSSHHost.maximumLength)) != nil
        )
        check("remote host: a carriage return is rejected", RemoteSSHHost("host\rcommand") == nil)
        check("remote host: a NUL is rejected", RemoteSSHHost("host\u{0}") == nil)
        check("remote host: a line separator is rejected", RemoteSSHHost("host\u{2028}command") == nil)
        check("remote host: embedded option text is rejected", RemoteSSHHost("host -oProxyCommand=bad") == nil)
    }

    private static func loopbackChecks(_ check: (String, Bool) -> Void) {
        func address(_ text: String) -> RemoteLoopbackAddress? {
            guard let url = URL(string: text) else { return nil }
            return RemoteLoopback.address(for: url)
        }

        check(
            "remote loopback: localhost maps to remote IPv4",
            address("http://localhost:3000") == RemoteLoopbackAddress(
                scheme: "http",
                host: "127.0.0.1",
                port: 3000
            )
        )
        check("remote loopback: https default port is 443", address("https://localhost")?.port == 443)
        check("remote loopback: 127.1 is loopback", address("http://127.1:8080")?.port == 8080)
        check(
            "remote loopback: IPv6 maps to remote ::1",
            address("http://[::1]:3000") == RemoteLoopbackAddress(
                scheme: "http",
                host: "::1",
                port: 3000
            )
        )
        check("remote loopback: mapped IPv4 is loopback", address("http://[::ffff:127.0.0.1]:3000") != nil)
        check("remote loopback: a lookalike host is not loopback", address("http://localhost.example.com:3000") == nil)
        check("remote loopback: another IPv4 is not loopback", address("http://128.0.0.1:3000") == nil)
        check("remote loopback: a bare short 127 form is not loopback", address("http://127") == nil)
        check("remote loopback: only HTTP(S) is forwarded", address("ftp://localhost:21") == nil)
        check("remote loopback: a file URL is not forwarded", address("file:///tmp/index.html") == nil)
        check("remote loopback: port zero is rejected", address("http://localhost:0") == nil)

        let url = URL(string: "http://localhost:3000/app?q=1#top")!
        let local = RemoteLoopback.forwardedURL(for: url, localPort: 41000)
        check(
            "remote loopback: forwarding keeps the path, query and fragment",
            local?.absoluteString == "http://127.0.0.1:41000/app?q=1#top"
        )
        check(
            "remote loopback: an address alone builds a local URL",
            RemoteLoopback.localURL(
                for: RemoteLoopbackAddress(scheme: "https", host: "127.0.0.1", port: 3000),
                localPort: 4443
            )?.absoluteString == "https://127.0.0.1:4443"
        )

        check(
            "remote loopback: an uppercase scheme and host still map",
            address("HTTP://LOCALHOST:3000")?.host == "127.0.0.1"
        )
        check(
            "remote loopback: a trailing host dot is loopback",
            address("http://localhost.:3000")?.host == "127.0.0.1"
        )
        check(
            "remote loopback: userinfo cannot redirect the forward",
            address("http://evil@localhost:3000")?.host == "127.0.0.1"
        )
        check(
            "remote loopback: an encoded host suffix is not loopback",
            address("http://localhost%2Eexample.com:3000") == nil
        )
        check(
            "remote loopback: a javascript URL is not forwarded",
            address("javascript://localhost/%0Aalert(1)") == nil
        )
        check(
            "remote loopback: a data URL is not forwarded",
            address("data:text/html,<script>alert(1)</script>") == nil
        )
        check("remote loopback: another IPv6 address is not loopback", address("http://[::2]:3000") == nil)
        check(
            "remote loopback: the maximum port is accepted",
            address("http://localhost:65535")?.port == 65535
        )
    }

    private static func commandChecks(_ check: (String, Bool) -> Void) {
        let machine = RemoteSSHHost("guest@mac.local")!
        let address = RemoteLoopbackAddress(scheme: "http", host: "127.0.0.1", port: 3000)
        let command = RemotePortForwarder.command(
            machine: machine,
            address: address,
            localPort: 41000
        )
        check("remote forward: uses the system SSH", command.executable == "/usr/bin/ssh")
        check("remote forward: runs without a command", command.arguments.contains("-N"))
        check(
            "remote forward: exits when the forward fails",
            command.arguments.joined(separator: " ").contains("ExitOnForwardFailure=yes")
        )
        check(
            "remote forward: binds loopback and names both ports",
            command.arguments.joined(separator: " ").contains("-L 127.0.0.1:41000:127.0.0.1:3000")
        )
        check("remote forward: ends options before the host", command.arguments.suffix(2) == ["--", "guest@mac.local"])

        let ipv6 = RemoteLoopbackAddress(scheme: "http", host: "::1", port: 3000)
        check(
            "remote forward: an IPv6 remote target is bracketed",
            ipv6.sshForwardTarget == "[::1]:3000"
        )

        // A host with shell punctuation is safe because it is one argv word.
        let punctuation = RemoteSSHHost("guest;open@mac.local")!
        let inert = RemotePortForwarder.command(
            machine: punctuation,
            address: address,
            localPort: 41000
        )
        check(
            "remote forward: shell punctuation in a host stays one argument",
            inert.arguments.last == "guest;open@mac.local"
                && inert.arguments.filter { $0.contains(";open") }.count == 1
        )
        check(
            "remote forward: SSH options end before the hostile-looking host",
            inert.arguments.suffix(2) == ["--", "guest;open@mac.local"]
        )
    }

    private static func forwarderChecks(_ check: (String, Bool) -> Void) {
        let pane = UUID()
        let otherPane = UUID()
        let machine = RemoteSSHHost("guest@mac.local")!
        let url = URL(string: "http://localhost:3000/app")!

        let launcher = FakeRemoteLauncher()
        let forwarder = RemotePortForwarder(
            launcher: launcher,
            ports: FakePorts(unavailable: [], ephemeral: 41000)
        )
        do {
            let forward = try forwarder.forward(pane: pane, machine: machine, url: url)
            check(
                "remote forward: prefers the remote port",
                forward.localPort == 3000 && !forward.portWasRemapped
            )
            check(
                "remote forward: keeps the requested path",
                forward.localURL.absoluteString == "http://127.0.0.1:3000/app"
            )
            check("remote forward: starts one process", launcher.commands.count == 1)
            check("remote forward: the process is running", launcher.processes.first?.isRunning == true)
            check("remote forward: one forward is active", forwarder.activeForwardCount == 1)

            let reused = try forwarder.forward(pane: pane, machine: machine, url: url)
            check("remote forward: the same pane and origin reuse", reused.reusedForward)
            check("remote forward: reuse starts nothing", launcher.commands.count == 1)
        } catch {
            check("remote forward: the first forward did not fail", false)
        }

        let conflictLauncher = FakeRemoteLauncher()
        let conflictForwarder = RemotePortForwarder(
            launcher: conflictLauncher,
            ports: FakePorts(unavailable: [3000], ephemeral: 41000)
        )
        do {
            let remapped = try conflictForwarder.forward(
                pane: pane,
                machine: machine,
                url: url
            )
            check("remote forward: a port conflict is remapped", remapped.localPort == 41000)
            check("remote forward: a remap is reported", remapped.portWasRemapped)
            check(
                "remote forward: the local URL uses the chosen port",
                remapped.localURL.absoluteString == "http://127.0.0.1:41000/app"
            )

            let secondPane = try conflictForwarder.forward(
                pane: otherPane,
                machine: machine,
                url: url
            )
            check("remote forward: another pane gets its own forward", secondPane.pane == otherPane)
            check("remote forward: two processes are running", conflictLauncher.commands.count == 2)
            check("remote forward: two forwards are active", conflictForwarder.activeForwardCount == 2)

            conflictForwarder.close(pane: pane)
            check("remote forward: closing a pane stops its process", conflictLauncher.processes[0].terminated)
            check("remote forward: closing a pane keeps the other", !conflictLauncher.processes[1].terminated)
            check("remote forward: one forward remains", conflictForwarder.activeForwardCount == 1)

            conflictForwarder.close(pane: otherPane)
            check("remote forward: closing the last pane leaves none", conflictForwarder.activeForwardCount == 0)
            check("remote forward: the second process stopped", conflictLauncher.processes[1].terminated)
        } catch {
            check("remote forward: the remapped forward did not fail", false)
        }

        let failing = FakeRemoteLauncher()
        failing.failNext = true
        let failingForwarder = RemotePortForwarder(
            launcher: failing,
            ports: FakePorts(unavailable: [], ephemeral: 41000)
        )
        do {
            _ = try failingForwarder.forward(pane: pane, machine: machine, url: url)
            check("remote forward: a launch failure is reported", false)
        } catch let error as RemoteForwardError {
            check("remote forward: a launch failure is reported", error == .launchFailed)
            check("remote forward: a launch failure leaves no forward", failingForwarder.activeForwardCount == 0)
        } catch {
            check("remote forward: a launch failure is the expected error", false)
        }

        let noPort = RemotePortForwarder(
            launcher: FakeRemoteLauncher(),
            ports: FakePorts(unavailable: [3000], ephemeral: nil)
        )
        do {
            _ = try noPort.forward(pane: pane, machine: machine, url: url)
            check("remote forward: a missing port is reported", false)
        } catch let error as RemoteForwardError {
            check("remote forward: a missing port is reported", error == .noLocalPort)
        } catch {
            check("remote forward: a missing port is the expected error", false)
        }

        do {
            _ = try noPort.forward(
                pane: pane,
                machine: machine,
                url: URL(string: "https://example.com/")!
            )
            check("remote forward: a non-loopback URL is refused", false)
        } catch let error as RemoteForwardError {
            check("remote forward: a non-loopback URL is refused", error == .notLoopback)
        } catch {
            check("remote forward: a non-loopback URL is the expected failure", false)
        }
    }

    private static func coordinatorChecks(_ check: (String, Bool) -> Void) {
        let terminal = UUID()
        let pane = UUID()
        let secondPane = UUID()
        let thirdPane = UUID()
        let machine = RemoteSSHHost("guest@mac.local")!
        let otherMachine = RemoteSSHHost("other@mac.local")!
        let host = FakeRemoteBrowserHost(ids: [pane, secondPane, thirdPane])
        let launcher = FakeRemoteLauncher()
        let coordinator = RemoteBrowserCoordinator(
            host: host,
            forwarder: RemotePortForwarder(
                launcher: launcher,
                ports: FakePorts(unavailable: [], ephemeral: 41000)
            ),
            profiles: RemoteBrowserProfileStore(fileURL: nil)
        )

        do {
            let opened = try coordinator.open(
                URL(string: "http://localhost:3000/app")!,
                from: machine,
                beside: terminal
            )
            check("remote browser: a loopback link opens a pane", opened.pane == pane)
            check(
                "remote browser: the pane loads the forwarded URL",
                opened.localURL.absoluteString == "http://127.0.0.1:3000/app"
            )
            check(
                "remote browser: the host receives the machine and store",
                host.opened.first?.machine == machine
                    && host.opened.first?.store == coordinator.dataStore(for: machine)
            )
            check("remote browser: the forward belongs to the new pane", host.opened.first?.id == pane)
            check("remote browser: one forward is active", coordinator.activeForwardCount == 1)

            let reused = try coordinator.open(
                URL(string: "http://localhost:3000/docs")!,
                from: machine,
                beside: terminal
            )
            check("remote browser: the same remote origin reuses a pane", reused.reusedPane)
            check("remote browser: reuse focuses the pane", host.focused == [pane])
            check("remote browser: reuse starts no process", launcher.commands.count == 1)

            let another = try coordinator.open(
                URL(string: "http://localhost:4000/")!,
                from: machine,
                beside: terminal
            )
            check("remote browser: another origin opens another pane", another.pane == secondPane)
            check("remote browser: another origin starts a process", launcher.commands.count == 2)

            coordinator.paneClosed(pane)
            check("remote browser: closing a pane stops its forward", launcher.processes[0].terminated)
            check("remote browser: another pane keeps its forward", !launcher.processes[1].terminated)
            check("remote browser: one forward survives", coordinator.activeForwardCount == 1)

            _ = try coordinator.open(
                URL(string: "http://localhost:5000/")!,
                from: otherMachine,
                beside: terminal
            )
            check("remote browser: another machine gets another pane", host.opened.count == 3)
            check(
                "remote browser: machines get different data stores",
                coordinator.dataStore(for: machine) != coordinator.dataStore(for: otherMachine)
            )

            coordinator.machineClosed(machine)
            check("remote browser: closing a machine stops its forwards", launcher.processes[1].terminated)
            check("remote browser: another machine is untouched", !launcher.processes[2].terminated)
            coordinator.closeAll()
            check("remote browser: close all stops everything", launcher.processes[2].terminated)
            check("remote browser: close all leaves no forward", coordinator.activeForwardCount == 0)
        } catch {
            check("remote browser: the routing checks did not fail", false)
        }

        let refusingHost = FakeRemoteBrowserHost(ids: [UUID()])
        refusingHost.refuse = true
        let refusingLauncher = FakeRemoteLauncher()
        let refusing = RemoteBrowserCoordinator(
            host: refusingHost,
            forwarder: RemotePortForwarder(
                launcher: refusingLauncher,
                ports: FakePorts(unavailable: [], ephemeral: 41000)
            ),
            profiles: RemoteBrowserProfileStore(fileURL: nil)
        )
        do {
            _ = try refusing.open(
                URL(string: "http://127.0.0.1:3000/")!,
                from: machine,
                beside: terminal
            )
            check("remote browser: a refused pane is reported", false)
        } catch let error as RemoteBrowserError {
            check("remote browser: a refused pane is reported", error == .paneRefused)
            check("remote browser: a refused pane leaves no process", refusingLauncher.processes.allSatisfy { $0.terminated })
            check("remote browser: a refused pane leaves no forward", refusing.activeForwardCount == 0)
        } catch {
            check("remote browser: a refused pane is the expected error", false)
        }
    }

    private static func profileChecks(_ check: (String, Bool) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-remote-\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent(RemoteBrowserProfileStore.fileName)
        defer { try? FileManager.default.removeItem(at: directory) }

        let machine = RemoteSSHHost("guest@mac.local")!
        let other = RemoteSSHHost("other@mac.local")!

        let firstStore = RemoteBrowserProfileStore(fileURL: file)
        let first = firstStore.profile(for: machine)
        let repeated = firstStore.profile(for: machine)
        let second = firstStore.profile(for: other)
        check("remote profile: one machine keeps one identifier", first.identifier == repeated.identifier)
        check("remote profile: two machines differ", first.identifier != second.identifier)
        check(
            "remote profile: the data store is that profile",
            first.dataStoreKind == .profile(first.identifier)
                && second.dataStoreKind == .profile(second.identifier)
        )

        let reloaded = RemoteBrowserProfileStore(fileURL: file)
        check(
            "remote profile: the identifier survives a reload",
            reloaded.identifier(for: machine) == first.identifier
        )
        check("remote profile: reload sees both machines", reloaded.machineCount == 2)

        reloaded.removeProfile(for: machine)
        check("remote profile: removal forgets the machine", reloaded.identifier(for: machine) == nil)
        let recreated = reloaded.profile(for: machine)
        check("remote profile: a new profile uses a new identifier", recreated.identifier != first.identifier)

        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try? Data("not json".utf8).write(to: file)
        let corrupt = RemoteBrowserProfileStore(fileURL: file)
        check("remote profile: a corrupt map starts empty", corrupt.machineCount == 0)
        check(
            "remote profile: a corrupt map still creates a profile",
            corrupt.profile(for: machine).identifier != first.identifier
        )

        let unsupported = """
            {"version":99,"machines":{"guest@mac.local":"\(UUID().uuidString)"}}
            """
        try? Data(unsupported.utf8).write(to: file)
        check(
            "remote profile: an unknown schema version is ignored",
            RemoteBrowserProfileStore(fileURL: file).machineCount == 0
        )

        let valid = UUID()
        let mixed = """
            {"version":1,"machines":{"guest@mac.local":"not-a-uuid","other@mac.local":"\(valid.uuidString)"}}
            """
        try? Data(mixed.utf8).write(to: file)
        let recovered = RemoteBrowserProfileStore(fileURL: file)
        check(
            "remote profile: an invalid identifier is skipped",
            recovered.identifier(for: machine) == nil
        )
        check(
            "remote profile: a valid identifier survives a hostile map",
            recovered.identifier(for: other) == valid
        )

        let memory = RemoteBrowserProfileStore(fileURL: nil)
        check("remote profile: a memory store works", memory.profile(for: machine).machine == machine)
        check("remote profile: a memory store does not persist", memory.machineCount == 1)
    }

    private static func fileDropChecks(_ check: (String, Bool) -> Void) {
        let machine = RemoteSSHHost("guest@mac.local")!
        let planner = RemoteFileDropPlanner()
        let local = URL(fileURLWithPath: "/tmp/local file's.txt")
        let otherLocal = URL(fileURLWithPath: "/tmp/local file's.txt")
        let second = URL(fileURLWithPath: "/tmp/other.txt")

        do {
            let upload = try planner.plan(
                files: [local, second],
                machine: machine,
                remoteDirectory: "/Users/guest/dev/"
            )
            check(
                "remote drop: the remote directory is normalized",
                upload.remoteDirectory == "/Users/guest/dev"
            )
            check(
                "remote drop: remote paths use the remote directory",
                upload.remotePaths == ["/Users/guest/dev/local file's.txt", "/Users/guest/dev/other.txt"]
            )
            check(
                "remote drop: paste text quotes remote paths",
                upload.pasteText == "'/Users/guest/dev/local file'\\''s.txt' /Users/guest/dev/other.txt"
            )
            check("remote drop: one command per file", upload.commands.count == 2)
            check("remote drop: uses the system scp", upload.commands[0].executable == "/usr/bin/scp")
            check(
                "remote drop: the remote target is quoted",
                upload.commands[0].arguments.last == "guest@mac.local:'/Users/guest/dev/local file'\\''s.txt'"
            )
            check(
                "remote drop: the local path is one argv word",
                upload.commands[0].arguments.contains("/tmp/local file's.txt")
            )
            check(
                "remote drop: no command contains the local path as the remote target",
                upload.commands[0].arguments.last?.hasPrefix("guest@mac.local:") == true
            )
        } catch {
            check("remote drop: a valid drop did not fail", false)
        }

        do {
            let upload = try planner.plan(
                files: [local, otherLocal],
                machine: machine,
                remoteDirectory: "/"
            )
            check(
                "remote drop: duplicate names in one drop are unique",
                upload.remotePaths.count == 2 && upload.remotePaths[0] != upload.remotePaths[1]
            )
            check("remote drop: the first duplicate keeps its name", upload.remotePaths[0] == "/local file's.txt")
            check(
                "remote drop: the second duplicate gets a suffix",
                upload.remotePaths[1] == "/local file's-2.txt"
            )
        } catch {
            check("remote drop: the duplicate drop did not fail", false)
        }

        func rejects(
            _ name: String,
            files: [URL],
            directory: String
        ) {
            do {
                _ = try planner.plan(files: files, machine: machine, remoteDirectory: directory)
                check(name, false)
            } catch {
                check(name, true)
            }
        }

        rejects(
            "remote drop: a relative directory is rejected",
            files: [local],
            directory: "dev"
        )
        rejects(
            "remote drop: a parent component is rejected",
            files: [local],
            directory: "/Users/guest/../root"
        )
        rejects(
            "remote drop: a current component is rejected",
            files: [local],
            directory: "/Users/./guest"
        )
        rejects(
            "remote drop: a control character is rejected",
            files: [local],
            directory: "/Users/guest\ndev"
        )
        rejects(
            "remote drop: a non-file URL is not an upload",
            files: [URL(string: "https://example.com/a.txt")!],
            directory: "/tmp"
        )
        rejects(
            "remote drop: an empty drop is rejected",
            files: [],
            directory: "/tmp"
        )
        rejects(
            "remote drop: a NUL in the directory is rejected",
            files: [local],
            directory: "/Users/guest\u{0}dev"
        )

        do {
            let hostile = try planner.plan(
                files: [
                    URL(fileURLWithPath: "/tmp/evil\nname.txt"),
                    URL(fileURLWithPath: "/tmp/.."),
                    URL(fileURLWithPath: "/tmp/-rf"),
                ],
                machine: machine,
                remoteDirectory: "/Users/guest//drop//"
            )
            check(
                "remote drop: control characters are stripped from a name",
                hostile.remotePaths[0] == "/Users/guest/drop/evil-name.txt"
            )
            check(
                "remote drop: a dot name cannot escape the directory",
                hostile.remotePaths[1] == "/Users/guest/drop/file"
            )
            check(
                "remote drop: a leading dash is inside the directory",
                hostile.remotePaths[2] == "/Users/guest/drop/-rf"
            )
            check(
                "remote drop: every remote path stays under the chosen directory",
                hostile.remotePaths.allSatisfy { $0.hasPrefix("/Users/guest/drop/") }
            )
            check(
                "remote drop: a hostile name adds no shell word",
                hostile.commands.allSatisfy { command in
                    command.arguments.count == 5
                        && command.arguments.last?.hasPrefix("guest@mac.local:") == true
                        && command.arguments.last?.contains("/Users/guest/drop/") == true
                }
            )
        } catch {
            check("remote drop: a hostile name did not fail", false)
        }

        do {
            let root = try planner.plan(
                files: [local],
                machine: machine,
                remoteDirectory: "/"
            )
            check("remote drop: the root directory is accepted", root.remotePaths == ["/local file's.txt"])
        } catch {
            check("remote drop: the root directory did not fail", false)
        }
    }

    private static func uploadSessionChecks(_ check: (String, Bool) -> Void) {
        let machine = RemoteSSHHost("guest@mac.local")!
        let planner = RemoteFileDropPlanner()
        guard let upload = try? planner.plan(
            files: [
                URL(fileURLWithPath: "/tmp/one.txt"),
                URL(fileURLWithPath: "/tmp/two.txt"),
            ],
            machine: machine,
            remoteDirectory: "/Users/guest/dev"
        ) else {
            check("remote upload: the test drop was planned", false)
            return
        }

        let launcher = FakeRemoteLauncher()
        let session = RemoteFileUploadSession(upload: upload, launcher: launcher)
        var result: Result<RemoteFileUpload, RemoteFileUploadFailure>?
        session.start { result = $0 }

        check("remote upload: the first command starts", launcher.commands.count == 1)
        check("remote upload: the session is running", session.isRunning)
        launcher.processes[0].finish(0)
        check("remote upload: the second command follows", launcher.commands.count == 2)
        check("remote upload: one file is complete", session.completedCount == 1)
        launcher.processes[1].finish(0)
        check(
            "remote upload: all files finish successfully",
            result == .success(upload)
        )
        check("remote upload: the session is done", !session.isRunning)

        let failing = FakeRemoteLauncher()
        let failingSession = RemoteFileUploadSession(upload: upload, launcher: failing)
        var failedResult: Result<RemoteFileUpload, RemoteFileUploadFailure>?
        failingSession.start { failedResult = $0 }
        failing.processes[0].finish(1)
        check(
            "remote upload: a failed command stops the drop",
            failedResult == .failure(.commandFailed(index: 0, status: 1))
        )
        check("remote upload: no later command runs after failure", failing.commands.count == 1)

        let launchFailure = FakeRemoteLauncher()
        launchFailure.failNext = true
        let refusedSession = RemoteFileUploadSession(upload: upload, launcher: launchFailure)
        var refusedResult: Result<RemoteFileUpload, RemoteFileUploadFailure>?
        refusedSession.start { refusedResult = $0 }
        check(
            "remote upload: a launch failure is reported",
            refusedResult == .failure(.launchFailed(index: 0))
        )

        let cancelledLauncher = FakeRemoteLauncher()
        let cancelledSession = RemoteFileUploadSession(
            upload: upload,
            launcher: cancelledLauncher
        )
        var cancelledResult: Result<RemoteFileUpload, RemoteFileUploadFailure>?
        cancelledSession.start { cancelledResult = $0 }
        cancelledSession.cancel()
        check("remote upload: cancel stops the running command", cancelledLauncher.processes[0].terminated)
        check(
            "remote upload: cancel is reported",
            cancelledResult == .failure(.cancelled)
        )
        check("remote upload: cancel starts no later command", cancelledLauncher.commands.count == 1)
    }
}

@MainActor
private final class FakeRemoteLauncher: RemoteCommandLaunching {
    var commands: [RemoteCommand] = []
    var processes: [FakeRemoteProcess] = []
    var failNext = false

    func launch(_ command: RemoteCommand) throws -> any RemoteCommandProcess {
        if failNext {
            failNext = false
            throw FakeLaunchError.failed
        }
        commands.append(command)
        let process = FakeRemoteProcess()
        processes.append(process)
        return process
    }
}

@MainActor
private final class FakeRemoteProcess: RemoteCommandProcess {
    var isRunning = true
    var onExit: ((Int32) -> Void)?
    var terminated = false

    func terminate() {
        terminated = true
        isRunning = false
    }

    func finish(_ status: Int32) {
        isRunning = false
        onExit?(status)
    }
}

private enum FakeLaunchError: Error {
    case failed
}

private struct FakePorts: LocalPortAllocating {
    let unavailable: Set<UInt16>
    let ephemeral: UInt16?

    func isAvailable(_ port: UInt16) -> Bool {
        !unavailable.contains(port)
    }

    func allocateEphemeral() -> UInt16? {
        ephemeral
    }
}

@MainActor
private final class FakeRemoteBrowserHost: RemoteBrowserHost {
    struct Opened: Equatable {
        let id: UUID
        let machine: RemoteSSHHost
        let terminal: UUID
        let url: URL
        let store: BrowserDataStoreKind
    }

    var ids: [UUID]
    var panes: [RemoteBrowserPane] = []
    var opened: [Opened] = []
    var focused: [UUID] = []
    var refuse = false

    init(ids: [UUID]) {
        self.ids = ids
    }

    func makeRemoteBrowserPaneID() -> UUID {
        ids.removeFirst()
    }

    func remoteBrowserPanes(machine: RemoteSSHHost) -> [RemoteBrowserPane] {
        panes
    }

    func openRemoteBrowserPane(
        id: UUID,
        machine: RemoteSSHHost,
        beside terminal: UUID,
        url: URL,
        dataStore: BrowserDataStoreKind
    ) -> Bool {
        guard !refuse else { return false }
        opened.append(
            Opened(
                id: id,
                machine: machine,
                terminal: terminal,
                url: url,
                store: dataStore
            )
        )
        panes.append(RemoteBrowserPane(id: id, url: url))
        return true
    }

    func focusRemoteBrowserPane(_ pane: UUID) {
        focused.append(pane)
    }
}
