#if DEBUG || SIDELOAD
    import Perception
    import SwiftUI
    import UniformTypeIdentifiers

    struct DeveloperCertificateRow: View {
        @Environment(DeveloperCertificateStore.self) private var store

        var body: some View {
            WithPerceptionTracking {
                NavigationLink {
                    DeveloperCertificateView()
                } label: {
                    LabeledContentCompat("Developer Certificate") {
                        Text(statusText)
                    }
                }
            }
        }

        private var statusText: LocalizedStringKey {
            if store.loadFailure != nil { return "Unavailable" }
            return switch store.status {
            case .notConfigured: "Not Configured (certificate)"
            case .valid: "Configured (certificate)"
            case .expired: "Expired"
            case .teamMismatch: "Team Mismatch"
            }
        }
    }

    struct DeveloperCertificateView: View {
        @Environment(DeveloperCertificateStore.self) private var store

        @State private var isReimporting = false
        @State private var isConfirmingDelete = false
        @State private var alert: AlertState?

        var body: some View {
            WithPerceptionTracking {
                Group {
                    if store.status == .valid {
                        CertificatePage(isConfigured: true) {
                            Button {
                                isReimporting = true
                            } label: {
                                Text("Reimport…")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .navigationDestinationCompat(isPresented: $isReimporting) {
                            DeveloperCertificateSetupView {
                                isReimporting = false
                            }
                        }
                    } else {
                        DeveloperCertificateSetupView()
                    }
                }
                .toolbarItemCompat(isPresent: store.certificate != nil || store.loadFailure != nil, placement: .navigationBarTrailing) {
                    Button(role: .destructive) {
                        isConfirmingDelete = true
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .confirmationDialog("Delete Developer Certificate?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            do {
                                try store.delete()
                            } catch {
                                alert = AlertState(
                                    String(localized: "Couldn’t Delete Developer Certificate"),
                                    errorMessage: error.diagnosticMessage
                                )
                            }
                        }
                    }
                }
                .alert($alert)
            }
        }
    }

    struct DeveloperCertificateSetupView: View {
        var onImported: (() -> Void)?

        @Environment(DeveloperCertificateStore.self) private var store
        @State private var isPresentingFileImporter = false
        @State private var isPresentingMacImporter = false
        @State private var importRevisionBeforeMacSheet: Int?
        @State private var isPresentingPassword = false
        @State private var pendingFile = Data()

        var body: some View {
            WithPerceptionTracking {
                CertificatePage(isConfigured: false) {
                    Button {
                        isPresentingFileImporter = true
                    } label: {
                        Text("Import from File")
                            .frame(maxWidth: .infinity)
                    }
                    if store.canImportFromSideStore {
                        Button(action: store.importFromSideStore) {
                            Text("Import from SideStore")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    Button {
                        importRevisionBeforeMacSheet = store.importRevision
                        isPresentingMacImporter = true
                    } label: {
                        Text("Import from Mac")
                            .frame(maxWidth: .infinity)
                    }
                }
                .fileImporter(isPresented: $isPresentingFileImporter, allowedContentTypes: [.pkcs12]) { result in
                    do {
                        let url = try result.get()
                        pendingFile = try url.withSecurityScopedAccess { try Data(contentsOf: url) }
                        isPresentingPassword = true
                    } catch {
                        store.importFailure = error.diagnosticMessage
                    }
                }
                .sheet(isPresented: $isPresentingMacImporter, onDismiss: { importRevisionBeforeMacSheet = nil }) {
                    MacCertificateImportView()
                }
                .valueAlert(String(localized: "Password"), isPresented: $isPresentingPassword) { password in
                    store.importCertificate(pendingFile, password: password)
                }
                .onChangeCompat(of: importRevisionBeforeMacSheet ?? store.importRevision) {
                    onImported?()
                }
            }
        }
    }

    private struct CertificatePage<Actions: View>: View {
        let isConfigured: Bool
        @ViewBuilder let actions: () -> Actions

        var body: some View {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 24) {
                        Image(systemName: "signature")
                            .font(.system(size: 56))
                            .foregroundStyle(.tint)
                            .overlay(alignment: .bottomTrailing) {
                                if isConfigured {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 27))
                                        .foregroundStyle(.white, .green)
                                        .background(.background, in: Circle().inset(by: -2))
                                        .offset(x: 4, y: 4)
                                }
                            }
                            .accessibilityHidden(true)
                        let title = isConfigured ? Text("Developer Certificate Configured") : Text("Set Up Developer Certificate")
                        title.font(.largeTitle.bold())
                        let message = isConfigured
                            ? Text("Swipterm can run macOS containers at native speed.")
                            : Text("Swipterm uses a developer certificate to run macOS containers at native speed.")
                        message
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 520)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8, content: actions)
                    .buttonStyle(CertificateButtonStyle(prominent: isConfigured))
                    .controlSize(.large)
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 8)
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private struct CertificateButtonStyle: PrimitiveButtonStyle {
        let prominent: Bool

        @ViewBuilder
        func makeBody(configuration: Configuration) -> some View {
            if #available(iOS 26, *) {
                if prominent {
                    Button(configuration).buttonStyle(.glassProminent)
                } else {
                    Button(configuration).buttonStyle(.glass)
                }
            } else if prominent {
                Button(configuration).buttonStyle(.borderedProminent)
            } else {
                Button(configuration).buttonStyle(.bordered)
            }
        }
    }

    struct CertificateImportFailureModifier: ViewModifier {
        let isEnabled: Bool

        @Environment(DeveloperCertificateStore.self) private var store

        func body(content: Content) -> some View {
            WithPerceptionTracking {
                let alert = isEnabled ? store.importFailure.map {
                    AlertState(String(localized: "Couldn’t Import Developer Certificate"), errorMessage: $0)
                } : nil
                content
                    .alert(Binding<AlertState?> {
                        alert
                    } set: { _ in
                        store.importFailure = nil
                    })
            }
        }
    }
#endif
