import Perception
import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(ContainerStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(HostLocation.self) private var location
    let dismiss: () -> Void
    @State private var path: [ContainerRoute] = []
    @State private var isImportingContainer = false

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var location = location
            NavigationStackCompat(path: $path) {
                Form {
                    #if DEBUG || SIDELOAD
                        Section("Engine") {
                            caffeinateToggle
                            if store.activeContainer?.metadata.platform == .linux {
                                JITRow()
                            }
                        }
                    #elseif TESTFLIGHT
                        Section("Engine") {
                            caffeinateToggle
                        }
                    #else
                        if settings.isCaffeinateAvailable {
                            Section("Engine") {
                                caffeinateToggle
                            }
                        }
                    #endif
                    ContainerListSection {
                        path.append(.newContainer)
                    } onImport: {
                        isImportingContainer = true
                    } row: { container in
                        NavigationLinkCompat(value: ContainerRoute.container(container.id), path: $path) {
                            ContainerLabel(container: container)
                        }
                    } creationRow: { creation in
                        NavigationLinkCompat(value: ContainerRoute.creation(creation.id), path: $path) {
                            ContainerCreationLabel(creation: creation)
                        }
                    }
                    Section("Statistics") {
                        NavigationLink("Power Usage") {
                            PowerUsageView()
                        }
                    }
                    Section("Terminal") {
                        NavigationLink("Ghostty Configuration") {
                            GhosttyConfigurationView(settings: settings)
                        }
                    }
                }
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .modifier(ContainerDestinationModifier(path: $path, dismissSettings: dismiss))
                .modifier(ContainerImporterModifier(isPresented: $isImportingContainer) { creation in
                    path.append(.creation(creation.id))
                })
                .alert("No Location Access", isPresented: $location.isPresentingDeniedAlert) {
                    Button("Open Settings") {
                        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                    }
                    Button("OK", role: .cancel) {}
                }
            }
            .onAppear {
                location.isSettingsVisible = true
            }
            .onDisappear {
                location.isSettingsVisible = false
                location.isPresentingDeniedAlert = false
            }
            .interactiveDismissDisabled(!store.exportProgress.isEmpty)
        }
    }

    private var caffeinateToggle: some View {
        let isCaffeinateEnabled = settings.isCaffeinateEnabled
        return Toggle("Keep Running in Background", isOn: Binding {
            isCaffeinateEnabled
        } set: { isEnabled in
            location.setCaffeinateEnabled(isEnabled)
        })
    }
}
