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

        @State private var isPresentingFileImporter = false
        @State private var isPresentingMacImporter = false
        @State private var isConfirmingDelete = false
        @State private var alert: AlertState?

        var body: some View {
            WithPerceptionTracking {
                Form {
                    if let certificate = store.certificate {
                        Section {
                            LabeledContentCompat("Name", value: certificate.name)
                            LabeledContentCompat("Team ID", value: certificate.teamIdentifier)
                            LabeledContentCompat("Expiration Date") {
                                Text(certificate.expirationDate, format: .dateTime.year().month().day())
                            }
                        }
                    }
                    Section("Actions") {
                        Button("Import from File") {
                            isPresentingFileImporter = true
                        }
                        Button("Import from Mac") {
                            isPresentingMacImporter = true
                        }
                        if store.canImportFromSideStore {
                            Button("Import from SideStore") {
                                store.importFromSideStore()
                            }
                        }
                        if store.certificate != nil || store.loadFailure != nil {
                            Button("Delete", role: .destructive) {
                                isConfirmingDelete = true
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
                    }
                }
                .navigationTitle("Developer Certificate")
                .navigationBarTitleDisplayMode(.inline)
                .modifier(CertificateImporterModifier(
                    isPresentingFileImporter: $isPresentingFileImporter,
                    isPresentingMacImporter: $isPresentingMacImporter
                ))
                .alert($alert)
            }
        }
    }

    struct DeveloperCertificateSetupView: View {
        let onImported: () -> Void

        @Environment(DeveloperCertificateStore.self) private var store
        @State private var isPresentingFileImporter = false
        @State private var isPresentingMacImporter = false
        @State private var importRevisionBeforeMacSheet: Int?

        var body: some View {
            WithPerceptionTracking {
                GeometryReader { proxy in
                    ScrollView {
                        VStack(spacing: 24) {
                            Image(systemName: "signature")
                                .font(.system(size: 56))
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                            Text("Set Up Developer Certificate")
                                .font(.largeTitle.bold())
                            Text("Swipterm uses a developer certificate to run macOS containers at native speed.")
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
                    VStack(spacing: 8) {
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
                    .buttonStyle(ImportButtonStyle())
                    .controlSize(.large)
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 8)
                }
                .navigationBarTitleDisplayMode(.inline)
                .modifier(CertificateImporterModifier(
                    isPresentingFileImporter: $isPresentingFileImporter,
                    isPresentingMacImporter: $isPresentingMacImporter,
                    onMacDismiss: { importRevisionBeforeMacSheet = nil }
                ))
                .onChangeCompat(of: importRevisionBeforeMacSheet ?? store.importRevision) {
                    switch store.status {
                    case .valid:
                        onImported()
                    case .expired:
                        store.importFailure = DarwinExtensionError.expiredCertificate.diagnosticMessage
                    case .notConfigured, .teamMismatch:
                        break
                    }
                }
            }
        }

        private struct ImportButtonStyle: PrimitiveButtonStyle {
            @ViewBuilder
            func makeBody(configuration: Configuration) -> some View {
                if #available(iOS 26, *) {
                    Button(configuration).buttonStyle(.glass)
                } else {
                    Button(configuration).buttonStyle(.bordered)
                }
            }
        }
    }

    private struct CertificateImporterModifier: ViewModifier {
        @Binding var isPresentingFileImporter: Bool
        @Binding var isPresentingMacImporter: Bool
        var onMacDismiss: (() -> Void)?

        @Environment(DeveloperCertificateStore.self) private var store
        @State private var isPresentingPassword = false
        @State private var pendingFile = Data()

        func body(content: Content) -> some View {
            content
                .fileImporter(isPresented: $isPresentingFileImporter, allowedContentTypes: [.pkcs12]) { result in
                    do {
                        let url = try result.get()
                        pendingFile = try url.withSecurityScopedAccess { try Data(contentsOf: url) }
                        isPresentingPassword = true
                    } catch {
                        store.importFailure = error.diagnosticMessage
                    }
                }
                .sheet(isPresented: $isPresentingMacImporter, onDismiss: onMacDismiss) {
                    MacCertificateImportView()
                }
                .valueAlert(String(localized: "Password"), isPresented: $isPresentingPassword) { password in
                    store.importCertificate(pendingFile, password: password)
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
