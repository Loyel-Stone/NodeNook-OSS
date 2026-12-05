import Darwin
import Foundation

/// General Linux management transport. The caller supplies a reviewed command and
/// binds any write authorization before invoking this transport. No implicit retry.
public enum PublicSSH {
    public static func execute(configuration: NodeConfiguration, command: String,
                               password: Data? = nil, writes: Bool = false,
                               timeoutSeconds: TimeInterval = 60) async throws -> Data {
        guard timeoutSeconds.isFinite, (1...900).contains(timeoutSeconds) else {
            throw NodeNookError.configuration(L10n.text("操作等待时间必须在 1–900 秒之间。"))
        }
        let job = PublicSSHJob(configuration: configuration, command: command, password: password, writes: writes, timeoutSeconds: timeoutSeconds)
        return try await withTaskCancellationHandler {
            try await Task.detached { try job.perform() }.value
        } onCancel: { job.cancel() }
    }
}

/// Adapted from v1 MaintenanceJob: strict isolated host pins, one-time Askpass,
/// bounded diagnostics/output, asynchronous work and cancellation remain intact.
private final class PublicSSHJob: @unchecked Sendable {
    let configuration: NodeConfiguration
    let command: String
    let writes: Bool
    let timeoutSeconds: TimeInterval
    private var password: Data?
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var timedOut = false

    init(configuration: NodeConfiguration, command: String, password: Data?, writes: Bool, timeoutSeconds: TimeInterval) {
        self.configuration = configuration; self.command = command; self.password = password; self.writes = writes
        self.timeoutSeconds = timeoutSeconds
    }
    func cancel() {
        let child = lock.withLock { cancelled = true; return process }
        if let child, child.isRunning {
            child.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
            }
        }
    }

    func perform() throws -> Data {
        guard !lock.withLock({ cancelled }) else { throw MaintenanceError.cancelled }
        let connection = try PublicSSHLaunch(configuration: configuration, password: password, mode: .command, command: command)
        defer {
            connection.close()
            if var value = password { value.resetBytes(in: 0..<value.count) }
            password = nil
        }
        let child = Process(), output = Pipe(), errors = Pipe()
        connection.configure(child)
        child.standardInput = FileHandle.nullDevice; child.standardOutput = output; child.standardError = errors
        let diagnostics = PublicSSHDiagnostics()
        errors.fileHandleForReading.readabilityHandler = { handle in
            let part = handle.availableData
            if part.isEmpty { handle.readabilityHandler = nil } else { diagnostics.append(part) }
        }
        defer { errors.fileHandleForReading.readabilityHandler = nil }
        try lock.withLock {
            guard !cancelled else { throw MaintenanceError.cancelled }
            do { try child.run(); process = child } catch { throw MaintenanceError.localTransport }
        }
        connection.authenticate(processID: child.processIdentifier)
        let timer = DispatchWorkItem { [self] in
            lock.withLock { timedOut = true }; cancel()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timer)
        defer { timer.cancel(); if child.isRunning { child.terminate() }; child.waitUntilExit() }
        var bytes = Data()
        do {
            // A pipe read must also be cancellable if a descendant inherited the
            // output descriptor. Poll in short intervals rather than waiting for EOF.
            let descriptor = output.fileHandleForReading.fileDescriptor
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { throw MaintenanceError.localTransport }
            var buffer = [UInt8](repeating: 0, count: 8192)
            while !lock.withLock({ cancelled }) {
                var readiness = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
                let ready = poll(&readiness, 1, 100)
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw MaintenanceError.localTransport
                }
                if ready == 0 { continue }
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    throw MaintenanceError.localTransport
                }
                guard bytes.count + count <= 131072 else { cancel(); throw NodeNookError.invalidResponse }
                bytes.append(contentsOf: buffer.prefix(count))
            }
        } catch {
            cancel()
            if writes { throw MaintenanceError.outcomeUnknown }
            throw NodeNookError.invalidResponse
        }
        child.waitUntilExit()
        let state = lock.withLock { let result = (cancelled, timedOut); process = nil; return result }
        if state.1 { throw writes ? MaintenanceError.outcomeUnknown : MaintenanceError.timeout }
        if state.0 { throw writes ? MaintenanceError.outcomeUnknown : MaintenanceError.cancelled }
        guard child.terminationStatus == 0 else {
            if writes { throw MaintenanceError.outcomeUnknown }
            throw NodeNookError.ssh(diagnostics.failure(status: child.terminationStatus, proxy: connection.usesProxyOrJump))
        }
        return bytes
    }
}

/// Same pinned identity and one-time password channel for commands, PTY sessions and SFTP.
struct PublicSSHLaunch {
    enum Mode { case command, terminal, sftp }
    let arguments: [String]
    let environment: [String: String]
    let directory: URL
    let usesProxyOrJump: Bool
    private let broker: OneTimePasswordBroker?

    init(configuration config: NodeConfiguration, password: Data?, mode: Mode, command: String? = nil) throws {
        if let command { try Self.validateCommand(command) }
        guard SSHHostKey.isIPAddress(config.host), config.sshPort > 0,
              config.sshUser.range(of: "^[a-z_][a-z0-9_-]{0,31}$", options: .regularExpression) != nil else {
            throw NodeNookError.configuration(L10n.text("请检查服务器 IP、SSH 用户和操作内容。"))
        }
        let pin = try SSHHostKey(config.sshHostKey)
        let method = try config.connectionMethod.validated()
        let work = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nodenook-public-ssh-" + UUID().uuidString, isDirectory: true)
        try SSHIdentityFiles.directory(work, create: true)
        var prepared = false
        defer { if !prepared { try? FileManager.default.removeItem(at: work) } }
        let known = work.appendingPathComponent("known_hosts")
        try SSHIdentityFiles.writeNew(Data(("nodenook-public-target " + pin.publicKey + "\n" + method.knownHostsEntries()).utf8), to: known)
        let identity = config.identityFile.map { URL(fileURLWithPath: $0) }
        let agentSocket = config.useAgent ? ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] : nil
        if config.useAgent, agentSocket == nil { throw NodeNookError.configuration(L10n.text("未检测到 SSH Agent，请解锁 Agent 或选择密钥文件。")) }
        if let agentSocket { try SSHFilePath.validate(agentSocket) }
        var arguments = ["-F", "/dev/null", mode == .terminal ? "-tt" : "-T", "-o", "StrictHostKeyChecking=yes",
            "-o", "HostKeyAlias=nodenook-public-target", "-o", "HostKeyAlgorithms=ssh-ed25519",
            "-o", SSHFilePath.option("UserKnownHostsFile", known.path), "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "UpdateHostKeys=no", "-o", "VerifyHostKeyDNS=no",
            "-o", agentSocket.map { SSHFilePath.option("IdentityAgent", $0) } ?? "IdentityAgent=none",
            "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "ClearAllForwardings=yes",
            "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "PermitLocalCommand=no",
            "-o", "AddKeysToAgent=no", "-o", "KbdInteractiveAuthentication=no", "-o", "GSSAPIAuthentication=no",
            "-o", "HostbasedAuthentication=no", "-o", "ConnectTimeout=10", "-o", "LogLevel=ERROR",
            "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2"]
        arguments += try method.openSSHArguments(knownHosts: known, identityFile: identity, agentSocket: agentSocket)
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        if let agentSocket { environment["SSH_AUTH_SOCK"] = agentSocket }
        var broker: OneTimePasswordBroker?
        if let password {
            guard let value = String(data: password, encoding: .utf8) else { throw MaintenanceError.invalidPassword }
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/NodeNookAskpass")
            let trust = try TrustedAskpassHelper.production(helper)
            let oneTime = try OneTimePasswordBroker(directory: work, secret: MaintenanceSecret(value), trustedIdentity: trust)
            broker = oneTime
            environment["SSH_ASKPASS"] = helper.path
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["NODENOOK_ASKPASS_SOCKET"] = oneTime.socketURL.path
            arguments += ["-o", "BatchMode=no", "-o", "PasswordAuthentication=yes", "-o", "PreferredAuthentications=password",
                "-o", "NumberOfPasswordPrompts=1", "-o", "PubkeyAuthentication=no", "-o", "IdentityFile=none"]
        } else if let identity {
            try SSHFilePath.validate(identity.path)
            var info = stat()
            guard lstat(identity.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw MaintenanceError.rejected }
            arguments += ["-o", "BatchMode=yes", "-o", "PasswordAuthentication=no", "-o", "PubkeyAuthentication=yes",
                "-o", "IdentitiesOnly=yes", "-o", SSHFilePath.option("IdentityFile", identity.path)]
        } else if agentSocket != nil {
            arguments += ["-o", "BatchMode=yes", "-o", "PasswordAuthentication=no", "-o", "PubkeyAuthentication=yes",
                "-o", "IdentitiesOnly=no", "-o", "IdentityFile=none"]
        } else { throw NodeNookError.configuration(L10n.text("请选择 SSH 密钥、Agent 或提供 SSH 密码。")) }
        if mode == .terminal {
            // The application owns the local session. Disable the client's local escape commands.
            arguments += ["-o", "EscapeChar=none"]
            environment["TERM"] = "xterm-256color"
        }
        if mode == .sftp { arguments.append("-s") }
        arguments += ["-p", String(config.sshPort), "-l", config.sshUser, "--", config.host]
        if mode == .sftp { arguments.append("sftp") }
        if let command { arguments.append(command) }
        self.arguments = arguments
        self.environment = environment
        self.directory = work
        self.broker = broker
        self.usesProxyOrJump = !method.isDirect
        prepared = true
    }

    static func validateCommand(_ command: String) throws {
        guard !command.isEmpty, command.utf8.count <= 131072, !command.utf8.contains(0) else {
            throw NodeNookError.configuration(L10n.text("请检查服务器 IP、SSH 用户和操作内容。"))
        }
    }

    func configure(_ child: Process) {
        child.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        child.arguments = arguments
        child.environment = environment
        child.currentDirectoryURL = directory
    }

    func authenticate(processID: pid_t) {
        broker?.start(sshPID: processID)
    }

    func close() {
        broker?.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

final class PublicSSHDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    func append(_ value: Data) { lock.withLock { bytes.append(value.prefix(max(0, 8192 - bytes.count))) } }
    func failure(status: Int32, proxy: Bool) -> TunnelFailure {
        lock.withLock { TunnelFailure.classify(String(decoding: bytes, as: UTF8.self), status: status, usesProxyOrJump: proxy) }
    }
}
