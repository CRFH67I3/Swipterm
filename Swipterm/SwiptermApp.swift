import Perception
import SwiftUI

@main
enum SwiptermMain {
    static func main() {
        #if DEBUG || SIDELOAD
            HostExecution.runTerminalHelperIfNeeded()
        #endif
        #if (DEBUG || SIDELOAD) && !targetEnvironment(simulator)
            UnsandboxedPlatform.removeMemoryLimit()
            JITController.enableUnsandboxedJIT()
        #endif
        SwiptermApp.main()
    }
}

struct SwiptermApp: App {
    @State private var startupAttempt = 0
    @State private var startup = Result { try AppServices() }

    var body: some Scene {
        WindowGroup {
            switch startup {
            case let .failure(error):
                StartupFailure(error: error) {
                    startupAttempt += 1
                    startup = Result { try AppServices() }
                }
                .id(startupAttempt)
            case let .success(services):
                Group {
                    #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
                        StoreScreenshotBatch { ContentView(services: services) }
                    #else
                        ContentView(services: services)
                    #endif
                }
                .environment(services.system)
                .environment(services.containers)
                .environment(services.powerUsage)
                .environment(services.settings)
                .environment(services.catalog)
                .environment(services.fonts)
                .environment(services.location)
                #if DEBUG || SIDELOAD
                    .environment(services.jit)
                    .environment(services.certificates)
                #endif
            }
        }
    }
}

private struct StartupFailure: View {
    let error: any Error
    let retry: () -> Void

    @State private var alert: AlertState?

    var body: some View {
        Color.clear
            .alert($alert)
            .task {
                alert = .startupFailure(error, retry: retry)
            }
    }
}

private extension AlertState {
    static func startupFailure(_ error: any Error, retry: @escaping () -> Void) -> AlertState {
        AlertState(String(localized: "Couldn’t Access App Data"), errorMessage: error.diagnosticMessage, recoveryActions: [
            Action(label: String(localized: "Retry"), role: nil, perform: retry),
            Action(label: String(localized: "Close"), role: .destructive) { exit(1) },
        ])
    }
}

private struct ContentView: View {
    let services: AppServices

    @State private var setupDraft = SetupDraft()
    @State private var showSettings = false
    @State private var startupAlert: AlertState?
    @State private var attempt = 0

    #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
        @Environment(\.locale) private var screenshotLocale
    #endif

    private var keepsScreenAwake: Bool {
        #if DEBUG || SIDELOAD
            if services.xcode.installation != nil {
                return true
            }
        #endif
        let containers = services.containers
        return services.system.state == .shuttingDown
            || containers.creations.contains { $0.state == .running }
            || !containers.exportProgress.isEmpty
    }

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var location = services.location
            let system = services.system
            let sessionManager = services.sessionManager!
            let containers = services.containers
            let creation = containers.creations.first
            #if DEBUG || SIDELOAD
                let hasFailed = if case .failed = system.state { true } else { false }
            #endif
            Group {
                switch system.state {
                case .checking:
                    Color.clear
                case .setup:
                    NavigationStackCompat {
                        if let creation {
                            ProvisioningView(creation: creation)
                                .id(creation.attempt)
                        } else {
                            SetupView(draft: $setupDraft) { _ in }
                        }
                    }
                    .id(creation?.id)
                    #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
                        .id(screenshotLocale)
                    #endif
                case .booting, .running, .shuttingDown, .halted, .failed:
                    TerminalContainerView(sessionManager: sessionManager, showSettings: $showSettings)
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView { showSettings = false }
            }
            .modifier(KeepScreenAwakeModifier(isRequired: keepsScreenAwake))
            .alert("No Location Access", isPresented: $location.isPresentingDeniedAlert) {
                Button("Open Settings") {
                    UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                }
                Button("OK", role: .cancel) {}
            }
            .modifier(MicrophoneAccessModifier(audio: services.audio))
            .modifier(OpenURLPromptModifier())
            .modifier(BootFailurePromptModifier())
            .onChangeCompat(of: system.state) { state in
                switch state {
                case .running:
                    setupDraft = SetupDraft()
                case .setup, .shuttingDown, .failed:
                    showSettings = false
                default:
                    break
                }
            }
            #if !SWIPTERM_STORE_SCREENSHOTS || !targetEnvironment(simulator)
            .alert($startupAlert)
            .task(id: attempt) {
                system.onWillShutdown = {
                    sessionManager.closeAll()
                }
                do {
                    try await services.bootstrap()
                } catch {
                    startupAlert = .startupFailure(error) { attempt += 1 }
                }
            }
            #endif
            #if (DEBUG || SIDELOAD) && (!SWIPTERM_STORE_SCREENSHOTS || !targetEnvironment(simulator))
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                services.jit.didBecomeActive()
                if services.certificates.hasStoredCertificate {
                    Task { await services.certificates.refresh() }
                }
            }
            #endif
            #if DEBUG || SIDELOAD
            .modifier(CertificateImportFailureModifier(isEnabled: !showSettings && !hasFailed))
            .modifier(JITAlertModifier(isEnabled: !showSettings && !hasFailed))
            .onOpenURL { url in
                services.certificates.handleCallback(url)
            }
            #endif
        }
    }
}

private struct KeepScreenAwakeModifier: ViewModifier {
    let isRequired: Bool

    func body(content: Content) -> some View {
        content
            .onChangeCompat(of: isRequired, initial: true) { keepsAwake in
                UIApplication.shared.isIdleTimerDisabled = keepsAwake
            }
    }
}
