#if DEBUG || SIDELOAD
    import Darwin
    import Foundation
    import SwiptermKit

    final class USBHelper {
        private nonisolated static let executablePath = Bundle.main.bundlePath + "/usb-helper"

        nonisolated static let isAvailable = UnsandboxedPlatform.isActive && FileManager.default.isExecutableFile(atPath: executablePath)

        nonisolated static let socketPath = "/var/tmp/swipterm-usb-\(getpid()).sock"

        struct TCPExport: Equatable {
            let port: UInt16
            let devices: Set<USBDeviceKey>
        }

        private let commands: FileHandle
        private(set) var tcpExport: TCPExport?
        var onFailure: ((any Error) -> Void)?
        private var nextRequestID = 0

        private struct Request: Encodable {
            let id: Int
            let method = "set_tcp_export"
            let enabled: Bool
            let port: UInt16?
            let devices: Set<USBDeviceKey>
        }

        private struct Reply: Decodable {
            let id: Int
            let error: String?
        }

        /// posix_spawnattr_set_persona_np with POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE (1) on persona 99 and a uid/gid override
        /// spawns as root for callers holding com.apple.private.persona-mgmt (xnu bsd/kern/kern_exec.c spawn_validate_persona).
        init?() throws {
            guard Self.isAvailable else { return nil }
            guard unlink(Self.socketPath) == 0 || errno == ENOENT else {
                throw Self.failure("unlink \(Self.socketPath)", errno)
            }
            let listener = socket(AF_UNIX, SOCK_STREAM, 0)
            guard listener >= 0 else { throw Self.failure("socket", errno) }
            defer { close(listener) }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                buffer.copyBytes(from: Self.socketPath.utf8)
            }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0 else { throw Self.failure("bind \(Self.socketPath)", errno) }
            guard listen(listener, 16) == 0 else { throw Self.failure("listen", errno) }
            var pair: [Int32] = [-1, -1]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Self.failure("socketpair", errno) }
            defer { close(pair[1]) }
            commands = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
            guard fcntl(pair[0], F_SETFD, FD_CLOEXEC) == 0 else { throw Self.failure("fcntl(F_SETFD, FD_CLOEXEC)", errno) }
            var enabled: Int32 = 1
            guard setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                throw Self.failure("setsockopt(SO_NOSIGPIPE)", errno)
            }

            typealias SetPersona = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, uid_t, UInt32) -> Int32
            typealias SetPersonaID = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, uid_t) -> Int32
            let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
            func symbol(_ name: String) throws -> UnsafeMutableRawPointer {
                guard let address = dlsym(rtldDefault, name) else {
                    let reason = dlerror().map { String(cString: $0) } ?? "no symbol address"
                    throw USBError.failed("usb-helper: dlsym \(name): \(reason)")
                }
                return address
            }
            func check(_ code: Int32, _ operation: String) throws {
                if code != 0 { throw Self.failure(operation, code) }
            }
            var attributes: posix_spawnattr_t?
            try check(posix_spawnattr_init(&attributes), "posix_spawnattr_init")
            defer { posix_spawnattr_destroy(&attributes) }
            try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)), "posix_spawnattr_setflags")
            let setPersona = try unsafeBitCast(symbol("posix_spawnattr_set_persona_np"), to: SetPersona.self)
            let setUID = try unsafeBitCast(symbol("posix_spawnattr_set_persona_uid_np"), to: SetPersonaID.self)
            let setGID = try unsafeBitCast(symbol("posix_spawnattr_set_persona_gid_np"), to: SetPersonaID.self)
            try check(setPersona(&attributes, 99, 1), "posix_spawnattr_set_persona_np")
            try check(setUID(&attributes, 0), "posix_spawnattr_set_persona_uid_np")
            try check(setGID(&attributes, 0), "posix_spawnattr_set_persona_gid_np")

            var actions: posix_spawn_file_actions_t?
            try check(posix_spawn_file_actions_init(&actions), "posix_spawn_file_actions_init")
            defer { posix_spawn_file_actions_destroy(&actions) }
            try check(posix_spawn_file_actions_adddup2(&actions, listener, 3), "posix_spawn_file_actions_adddup2(listener, 3)")
            try check(posix_spawn_file_actions_adddup2(&actions, pair[1], 4), "posix_spawn_file_actions_adddup2(commands, 4)")
            var descriptors: [Int32] = [-1, -1]
            guard pipe(&descriptors) == 0 else { throw Self.failure("pipe", errno) }
            let diagnostics = PipeReader(fileDescriptor: descriptors[0])
            defer { close(descriptors[1]) }
            try check(posix_spawn_file_actions_adddup2(&actions, descriptors[1], STDERR_FILENO), "posix_spawn_file_actions_adddup2(diagnostics, stderr)")

            var arguments = [strdup(Self.executablePath), nil]
            defer { free(arguments[0]) }
            var pid: pid_t = 0
            let status = posix_spawn(&pid, Self.executablePath, &actions, &attributes, &arguments, environ)
            try check(status, "posix_spawn \(Self.executablePath)")
            Task.detached { [weak self, pid] in
                do {
                    try await Self.waitForExit(pid, diagnostics: diagnostics)
                } catch {
                    await MainActor.run { [weak self] in self?.onFailure?(error) }
                }
            }
        }

        private nonisolated static func waitForExit(_ pid: pid_t, diagnostics: PipeReader) async throws {
            defer { diagnostics.close() }
            var output = Data()
            while let data = try await diagnostics.read() {
                FileHandle.standardError.write(data)
                output.append(data)
                if output.count > 65536 {
                    output.removeFirst(output.count - 65536)
                }
            }
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 {
                if errno != EINTR {
                    let code = errno
                    throw USBError.failed("usb-helper: waitpid(\(pid)): \(POSIXError.message(code))\n\(String(decoding: output, as: UTF8.self))")
                }
            }
            let signal = status & 0x7F
            let reason = signal == 0 ? "exit status \(status >> 8 & 0xFF)" : "signal \(signal)"
            throw USBError.failed("usb-helper: \(reason)\n\(String(decoding: output, as: UTF8.self))")
        }

        private nonisolated static func failure(_ operation: @autoclosure () -> String, _ code: Int32) -> USBError {
            .failed("usb-helper: \(operation()): \(POSIXError.message(code))")
        }

        func setTCPExport(_ export: TCPExport?) throws {
            guard export != tcpExport else { return }
            nextRequestID += 1
            let request = Request(
                id: nextRequestID,
                enabled: export != nil,
                port: export?.port,
                devices: export?.devices.filter { $0.source.isEmpty } ?? []
            )
            try commands.write(contentsOf: JSONEncoder().encode(request) + [0x0A])
            var line = Data()
            while line.last != 0x0A {
                guard let chunk = try commands.read(upToCount: 1), !chunk.isEmpty else {
                    throw USBError.failed("usb-helper: unexpected end of \(request.method) reply \(request.id)\n\(String(decoding: line, as: UTF8.self))")
                }
                line.append(chunk)
            }
            let reply: Reply
            do {
                reply = try JSONDecoder().decode(Reply.self, from: line)
            } catch {
                throw USBError.failed("usb-helper: decoding \(request.method) reply \(request.id): \(error.diagnosticMessage)\n\(String(decoding: line, as: UTF8.self))")
            }
            guard reply.id == request.id else {
                throw USBError.failed("usb-helper: expected \(request.method) reply \(request.id), received \(String(decoding: line, as: UTF8.self))")
            }
            if let error = reply.error {
                throw USBError.failed("usb-helper: \(request.method) request \(request.id): \(error)")
            }
            tcpExport = export
        }
    }
#endif
