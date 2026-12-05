import Darwin
import Foundation

/// Runs OpenSSH with a real local PTY. The view owns rendering and keyboard input.
@MainActor public final class WorkspaceTerminalSession {
    private var connection: PublicSSHLaunch?
    private var child: Process?
    private var descriptor: Int32 = -1
    private var reader: DispatchSourceRead?
    private var writer: DispatchSourceWrite?
    private var input = Data()
    private let receive: (Data) -> Void
    private let ended: (Int32?) -> Void

    convenience init(configuration: NodeConfiguration, password: Data?, command: String?,
                     columns: Int, rows: Int, receive: @escaping (Data) -> Void,
                     ended: @escaping (Int32?) -> Void) throws {
        let launch = try PublicSSHLaunch(configuration: configuration, password: password, mode: .terminal, command: command)
        let process = Process()
        launch.configure(process)
        try self.init(process: process, launch: launch, columns: columns, rows: rows, receive: receive, ended: ended)
    }

    init(process: Process, launch: PublicSSHLaunch?, columns: Int, rows: Int,
         receive: @escaping (Data) -> Void, ended: @escaping (Int32?) -> Void) throws {
        self.receive = receive
        self.ended = ended
        var master: Int32 = -1
        var slave: Int32 = -1
        var size = Self.dimensions(columns: columns, rows: rows)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else {
            launch?.close()
            throw MaintenanceError.localTransport
        }
        let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        defer { try? slaveHandle.close() }
        guard fcntl(master, F_SETFD, FD_CLOEXEC) == 0, fcntl(slave, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(master, F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(master)
            launch?.close()
            throw MaintenanceError.localTransport
        }

        process.standardInput = slaveHandle
        process.standardOutput = slaveHandle
        process.standardError = slaveHandle
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            DispatchQueue.main.async { self?.finish(status: status) }
        }
        do { try process.run() }
        catch {
            Darwin.close(master)
            launch?.close()
            throw MaintenanceError.localTransport
        }
        connection = launch
        child = process
        descriptor = master
        launch?.authenticate(processID: process.processIdentifier)
        let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: .main)
        source.setEventHandler { [weak self] in self?.readOutput() }
        reader = source
        source.activate()
    }

    public func send(_ data: Data) {
        guard descriptor >= 0 else { return }
        // Keep responsiveness during a paste even when the remote PTY reads slowly.
        guard input.count + data.count <= 1_048_576 else {
            receive(Data([7]))
            return
        }
        input.append(data)
        writeInput()
    }

    public func resize(columns: Int, rows: Int) {
        guard descriptor >= 0, let child, child.isRunning else { return }
        var size = Self.dimensions(columns: columns, rows: rows)
        if ioctl(descriptor, TIOCSWINSZ, &size) == 0 { _ = kill(child.processIdentifier, SIGWINCH) }
    }

    public func disconnect() {
        guard let child else { return }
        if child.isRunning {
            child.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
            }
        }
        finish(status: nil)
    }

    private static func dimensions(columns: Int, rows: Int) -> winsize {
        winsize(ws_row: max(1, UInt16(clamping: rows)),
                ws_col: max(1, UInt16(clamping: columns)), ws_xpixel: 0, ws_ypixel: 0)
    }

    private func readOutput() {
        guard descriptor >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        for _ in 0..<4 {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return }
            receive(Data(buffer.prefix(count)))
        }
    }

    private func writeInput() {
        while descriptor >= 0, !input.isEmpty {
            let count = input.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if count > 0 { input.removeFirst(count); continue }
            if errno == EINTR { continue }
            if count < 0, errno == EAGAIN {
                if writer == nil {
                    let source = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: .main)
                    source.setEventHandler { [weak self] in self?.writeInput() }
                    writer = source
                    source.activate()
                }
                return
            }
            input.removeAll()
            break
        }
        writer?.cancel()
        writer = nil
    }

    private func finish(status: Int32?) {
        guard descriptor >= 0 else { return }
        readOutput()
        reader?.cancel()
        writer?.cancel()
        reader = nil
        writer = nil
        Darwin.close(descriptor)
        descriptor = -1
        input.removeAll()
        child = nil
        connection?.close()
        connection = nil
        ended(status)
    }
}
