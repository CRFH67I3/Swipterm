#if DEBUG || SIDELOAD
    import CommonCrypto
    import CryptoKit
    import Foundation
    import SRP

    nonisolated enum VerificationAction: Sendable {
        case code(String)
        case resend
        case sms
    }

    nonisolated protocol AppleDeveloperPrompt: Sendable {
        func credentials() async throws -> (account: String, password: String)
        func verificationCode(allowSMS: Bool, incorrect: Bool) async throws -> VerificationAction
        func choosePhoneNumber(_ phones: [TrustedPhoneNumber]) async throws -> TrustedPhoneNumber
    }

    nonisolated struct AppleDeveloperSignIn: Sendable {
        static let origin = "https://idmsa.apple.com"
        static let serviceURL = URL(string: "\(origin)/appleauth/auth")!
        /// Identifies developer.apple.com to the sign-in service.
        private static let widgetKey = "92f19b477c5c9be6ab17f3ec2b1b2b7db4d00a9a8c973e3d6c90dac08b91de71"

        private struct ErrorResponse: Decodable {
            struct ServiceError: Decodable, LocalizedError {
                let code: String?
                let message: String

                var errorDescription: String? { message }
            }

            let serviceErrors: [ServiceError]
        }

        private struct IncorrectVerificationCode: Error {}

        private struct UnsupportedAuthentication: LocalizedError {
            var errorDescription: String? {
                String(localized: "This Apple Account requires a different sign-in method.")
            }
        }

        private let session: URLSession
        private var headers: [String: String] = [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "X-Requested-With": "XMLHttpRequest",
            "X-Apple-Widget-Key": widgetKey,
            "Origin": origin,
        ]

        init(session: URLSession) {
            self.session = session
        }

        @discardableResult
        mutating func request(
            _ method: String, _ path: String, body: (any Encodable & Sendable)? = nil, hashcash: String? = nil
        ) async throws -> (Data, HTTPURLResponse) {
            try Task.checkCancellation()
            var request = URLRequest(url: URL(string: Self.serviceURL.absoluteString + path)!)
            request.httpMethod = method
            request.allHTTPHeaderFields = headers
            if let body { request.httpBody = try JSONEncoder().encode(body) }
            if let hashcash { request.setValue(hashcash, forHTTPHeaderField: "X-Apple-HC") }
            let (data, response) = try await session.data(for: request)
            let http = response as! HTTPURLResponse
            for name in ["scnt", "X-Apple-ID-Session-Id"] {
                if let value = http.value(forHTTPHeaderField: name) { headers[name] = value }
            }
            // A completed password exchange returns 409 when Apple requires a second factor.
            if http.statusCode == 409, hashcash != nil { return (data, http) }
            if !(200 ..< 300).contains(http.statusCode) {
                let error = try? JSONDecoder().decode(ErrorResponse.self, from: data).serviceErrors.first
                if method == "POST", path.hasSuffix("/securitycode"), http.statusCode == 400 || http.statusCode == 401,
                   error?.code == nil || error?.code == "-21669"
                {
                    throw IncorrectVerificationCode()
                }
                if let error { throw error }
                try http.requireSuccess()
            }
            return (data, http)
        }

        @concurrent
        mutating func signIn(using prompt: any AppleDeveloperPrompt) async throws {
            let requiresVerification = try await authenticate(prompt.credentials())
            if requiresVerification {
                try await verify(using: prompt)
                try await request("GET", "/2sv/trust")
            }
        }

        private struct Account: Encodable {
            let accountName: String
            let rememberMe = false
        }

        private struct Federation: Decodable {
            let federated: Bool
        }

        private struct Start: Encodable {
            let accountName: String
            let a: Data
            let protocols = ["s2k", "s2k_fo"]
        }

        private struct Challenge: Decodable {
            enum ProtocolName: String, Decodable {
                case s2k
                case s2kFO = "s2k_fo"
            }

            let `protocol`: ProtocolName
            let iteration: UInt32
            let salt: Data
            let b: Data
            let c: String

            func deriveKey(from password: String) throws -> Data {
                let digest = SHA256.hash(data: Data(password.utf8))
                let input = switch `protocol` {
                case .s2k: Data(digest)
                case .s2kFO: Data(digest.map { String(format: "%02x", $0) }.joined().utf8)
                }
                var key = Data(count: SHA256.byteCount)
                let status = key.withUnsafeMutableBytes { output in
                    input.withUnsafeBytes { input in
                        salt.withUnsafeBytes { salt in
                            CCKeyDerivationPBKDF(
                                CCPBKDFAlgorithm(kCCPBKDF2), input.bindMemory(to: Int8.self).baseAddress, input.count,
                                salt.bindMemory(to: UInt8.self).baseAddress, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                iteration, output.bindMemory(to: UInt8.self).baseAddress, output.count
                            )
                        }
                    }
                }
                guard status == kCCSuccess else { throw URLError(.badServerResponse) }
                return key
            }
        }

        private struct Proof: Encodable {
            let accountName: String
            let c: String
            let m1: Data
            let m2: Data
            let rememberMe = false
        }

        private mutating func authenticate(_ credentials: (account: String, password: String)) async throws -> Bool {
            let account = credentials.account
            let (result, _) = try await request("POST", "/federate", body: Account(accountName: account))
            if try JSONDecoder().decode(Federation.self, from: result).federated {
                throw UnsupportedAuthentication()
            }

            let (_, response) = try await request("GET", "/signin?widgetKey=\(Self.widgetKey)")
            let stamp = try Self.hashcash(for: response)
            let client = SRPClient(configuration: SRPConfiguration<SHA256>(.N2048))
            let keys = client.generateKeys()
            let (data, _) = try await request("POST", "/signin/init", body: Start(accountName: account, a: Data(keys.public.bytes)))
            let challenge = try JSONDecoder().decode(Challenge.self, from: data)
            let serverKey = SRPKey(Array(challenge.b))
            let salt = Array(challenge.salt)
            let secret = try client.calculateSharedSecret(
                password: challenge.deriveKey(from: credentials.password), salt: salt, clientKeys: keys, serverPublicKey: serverKey
            )
            let m1 = client.calculateClientProof(
                username: account, salt: salt, clientPublicKey: keys.public, serverPublicKey: serverKey, sharedSecret: secret
            )
            let m2 = client.calculateServerProof(clientPublicKey: keys.public, clientProof: m1, sharedSecret: secret)
            let (_, completion) = try await request(
                "POST", "/signin/complete?isRememberMeEnabled=false",
                body: Proof(accountName: account, c: challenge.c, m1: Data(m1), m2: Data(m2)), hashcash: stamp
            )
            return completion.statusCode == 409
        }

        private static func hashcash(for response: HTTPURLResponse) throws -> String {
            guard let challenge = response.value(forHTTPHeaderField: "X-Apple-HC-Challenge"),
                  let bits = response.value(forHTTPHeaderField: "X-Apple-HC-Bits").flatMap(Int.init),
                  (0 ..< UInt32.bitWidth).contains(bits)
            else { throw URLError(.badServerResponse) }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyMMddHHmmss"
            let prefix = "1:\(bits):\(formatter.string(from: Date())):\(challenge)::"
            // Apple uses a decimal counter and omits the random field of a Hashcash stamp.
            for counter in 0... {
                try Task.checkCancellation()
                let stamp = prefix + String(counter)
                let digest = Insecure.SHA1.hash(data: Data(stamp.utf8))
                let first = digest.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
                if first.leadingZeroBitCount == bits { return stamp }
            }
            throw URLError(.badServerResponse)
        }

        private struct VerificationOptions: Decodable {
            let trustedPhoneNumbers: [TrustedPhoneNumber]?
            let noTrustedDevices: Bool?
        }

        private struct SMSVerification: Encodable {
            let phoneNumber: [String: Int]
            var securityCode: [String: String]?
            let mode = "sms"
        }

        private mutating func sendSMS(to phones: [TrustedPhoneNumber], using prompt: any AppleDeveloperPrompt) async throws -> SMSVerification {
            let phone = phones.count == 1 ? phones[0] : try await prompt.choosePhoneNumber(phones)
            let sms = SMSVerification(phoneNumber: ["id": phone.id])
            try await request("PUT", "/verify/phone", body: sms)
            return sms
        }

        private mutating func verify(using prompt: any AppleDeveloperPrompt) async throws {
            let (data, _) = try await request("GET", "")
            let options = try JSONDecoder().decode(VerificationOptions.self, from: data)
            guard let phones = options.trustedPhoneNumbers else { throw UnsupportedAuthentication() }
            var sms: SMSVerification?
            if options.noTrustedDevices == true {
                guard !phones.isEmpty else { throw UnsupportedAuthentication() }
                // Apple sends a code automatically when the only option is a single phone.
                sms = phones.count == 1 ? SMSVerification(phoneNumber: ["id": phones[0].id]) : try await sendSMS(to: phones, using: prompt)
            }
            var incorrect = false
            while true {
                try Task.checkCancellation()
                let action = try await prompt.verificationCode(allowSMS: sms == nil && !phones.isEmpty, incorrect: incorrect)
                incorrect = false
                switch action {
                case .sms:
                    sms = try await sendSMS(to: phones, using: prompt)
                case .resend:
                    if let sms {
                        try await request("PUT", "/verify/phone", body: sms)
                    } else {
                        try await request("PUT", "/verify/trusteddevice/securitycode")
                    }
                case let .code(code):
                    do {
                        if var sms {
                            sms.securityCode = ["code": code]
                            try await request("POST", "/verify/phone/securitycode", body: sms)
                        } else {
                            try await request("POST", "/verify/trusteddevice/securitycode", body: ["securityCode": ["code": code]])
                        }
                        return
                    } catch is IncorrectVerificationCode {
                        incorrect = true
                    }
                }
            }
        }
    }
#endif
