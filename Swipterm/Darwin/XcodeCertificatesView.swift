#if DEBUG || SIDELOAD
    import SwiftUI

    struct XcodeCertificatesView: View {
        let store: XcodeStore
        let account: String
        let team: XcodeTeam
        @Binding var path: [XcodeRoute]
        @Binding var alert: AlertState?
        @Binding var revokedCertificateID: String?

        @Environment(\.dismiss) private var dismiss
        @State private var certificates: XcodeCertificateList?
        @State private var isLoading = false
        @State private var isCreating = false
        @State private var choosingType = false

        var body: some View {
            Form {
                if let certificates {
                    let groups = Dictionary(grouping: certificates.items, by: \.typeName)
                    ForEach(groups.keys.sorted(), id: \.self) { type in
                        Section {
                            ForEach(groups[type]!) { certificate in
                                NavigationLinkCompat(value: XcodeRoute.certificate(account, team, certificate), path: $path) {
                                    CertificateLabel(
                                        name: certificate.machine.isEmpty ? certificate.name : certificate.machine,
                                        expires: certificate.expires,
                                        installed: certificate.installed
                                    )
                                }
                            }
                        } header: {
                            Text(verbatim: type).textCase(nil)
                        }
                    }
                }
            }
            .overlay {
                if certificates == nil, isLoading {
                    ProgressView()
                } else if let certificates, certificates.items.isEmpty {
                    ContentUnavailableViewCompat(
                        title: certificates.warning == nil ? "No Certificates" : "Unavailable",
                        systemImage: "checkmark.seal"
                    )
                }
            }
            .navigationTitle("Certificates")
            .toolbarItemCompat(isPresent: certificates?.creationTypes.isEmpty == false, placement: .navigationBarTrailing) {
                if isCreating {
                    ProgressView()
                } else {
                    Button {
                        choosingType = true
                    } label: {
                        Label("Create Certificate", systemImage: "plus")
                    }
                    .disabled(isLoading)
                    .confirmationDialog("Create Certificate", isPresented: $choosingType, titleVisibility: .visible) {
                        ForEach((certificates?.creationTypes ?? []).sorted { $0.name < $1.name }) { type in
                            Button(type.name) { create(type) }
                        }
                    }
                }
            }
            .disabled(isCreating)
            .refreshable { if !isCreating { await load() } }
            .onChangeCompat(of: revokedCertificateID, initial: true) { id in
                guard let id else { return }
                certificates?.items.removeAll { $0.id == id }
                revokedCertificateID = nil
            }
            .task { if certificates == nil { await load() } }
        }

        private func load() async {
            guard !isLoading else { return }
            isLoading = true
            defer { isLoading = false }
            do {
                let list = try await store.portal(for: account).certificates(for: team)
                guard !Task.isCancelled else { return }
                certificates = list
                if let warning = list.warning {
                    alert = .xcodeLoadFailure(
                        String(localized: "Couldn’t Load Certificates"), error: HostCommands.Failure(message: warning), retry: load
                    )
                }
            } catch {
                guard !Task.isCancelled else { return }
                alert = .xcodeLoadFailure(
                    String(localized: "Couldn’t Load Certificates"), error: error, retry: load,
                    dismiss: certificates == nil ? dismiss : nil
                )
            }
        }

        private func create(_ type: XcodeCertificateList.CreationType) {
            isCreating = true
            Task {
                defer { isCreating = false }
                do {
                    try await store.portal(for: account).create(type, for: team)
                    await load()
                } catch {
                    alert = AlertState(String(localized: "Couldn’t Create Certificate"), errorMessage: error.diagnosticMessage)
                }
            }
        }
    }

    struct XcodeCertificateView: View {
        let store: XcodeStore
        let account: String
        let team: XcodeTeam
        let certificate: XcodeCertificate
        @Binding var alert: AlertState?
        let didRevoke: () -> Void

        @Environment(\.dismiss) private var dismiss
        @State private var confirmingRevoke = false
        @State private var isRevoking = false

        var body: some View {
            Form {
                Section {
                    LabeledContentCompat("Name", value: certificate.name)
                    if !certificate.creator.isEmpty {
                        LabeledContentCompat("Created By", value: certificate.creator)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Serial Number")
                        Text(verbatim: certificate.id)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if certificate.issued.timeIntervalSince1970 > 0 {
                        LabeledContentCompat("Issue Date") {
                            Text(certificate.issued, format: .dateTime.year().month().day())
                        }
                    }
                    LabeledContentCompat("Expiration Date") {
                        Text(certificate.expires, format: .dateTime.year().month().day())
                    }
                    LabeledContentCompat("Status") {
                        if certificate.expires < Date() {
                            Text("Expired")
                        } else if certificate.installed {
                            Text("Installed")
                        } else {
                            Text("Not Installed")
                        }
                    }
                }
                if certificate.canRevoke {
                    Section {
                        Button(role: .destructive) {
                            confirmingRevoke = true
                        } label: {
                            HStack {
                                Text("Revoke")
                                if isRevoking {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isRevoking)
                        .confirmationDialog("Revoke Certificate?", isPresented: $confirmingRevoke, titleVisibility: .visible) {
                            Button("Revoke", role: .destructive) { revoke() }
                        } message: {
                            Text("Apps and provisioning profiles that use this certificate may stop working.")
                        }
                    }
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
        }

        private func revoke() {
            isRevoking = true
            Task {
                defer { isRevoking = false }
                do {
                    try await store.portal(for: account).revoke(certificate, for: team)
                    didRevoke()
                    dismiss()
                } catch {
                    alert = AlertState(String(localized: "Couldn’t Revoke Certificate"), errorMessage: error.diagnosticMessage)
                }
            }
        }
    }

    private struct CertificateLabel: View {
        let name: String
        let expires: Date
        let installed: Bool

        private var detail: String {
            if expires < Date() { return String(localized: "Expired") }
            return String(localized: "Expires \(expires.formatted(date: .abbreviated, time: .omitted))")
        }

        var body: some View {
            HStack(spacing: 12) {
                XcodeLabel(title: name, detail: detail)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if installed {
                    Spacer(minLength: 0)
                    Text("Installed")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                }
            }
        }
    }
#endif
