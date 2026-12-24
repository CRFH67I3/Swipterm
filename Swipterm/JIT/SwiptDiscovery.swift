#if DEBUG || SIDELOAD
    import dnssd
    import Foundation

    final class SwiptDiscovery {
        struct Service: Equatable {
            let port: UInt16
            let requiresToken: Bool

            var url: URL {
                URL(string: "http://127.0.0.1:\(port)")!
            }
        }

        private var browser: DNSServiceRef?
        private var resolvers: [String: DNSServiceRef] = [:]
        private var services: [String: Service] = [:]
        private let update: (Result<[Service], any Error>) -> Void

        init(update: @escaping (Result<[Service], any Error>) -> Void) {
            self.update = update
        }

        isolated deinit {
            if let browser { DNSServiceRefDeallocate(browser) }
            for resolver in resolvers.values {
                DNSServiceRefDeallocate(resolver)
            }
        }

        func start(type: String) {
            let code = DNSServiceBrowse(
                &browser, DNSServiceFlags(kDNSServiceFlagsReturnIntermediates), kDNSServiceInterfaceIndexLocalOnly, type, "local.",
                { _, flags, _, code, name, type, domain, context in
                    let discovery = Unmanaged<SwiptDiscovery>.fromOpaque(context!).takeUnretainedValue()
                    MainActor.assumeIsolated {
                        if code == kDNSServiceErr_NoSuchRecord {
                            discovery.update(.success([]))
                        } else if code != kDNSServiceErr_NoError {
                            discovery.fail(code)
                        } else {
                            discovery.browse(flags, name: String(cString: name!), type: String(cString: type!), domain: String(cString: domain!))
                        }
                    }
                }, Unmanaged.passUnretained(self).toOpaque()
            )
            if code != kDNSServiceErr_NoError {
                fail(code)
                return
            }
            let dispatch = DNSServiceSetDispatchQueue(browser!, .main)
            if dispatch != kDNSServiceErr_NoError {
                fail(dispatch)
            }
        }

        private func browse(_ flags: DNSServiceFlags, name: String, type: String, domain: String) {
            if flags & DNSServiceFlags(kDNSServiceFlagsAdd) == 0 {
                if let resolver = resolvers.removeValue(forKey: name) {
                    DNSServiceRefDeallocate(resolver)
                }
                services.removeValue(forKey: name)
                publish()
                return
            }
            guard resolvers[name] == nil else { return }
            var resolver: DNSServiceRef?
            let code = DNSServiceResolve(
                &resolver, 0, kDNSServiceInterfaceIndexLocalOnly, name, type, domain,
                { reference, _, _, code, _, _, port, length, txt, context in
                    let discovery = Unmanaged<SwiptDiscovery>.fromOpaque(context!).takeUnretainedValue()
                    MainActor.assumeIsolated {
                        guard code == kDNSServiceErr_NoError else {
                            discovery.fail(code)
                            return
                        }
                        guard let name = discovery.resolvers.first(where: { $0.value == reference })?.key else { return }
                        if TXTRecordContainsKey(length, txt, "udid") == 0 {
                            var size: UInt8 = 0
                            let auth = TXTRecordGetValuePtr(length, txt, "auth", &size)
                            let requiresToken = size == 1 && auth?.load(as: UInt8.self) == UInt8(ascii: "1")
                            discovery.services[name] = Service(port: UInt16(bigEndian: port), requiresToken: requiresToken)
                        } else {
                            discovery.services.removeValue(forKey: name)
                        }
                        discovery.publish()
                    }
                }, Unmanaged.passUnretained(self).toOpaque()
            )
            if code != kDNSServiceErr_NoError {
                fail(code)
                return
            }
            resolvers[name] = resolver
            let dispatch = DNSServiceSetDispatchQueue(resolver!, .main)
            if dispatch != kDNSServiceErr_NoError {
                fail(dispatch)
            }
        }

        private func publish() {
            update(.success(services.keys.sorted().compactMap { services[$0] }))
        }

        private func fail(_ code: DNSServiceErrorType) {
            update(.failure(NSError(domain: NSOSStatusErrorDomain, code: Int(code))))
        }
    }
#endif
