#if DEBUG || SIDELOAD
    import Foundation
    import SwiptermDarwin
    import SwiptermKit

    nonisolated struct XcodeAccountDetails: Decodable {
        let member: String
        var teams: [XcodeTeam]
    }

    nonisolated struct XcodeTeam: Decodable, Hashable, Identifiable {
        enum Kind: String, Decodable {
            case personal, developer, appStoreConnect
        }

        let id: String
        let name: String
        let role: String
        let kind: Kind
    }

    nonisolated struct XcodeCertificateList: Decodable {
        struct CreationType: Decodable, Identifiable {
            let id: String
            let name: String
        }

        var items: [XcodeCertificate]
        let creationTypes: [CreationType]
        let warning: String?
    }

    nonisolated struct XcodeCertificate: Decodable, Hashable, Identifiable {
        let id: String
        let type: String
        let typeName: String
        let name: String
        let creator: String
        let machine: String
        let issued: Date
        let expires: Date
        let installed: Bool
        let canRevoke: Bool
    }

    nonisolated struct XcodeDeveloperPortal {
        let container: DarwinContainerRuntime
        let user: String
        let account: String

        func accountDetails() async throws -> XcodeAccountDetails {
            var details: XcodeAccountDetails = try await run("teams", [])
            details.teams.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return details
        }

        func certificates(for team: XcodeTeam) async throws -> XcodeCertificateList {
            var list: XcodeCertificateList = try await run("certificates", [team.id])
            list.items.sort { $0.issued > $1.issued }
            return list
        }

        private struct Done: Decodable {}

        func create(_ type: XcodeCertificateList.CreationType, for team: XcodeTeam) async throws {
            let _: Done = try await run("create", [team.id, type.id])
        }

        func revoke(_ certificate: XcodeCertificate, for team: XcodeTeam) async throws {
            let _: Done = try await run("revoke", [team.id, certificate.type, certificate.id])
        }

        func downloadManualProfiles(for team: XcodeTeam) async throws {
            let _: Done = try await run("download", [team.id])
        }

        @concurrent
        private func run<Response: Decodable & Sendable>(_ command: String, _ arguments: [String]) async throws -> Response {
            let runtime = container.runtime
            let guest = try await container.account(named: user)
            var environment = try await container.environment(of: guest)
            let developer = try await runtime.run("/usr/bin/xcode-select", arguments: ["-p"], as: user, environment: environment)
            environment["DEVELOPER_DIR"] = developer.trimmingCharacters(in: .newlines)
            guard let resource = Bundle.main.url(forResource: "XcodeAccounts", withExtension: "gz") else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: "XcodeAccounts.gz"])
            }
            let executable = environment["TMPDIR"]! + "/XcodeAccounts-\(UUID().uuidString)"
            let url = try await runtime.fileSystem.hostURL(for: executable, writable: true, followingLast: false)
            let data = try LinuxArchiveReader(decompressing: resource).readToEnd()
            try await runtime.fileSystem.writeFile(executable, contents: data, permissions: 0o700)
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let output = try await runtime.run(executable, arguments: [command, account] + arguments, as: user, environment: environment)
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                return try decoder.decode(Response.self, from: Data(output.utf8))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw HostCommands.Failure(message: "XcodeAccounts \(command): \(error.diagnosticMessage)")
            }
        }
    }
#endif
