#if DEBUG || SIDELOAD
    import Darwin
    import Foundation
    import Perception
    import QuartzCore
    import Security
    import SwiptermKit

    @Perceptible
    final class SwiptJIT {
        enum Status: Equatable {
            case searching
            case notFound
            case connecting
            case unauthenticated
            case connected
            case enabling
            case unreachable
        }

        private enum Key {
            static let isEnabled = "jitEnabled"
            static let token = "swiptToken"
        }

        private static let serviceType = "_swipt._tcp"
        private nonisolated static let csOpsStatus: UInt32 = 0
        private nonisolated static let csDebugged: UInt32 = 0x1000_0000
        private nonisolated static let ptTraceMe: CInt = 0
        private nonisolated static let ptDetach: CInt = 11
        private nonisolated static let jitChildArgument = "--swipterm-enable-jit"
        private static let framesBeforeHandshake = 2
        private static let framesTimeout: TimeInterval = 0.5

        private(set) var isPrepared = LinuxRuntime.isJITPrepared
        private(set) var isEnabled: Bool
        private(set) var token: String
        private(set) var status = Status.searching {
            didSet {
                if status != .searching {
                    discoveryDeadline?.cancel()
                    discoveryDeadline = nil
                }
            }
        }

        private(set) var requiresToken = false
        private(set) var errorMessage: String?
        private(set) var hidesSettings = false
        private var skipsSwipt = false

        var isActive: Bool {
            isPrepared && isEnabled
        }

        var isConnected: Bool {
            status == .connected || status == .enabling
        }

        @PerceptionIgnored private let store: PreferenceStore
        @PerceptionIgnored private let firstFrames = Task { await SwiptJIT.waitForFrames() }
        @PerceptionIgnored private var browser: SwiptDiscovery?
        @PerceptionIgnored private var discoveryDeadline: Task<Void, Never>?
        @PerceptionIgnored private var candidates: [SwiptDiscovery.Service] = []
        @PerceptionIgnored private var server: URL?
        @PerceptionIgnored private var pendingReconnect = false
        @PerceptionIgnored private var connection: Task<Void, Never>?
        @PerceptionIgnored private var enableTask: Task<Void, Never>?
        @PerceptionIgnored private var generation: UInt64 = 0

        init(store: PreferenceStore) {
            self.store = store
            let enabled = store.value(Bool.self, for: Key.isEnabled) ?? true
            isEnabled = enabled
            token = store.value(String.self, for: Key.token) ?? ""
            LinuxRuntime.isJITEnabled = enabled
        }

        func setEnabled(_ enabled: Bool) {
            isEnabled = enabled
            store.set(enabled, for: Key.isEnabled)
            LinuxRuntime.isJITEnabled = enabled
            if enabled {
                scheduleEnable()
            } else {
                errorMessage = nil
            }
        }

        func updateToken(_ newToken: String) {
            token = newToken
            store.set(newToken, for: Key.token)
            connect()
        }

        private static func failureStatus(_ message: String) -> String {
            let detail = message.split(whereSeparator: \.isNewline).joined(separator: " ")
            return "not enabled (\(detail))"
        }

        var commandStatusDescription: String {
            if isActive {
                return "enabled"
            }
            if !isEnabled {
                return "disabled"
            }
            if let errorMessage {
                return Self.failureStatus(errorMessage)
            }
            return switch status {
            case .searching: "not enabled (searching for Swipt)"
            case .notFound: "not enabled (Swipt not found)"
            case .connecting: "not enabled (connecting to Swipt)"
            case .unauthenticated: token.isEmpty ? "not enabled (Swipt token required)" : "not enabled (incorrect Swipt token)"
            case .connected: "not enabled (connected)"
            case .enabling: "enabling"
            case .unreachable: "not enabled (not connected)"
            }
        }

        func enableFromCommand() async throws {
            setEnabled(true)
            refresh()
            while !isActive {
                let pending: Task<Void, Never>? = switch status {
                case .searching: discoveryDeadline
                case .connecting: connection
                case .enabling: enableTask
                default: nil
                }
                guard let pending else { break }
                try Task.checkCancellation()
                await pending.value
            }
            guard isActive else {
                throw NSError(domain: "SwiptJIT", code: 1, userInfo: [NSLocalizedDescriptionKey: errorMessage ?? commandStatusDescription])
            }
        }

        func refresh() {
            guard !isPrepared, enableTask == nil else { return }
            if status == .unreachable, !candidates.isEmpty {
                connect()
                return
            }
            if status == .connected {
                scheduleEnable()
                return
            }
            let isTraced = Self.isTraced
            if #available(iOS 26, *) {
                skipsSwipt = isTraced
            } else {
                skipsSwipt = isTraced || Self.isCodeSigningDebugged
            }
            guard skipsSwipt else {
                startBrowser()
                return
            }
            stopBrowser()
            #if DEBUG && !targetEnvironment(simulator)
                if isTraced {
                    return
                }
            #endif
            scheduleEnable()
        }

        #if !targetEnvironment(simulator)
            /// On iOS < 26, a child calling ptrace(PT_TRACE_ME) causes XNU to mark both child and parent CS_DEBUGGED.
            nonisolated static func enableUnsandboxedJIT() {
                let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
                guard let ptraceSymbol = dlsym(rtldDefault, "ptrace") else { return }
                typealias PTrace = @convention(c) (CInt, pid_t, UnsafeMutableRawPointer?, CInt) -> CInt
                let ptrace = unsafeBitCast(ptraceSymbol, to: PTrace.self)

                if CommandLine.argc == 2,
                   let argument = CommandLine.unsafeArgv[1],
                   String(cString: argument) == jitChildArgument
                {
                    _exit(ptrace(ptTraceMe, 0, nil, 0) == 0 ? 0 : 1)
                }

                if #available(iOS 26, *) {
                    return
                }
                guard !isTraced, !isCodeSigningDebugged, UnsandboxedPlatform.isActive, let executable = CommandLine.unsafeArgv[0] else {
                    return
                }
                var childArgument = Array(jitChildArgument.utf8CString)
                var pid: pid_t = 0
                let spawned = childArgument.withUnsafeMutableBufferPointer { buffer in
                    var argv: [UnsafeMutablePointer<CChar>?] = [executable, buffer.baseAddress, nil]
                    return posix_spawn(&pid, executable, nil, nil, &argv, currentEnviron())
                }
                guard spawned == 0 else {
                    return
                }
                var status: CInt = 0
                guard waitpid(pid, &status, WUNTRACED) == pid else {
                    return
                }
                if (status & 0x7F) == 0x7F {
                    _ = ptrace(ptDetach, pid, nil, 0)
                    _ = kill(pid, SIGTERM)
                    _ = waitpid(pid, nil, 0)
                }
            }

            private nonisolated static func currentEnviron() -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>? {
                guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_NSGetEnviron") else {
                    return nil
                }
                typealias GetEnviron = @convention(c) () -> UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>
                return unsafeBitCast(symbol, to: GetEnviron.self)().pointee
            }
        #endif

        private nonisolated static var isTraced: Bool {
            var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            return sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0 && info.kp_proc.p_flag & P_TRACED != 0
        }

        private nonisolated static var isCodeSigningDebugged: Bool {
            typealias CSOps = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer, Int) -> Int32
            let csops = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops"), to: CSOps.self)
            var flags: UInt32 = 0
            return csops(getpid(), csOpsStatus, &flags, MemoryLayout<UInt32>.size) == 0 && flags & csDebugged != 0
        }

        private func startBrowser() {
            guard browser == nil else { return }
            let browser = SwiptDiscovery { [weak self] result in
                guard let self else { return }
                switch result {
                case let .success(services):
                    guard status == .searching || candidates != services else { return }
                    candidates = services
                    if !isConnected || !candidatesContainServer {
                        connect()
                    }
                case let .failure(error):
                    stopBrowser()
                    errorMessage = Self.describe(error)
                }
            }
            self.browser = browser
            errorMessage = nil
            status = .searching
            discoveryDeadline = Task {
                try? await Task.sleep(seconds: 1)
                guard !Task.isCancelled else { return }
                status = .notFound
            }
            browser.start(type: Self.serviceType)
        }

        private func stopBrowser() {
            browser = nil
            generation &+= 1
            connection?.cancel()
            candidates = []
            server = nil
            requiresToken = false
            status = .unreachable
        }

        private var candidatesContainServer: Bool {
            candidates.contains { $0.url == server && $0.requiresToken == requiresToken }
        }

        private func connect() {
            guard enableTask == nil else {
                pendingReconnect = true
                return
            }
            pendingReconnect = false
            generation &+= 1
            let generation = self.generation
            connection?.cancel()
            server = nil
            guard !candidates.isEmpty else {
                requiresToken = false
                status = .notFound
                return
            }
            let snapshot = candidates
            let currentToken = token
            errorMessage = nil
            status = .connecting
            connection = Task {
                var lastFailure: String?

                for candidate in snapshot {
                    if Task.isCancelled || self.generation != generation {
                        return
                    }
                    do {
                        try await SwiptClient(server: candidate.url, token: candidate.requiresToken ? currentToken : nil).checkConnection()
                        if Task.isCancelled || self.generation != generation {
                            return
                        }
                        server = candidate.url
                        requiresToken = candidate.requiresToken
                        status = .connected
                        scheduleEnable()
                        return
                    } catch is CancellationError {
                        return
                    } catch let error as SwiptClient.StatusError where error.code == SwiptClient.StatusError.unauthenticated {
                        guard !Task.isCancelled, self.generation == generation else { return }
                        requiresToken = true
                        status = .unauthenticated
                        if !currentToken.isEmpty {
                            let detail = error.localizedDescription
                            errorMessage = detail.isEmpty ? String(localized: "Incorrect Token") : detail
                        }
                        return
                    } catch {
                        lastFailure = Self.describe(error)
                    }
                }

                guard self.generation == generation else { return }
                requiresToken = false
                if let lastFailure {
                    errorMessage = lastFailure
                    status = .unreachable
                } else {
                    status = .notFound
                }
            }
        }

        private func scheduleEnable() {
            guard !isPrepared, enableTask == nil, skipsSwipt || isEnabled && status == .connected else { return }
            let client = skipsSwipt ? nil : SwiptClient(server: server!, token: requiresToken ? token : nil)
            errorMessage = nil
            status = .enabling
            hidesSettings = skipsSwipt && isEnabled
            enableTask = Task {
                await firstFrames.value
                if isEnabled || client == nil {
                    do {
                        try await client?.enableJIT(bundleID: Bundle.main.bundleIdentifier!, pid: UInt64(getpid()))
                        try await Self.prepareMemory()
                    } catch {
                        errorMessage = Self.describe(error)
                    }
                }
                isPrepared = LinuxRuntime.isJITPrepared
                enableTask = nil
                if pendingReconnect {
                    connect()
                } else if client == nil {
                    status = .unreachable
                    hidesSettings = isActive
                } else if status == .enabling, candidatesContainServer {
                    status = .connected
                } else if status == .enabling || !candidates.isEmpty {
                    connect()
                }
            }
        }

        private static func waitForFrames() async {
            await withCheckedContinuation { continuation in
                let counter = FrameCounter(remaining: framesBeforeHandshake, continuation: continuation)
                let link = CADisplayLink(target: counter, selector: #selector(FrameCounter.step))
                link.add(to: .main, forMode: .common)
                Task {
                    try? await Task.sleep(seconds: framesTimeout)
                    counter.finish(link)
                }
            }
        }

        private static func describe(_ error: any Error) -> String {
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty {
                return message
            }
            let bridged = error as NSError
            return "\(bridged.domain) (\(bridged.code))"
        }

        private nonisolated static let prepareQueue = DispatchQueue(label: "io.nekohasekai.swipterm.jit-prepare")

        private static func prepareMemory() async throws {
            try await withCheckedThrowingContinuation { continuation in
                prepareQueue.async {
                    continuation.resume(with: Result { try LinuxRuntime.prepareJIT() })
                }
            }
        }
    }

    private final class FrameCounter: NSObject {
        private var remaining: Int
        private var continuation: CheckedContinuation<Void, Never>?

        init(remaining: Int, continuation: CheckedContinuation<Void, Never>) {
            self.remaining = remaining
            self.continuation = continuation
        }

        @objc func step(_ link: CADisplayLink) {
            remaining -= 1
            if remaining == 0 {
                finish(link)
            }
        }

        func finish(_ link: CADisplayLink) {
            link.invalidate()
            continuation?.resume()
            continuation = nil
        }
    }
#endif
