import Foundation

final class AppServices {
    let settings: AppSettings
    let location: HostLocation
    let pasteStaging = HostPasteStaging()
    let fonts: ImportedFontStore
    let catalog = LinuxDistributionCatalogStore()
    let containers: ContainerStore
    let powerUsage: PowerUsageStore
    let portForwarding: PortForwardingStore
    let hostMounts: HostMountStore
    let system: LinuxSystem
    private(set) var sessionManager: TerminalSessionManager!
    #if DEBUG || SIDELOAD
        let jit: SwiptJIT
    #endif

    init() {
        let database = AppDatabase.open()
        let preferences = PreferenceStore(database: database)
        settings = AppSettings(store: preferences)
        location = HostLocation(settings: settings)
        fonts = ImportedFontStore(settings: settings)
        containers = ContainerStore(preferences: preferences, database: database)
        powerUsage = PowerUsageStore(database: database)
        portForwarding = PortForwardingStore(database: database)
        hostMounts = HostMountStore(database: database)
        #if DEBUG || SIDELOAD
            jit = SwiptJIT(store: preferences)
        #endif
        let clipboard = HostClipboard()
        let host: AppHostIntegration
        #if DEBUG || SIDELOAD
            host = AppHostIntegration(
                store: containers,
                settings: settings,
                fonts: fonts,
                location: location,
                jit: jit,
                hostMounts: hostMounts,
                clipboard: clipboard,
                pasteStaging: pasteStaging,
                catalog: catalog,
                powerUsage: powerUsage
            )
            system = LinuxSystem(store: containers, location: location, powerUsage: powerUsage, portForwarding: portForwarding, usb: USBStore(database: database, preferences: preferences), host: host)
        #else
            host = AppHostIntegration(
                store: containers,
                settings: settings,
                fonts: fonts,
                location: location,
                hostMounts: hostMounts,
                clipboard: clipboard,
                pasteStaging: pasteStaging,
                catalog: catalog,
                powerUsage: powerUsage
            )
            system = LinuxSystem(store: containers, location: location, powerUsage: powerUsage, portForwarding: portForwarding, usb: USBStore(database: database, preferences: preferences), host: host)
        #endif
        let sessionManager = TerminalSessionManager(services: self)
        self.sessionManager = sessionManager
        host.sessionManager = sessionManager
    }
}
