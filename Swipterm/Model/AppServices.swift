import Foundation

final class AppServices {
    let settings: AppSettings
    let location: HostLocation
    let audio = HostAudio()
    let pasteStaging = HostPasteStaging()
    let fonts: ImportedFontStore
    let catalog = LinuxDistributionCatalogStore()
    let containers: ContainerStore
    let powerUsage: PowerUsageStore
    let portForwarding: PortForwardingStore
    let hostMounts: HostMountStore
    let system: ContainerSystem
    let host: AppHostIntegration
    private(set) var sessionManager: TerminalSessionManager!
    #if DEBUG || SIDELOAD
        let jit: JITController
        let xcode: XcodeStore
        let certificates: DeveloperCertificateStore
    #endif

    #if JAILBREAK
        private var commandLine: CommandLineServer?
    #endif

    init() throws {
        let database = try AppDatabase.queue
        let preferences = PreferenceStore(database: database)
        settings = AppSettings(store: preferences)
        location = HostLocation(settings: settings)
        fonts = ImportedFontStore(settings: settings)
        containers = ContainerStore(preferences: preferences, database: database)
        powerUsage = PowerUsageStore(database: database)
        portForwarding = PortForwardingStore(database: database)
        hostMounts = try HostMountStore(database: database)
        #if DEBUG || SIDELOAD
            certificates = .shared
            jit = JITController(store: preferences)
            xcode = XcodeStore(containers: containers)
        #endif
        let clipboard = HostClipboard()
        #if DEBUG || SIDELOAD
            host = AppHostIntegration(
                store: containers,
                settings: settings,
                fonts: fonts,
                location: location,
                audio: audio,
                jit: jit,
                xcode: xcode,
                hostMounts: hostMounts,
                clipboard: clipboard,
                pasteStaging: pasteStaging,
                catalog: catalog,
                powerUsage: powerUsage
            )
        #else
            host = AppHostIntegration(
                store: containers,
                settings: settings,
                fonts: fonts,
                location: location,
                audio: audio,
                hostMounts: hostMounts,
                clipboard: clipboard,
                pasteStaging: pasteStaging,
                catalog: catalog,
                powerUsage: powerUsage
            )
        #endif
        system = try ContainerSystem(store: containers, location: location, powerUsage: powerUsage, portForwarding: portForwarding, usb: USBStore(database: database, preferences: preferences), host: host)
        let sessionManager = TerminalSessionManager(services: self)
        self.sessionManager = sessionManager
        host.sessionManager = sessionManager
        #if JAILBREAK
            commandLine = CommandLineServer(services: self)
        #endif
    }

    #if !SWIPTERM_STORE_SCREENSHOTS || !targetEnvironment(simulator)
        private var bootstrapping: Task<Void, any Error>?

        func bootstrap() async throws {
            if let bootstrapping {
                return try await bootstrapping.value
            }
            let task = Task {
                async let jobs = containers.load()
                #if DEBUG || SIDELOAD
                    system.onWillBoot = jit.willBoot
                    await certificates.refresh()
                #endif
                do {
                    try await fonts.bootstrap()
                } catch {
                    AlertState.report(String(localized: "Couldn’t Update Fonts"), error: error)
                }
                try await system.bootstrap(jobs: jobs)
                await system.waitWhile { system.state == .checking }
            }
            bootstrapping = task
            do {
                try await task.value
            } catch {
                bootstrapping = nil
                throw error
            }
        }
    #endif
}
