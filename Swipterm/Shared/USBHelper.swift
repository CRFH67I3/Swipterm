#if DEBUG || SIDELOAD
    import Darwin
    import Foundation
    import os

    final class USBHelper {
        private nonisolated static let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "usb")
        private nonisolated static let executablePath = Bundle.main.bundlePath + "/usb-helper"

        nonisolated static let isAvailable = UnsandboxedPlatform.isActive && FileManager.default.isExecutableFile(atPath: executablePath)

        nonisolated static let socketPath = "/var/tmp/swipterm-usb-\(getpid()).sock"

        struct TCPExport: Equatable {
            let port: UInt16
            let devices: Set<USBDeviceKey>
        }

        private let commands: FileHandle
        private var tcpExport: TCPExport?
        private var nextRequestID = 0

        private struct Request: Encodable {
            let id: Int
            let method = "set_tcp_export"
            let enabled: Bool
            let port: UInt16?
            let devices: Set<USBDeviceKey>
        }

        private struct Reply: Decodable {
            let error: String?
        }

        /// posix_spawnattr_set_persona_np with POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE (1) on persona 99 and a uid/gid override
        /// spawns as root for callers holding com.apple.private.persona-mgmt (xnu bsd/kern/kern_exec.c spawn_validate_persona).
        init?() {
            guard Self.isAvailable else { return nil }
            unlink(Self.socketPath)
            let listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                buffer.copyBytes(from: Self.socketPath.utf8)
            }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            var pair: [Int32] = [-1, -1]
            guard bound == 0, listen(listener, 16) == 0, socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
                Self.logger.error("prepare helper sockets: \(String(cString: strerror(errno)), privacy: .public)")
                close(listener)
                return nil
            }
            defer {
                close(listener)
                close(pair[1])
            }
            _ = fcntl(pair[0], F_SETFD, FD_CLOEXEC)

            typealias SetPersona = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, uid_t, UInt32) -> Int32
            typealias SetPersonaID = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, uid_t) -> Int32
            let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
            _ = unsafeBitCast(dlsym(rtldDefault, "posix_spawnattr_set_persona_np"), to: SetPersona.self)(&attributes, 99, 1)
            _ = unsafeBitCast(dlsym(rtldDefault, "posix_spawnattr_set_persona_uid_np"), to: SetPersonaID.self)(&attributes, 0)
            _ = unsafeBitCast(dlsym(rtldDefault, "posix_spawnattr_set_persona_gid_np"), to: SetPersonaID.self)(&attributes, 0)

            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_adddup2(&actions, listener, 3)
            posix_spawn_file_actions_adddup2(&actions, pair[1], 4)
            posix_spawn_file_actions_addinherit_np(&actions, STDERR_FILENO)

            var arguments = [strdup(Self.executablePath), nil]
            defer { free(arguments[0]) }
            var pid: pid_t = 0
            let status = posix_spawn(&pid, Self.executablePath, &actions, &attributes, &arguments, environ)
            guard status == 0 else {
                Self.logger.error("spawn helper: \(String(cString: strerror(status)), privacy: .public)")
                close(pair[0])
                return nil
            }
            commands = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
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
                    throw CocoaError(.fileReadUnknown)
                }
                line.append(chunk)
            }
            if let error = try JSONDecoder().decode(Reply.self, from: line).error {
                throw HostCommands.Failure(message: error)
            }
            tcpExport = export
        }
    }
#endif
