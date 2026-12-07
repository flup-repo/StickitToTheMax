import Darwin
import Foundation

public enum AgentIPCPaths {
    public static var defaultSocketURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("StickitToTheMax", isDirectory: true)
            .appendingPathComponent("agent.sock")
    }
}

// MARK: - Unix Domain Socket Server (hosted inside running GUI app)

public final class AgentIPCServer {
    public let socketURL: URL
    private let handler: (AgentRequest) -> AgentResponse
    private let acceptQueue = DispatchQueue(label: "com.stickittothemax.agent-ipc.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "com.stickittothemax.agent-ipc.client", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = NSLock()
    private var serverFD: Int32 = -1
    private var isRunning = false

    public var isListening: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isRunning && serverFD >= 0
    }

    public init(socketURL: URL = AgentIPCPaths.defaultSocketURL, handler: @escaping (AgentRequest) -> AgentResponse) {
        self.socketURL = socketURL
        self.handler = handler
    }

    deinit {
        stop()
    }

    @discardableResult
    public func start() -> Bool {
        stateLock.lock()
        if isRunning {
            stateLock.unlock()
            return true
        }

        let dir = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let path = socketURL.path
        // Remove stale socket file if present
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            stateLock.unlock()
            NSLog("StickitToTheMax: AgentIPCServer failed to create socket: %s", strerror(errno))
            return false
        }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        guard var addr = makeUnixAddress(path: path) else {
            close(fd)
            stateLock.unlock()
            NSLog("StickitToTheMax: AgentIPCServer socket path too long: %@", path)
            return false
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            stateLock.unlock()
            NSLog("StickitToTheMax: AgentIPCServer bind failed at %@: %s", path, strerror(errno))
            return false
        }

        // Restrict socket strictly to the current macOS user (rw-------)
        chmod(path, 0o600)

        guard listen(fd, 16) == 0 else {
            close(fd)
            unlink(path)
            stateLock.unlock()
            NSLog("StickitToTheMax: AgentIPCServer listen failed: %s", strerror(errno))
            return false
        }

        serverFD = fd
        isRunning = true
        stateLock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        return true
    }

    public func stop() {
        stateLock.lock()
        let fd = serverFD
        let wasRunning = isRunning
        serverFD = -1
        isRunning = false
        stateLock.unlock()

        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        if wasRunning {
            unlink(socketURL.path)
        }
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            stateLock.lock()
            let running = isRunning && serverFD == listenFD
            stateLock.unlock()
            if !running { break }

            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(listenFD, sockPtr, &clientLen)
                }
            }

            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }

            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        setSocketTimeout(fd: fd, seconds: 10)

        guard let lineData = readLineData(from: fd) else {
            return
        }

        let response: AgentResponse
        do {
            let request = try JSONDecoder().decode(AgentRequest.self, from: lineData)
            response = handler(request)
        } catch {
            response = .failure("Invalid IPC request: \(error.localizedDescription)")
        }

        if let encoded = try? JSONEncoder().encode(response) {
            var payload = encoded
            payload.append(0x0A) // '\n'
            writeAll(fd: fd, data: payload)
        }
    }
}

// MARK: - Unix Domain Socket Client (used by --mcp and --cli)

public final class AgentIPCClient {
    public let socketURL: URL

    public init(socketURL: URL = AgentIPCPaths.defaultSocketURL) {
        self.socketURL = socketURL
    }

    /// Sends a request to the running GUI app. Returns `nil` if the GUI app is not listening.
    public func send(_ request: AgentRequest, timeoutSeconds: Int = 10) -> AgentResponse? {
        let path = socketURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        setSocketTimeout(fd: fd, seconds: timeoutSeconds)

        guard var addr = makeUnixAddress(path: path) else {
            return nil
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            return nil
        }

        guard let encoded = try? JSONEncoder().encode(request) else {
            return nil
        }
        var payload = encoded
        payload.append(0x0A) // '\n'
        guard writeAll(fd: fd, data: payload) else {
            return nil
        }

        guard let responseData = readLineData(from: fd),
              let response = try? JSONDecoder().decode(AgentResponse.self, from: responseData) else {
            return nil
        }
        return response
    }
}

// MARK: - Live-first + Disk-fallback Executor

public final class AgentCommandExecutor {
    private let ipcClient: AgentIPCClient
    private let fallbackRouter: WorkspaceCommandRouter

    public init(
        socketURL: URL = AgentIPCPaths.defaultSocketURL,
        fallbackBackend: WorkspaceBackend = DiskWorkspaceBackend()
    ) {
        self.ipcClient = AgentIPCClient(socketURL: socketURL)
        self.fallbackRouter = WorkspaceCommandRouter(backend: fallbackBackend)
    }

    public func execute(_ request: AgentRequest) -> AgentResponse {
        if let liveResponse = ipcClient.send(request) {
            return liveResponse
        }
        return fallbackRouter.handle(request)
    }
}

// MARK: - POSIX Socket Helpers

private func makeUnixAddress(path: String) -> sockaddr_un? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
    guard pathBytes.count <= maxLen else { return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
        rawBuf.initializeMemory(as: UInt8.self, repeating: 0)
        for (idx, byte) in pathBytes.enumerated() {
            rawBuf[idx] = byte
        }
    }
    return addr
}

private func setSocketTimeout(fd: Int32, seconds: Int) {
    var tv = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
}

private func readLineData(from fd: Int32, maxBytes: Int = 16 * 1024 * 1024) -> Data? {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)

    while result.count < maxBytes {
        let count = recv(fd, &buffer, buffer.count, 0)
        if count < 0 {
            if errno == EINTR { continue }
            return nil
        }
        if count == 0 {
            break
        }
        if let newlineIndex = buffer[0..<count].firstIndex(of: 0x0A) {
            result.append(contentsOf: buffer[0..<newlineIndex])
            return result
        }
        result.append(contentsOf: buffer[0..<count])
    }

    return result.isEmpty ? nil : result
}

@discardableResult
private func writeAll(fd: Int32, data: Data) -> Bool {
    return data.withUnsafeBytes { rawBuf -> Bool in
        guard let base = rawBuf.baseAddress else { return true }
        var totalWritten = 0
        while totalWritten < data.count {
            let written = send(fd, base.advanced(by: totalWritten), data.count - totalWritten, 0)
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            if written == 0 {
                return false
            }
            totalWritten += written
        }
        return true
    }
}
