import Perception
import SwiftUI
import SwiptermKit
import UIKit
import UniformTypeIdentifiers
#if DEBUG || SIDELOAD
    import SwipDebugKit
#endif

struct SetupView: View {
    private enum Field {
        case name
        case archiveURL
        case image
        case username
        case password
    }

    @Binding var draft: SetupDraft
    let onCreated: (ContainerCreation) -> Void

    @Environment(LinuxDistributionCatalogStore.self) private var catalog
    @Environment(ContainerSystem.self) private var system
    @Environment(ContainerStore.self) private var store
    #if DEBUG || SIDELOAD
        private enum SetupStep {
            case certificate(ContainerCreation.Request)
            case swipDebug(ContainerCreation.Request)
        }

        @State private var step: SetupStep?
        @Environment(DeveloperCertificateStore.self) private var certificates
        @Environment(JITController.self) private var jit
    #endif

    @State private var showFileImporter = false
    @State private var importsContainer = false
    @State private var showSoftware = false
    @State private var alert: AlertState?
    @FocusState private var focusedField: Field?

    var body: some View {
        WithPerceptionTracking {
            Form {
                Section {
                    LabeledContentCompat("Name") {
                        TextField("Name", text: $draft.containerName, prompt: Text(verbatim: draft.platform.defaultContainerName))
                            .foregroundStyle(.primary)
                            .focused($focusedField, equals: .name)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .disableAutocorrection(true)
                            .textInputAutocapitalization(.never)
                        #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
                            .accessibilityIdentifier("store-screenshot-setup")
                        #endif
                    }

                    if ContainerPlatform.available.count > 1 {
                        Picker("Platform", selection: clearingFocus($draft.platform)) {
                            ForEach(ContainerPlatform.available, id: \.self) { platform in
                                Text(verbatim: platform.displayName)
                                    .tag(platform)
                            }
                        }
                    }

                    if draft.platform == .linux {
                        linuxSourceRows
                    }
                }

                Section("Configuration") {
                    if draft.platform == .linux, draft.linux.distribution?.kernelSource != KernelSource.none {
                        Picker("Kernel", selection: clearingFocus($draft.linux.kernel)) {
                            Text(verbatim: "Swipterm").tag(ContainerKernel.swipterm)
                            Text("Container").tag(ContainerKernel.container)
                        }
                    }
                    if isInitialSetup {
                        Button {
                            focusedField = nil
                            showSoftware = true
                        } label: {
                            softwareLabel
                        }
                        .foregroundStyle(.primary)
                    } else {
                        NavigationLink {
                            softwareView
                        } label: {
                            softwareLabel
                        }
                    }
                }

                Section("User") {
                    if draft.platform == .linux {
                        Toggle("Don’t Use Separate User", isOn: clearingFocus($draft.linux.usesRootUser))
                    }
                    if draft.platform != .linux || !draft.linux.usesRootUser {
                        LabeledContentCompat("Username") {
                            TextField("Username", text: $draft.username, prompt: Text(verbatim: Self.fallbackUsername))
                                .foregroundStyle(.primary)
                                .focused($focusedField, equals: .username)
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .disableAutocorrection(true)
                                .textInputAutocapitalization(.never)
                                .submitLabel(.next)
                                .onSubmit { focusedField = .password }
                        }
                    }
                    LabeledContentCompat("Password") {
                        TextField("Password", text: $draft.password.masked { focusedField == .password }, prompt: Text("Optional"))
                            .foregroundStyle(.primary)
                            .focused($focusedField, equals: .password)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .textContentType(.oneTimeCode)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                    }
                }

                if isInitialSetup {
                    if #available(iOS 17, *) {
                        Section {
                            createButton
                                .foregroundStyle(canInstall ? Color.white : Color(uiColor: .tertiaryLabel))
                                .listRowBackground(canInstall ? Color(uiColor: .systemBlue) : nil)
                        }

                        Section {
                            importButton
                        }
                        .listSectionSpacing(12)
                    } else {
                        Section {
                            VStack(spacing: 12) {
                                createButton
                                    .buttonStyle(LegacySetupButtonStyle(isPrimary: true, isEnabled: canInstall))
                                importButton
                                    .buttonStyle(LegacySetupButtonStyle(isPrimary: false, isEnabled: true))
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .scrollDismissesKeyboardInteractivelyCompat()
            .modifier(FormColumnModifier())
            .navigationTitle(isInitialSetup ? "Swipterm Setup" : "New Container")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarItemCompat(isPresent: !isInitialSetup, placement: .confirmationAction) {
                Button(action: startInstall) {
                    installTitle
                }
                .disabled(!canInstall)
            }
            #if DEBUG || SIDELOAD
            .navigationDestinationCompat(isPresented: Binding {
                step != nil
            } set: { presented in
                if !presented { step = nil }
            }) {
                switch step {
                case let .certificate(request):
                    DeveloperCertificateSetupView {
                        if needsJITSetup {
                            step = .swipDebug(request)
                        } else {
                            create(request)
                        }
                    }
                case let .swipDebug(request):
                    SwipDebugSetupView(purpose: JITController.purpose) {
                        jit.swipDebugAuthorizationChanged(true)
                        create(request)
                    } onBlocked: { _ in
                        jit.swipDebugAuthorizationChanged(false)
                    } onSkip: {
                        create(request)
                    }
                case nil:
                    EmptyView()
                }
            }
            #endif
            .sheet(isPresented: $showSoftware) {
                WithPerceptionTracking {
                    NavigationStackCompat {
                        softwareView
                    }
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    if importsContainer {
                        create(.importArchive(url))
                        return
                    }
                    draft.linux.customFileURL = url
                    applyAutoContainerName(Self.suggestedContainerName(fromArchive: url.lastPathComponent))
                } catch {
                    alert = AlertState(String(localized: "Can’t Create Container"), errorMessage: error.diagnosticMessage)
                }
            }
            .alert($alert)
            .task(id: selectedDistribution) {
                if let distribution = selectedDistribution {
                    await loadReleases(for: distribution)
                }
            }
            .onChangeCompat(of: platformFailure, initial: true) { failure in
                if let failure {
                    alert = AlertState(String(localized: "Can’t Create Container"), errorMessage: failure)
                }
            }
            .onChangeCompat(of: draft.platform) { platform in
                switch platform {
                case .linux:
                    applySource(draft.linux.source)
                case .macOS:
                    applyAutoContainerName(platform.defaultContainerName)
                }
            }
            .onChangeCompat(of: draft.linux.source) { newSource in
                applySource(newSource)
            }
            .onChangeCompat(of: draft.linux.customRemoteURLText) {
                if let url = draft.linux.remoteArchiveURL {
                    applyAutoContainerName(Self.suggestedContainerName(fromArchive: url.lastPathComponent))
                }
            }
            .onChangeCompat(of: draft.linux.customImageText) {
                if let imageReference = draft.linux.imageReference {
                    applyAutoContainerName(Self.suggestedContainerName(fromImage: imageReference))
                }
            }
            .onChangeCompat(of: selectedDistribution.map(catalog.releases(for:))) {
                syncSelectedRelease()
            }
            .onChangeCompat(of: draft.linux.release(in: catalog)) { release in
                guard let distribution = draft.linux.distribution else { return }
                if !distribution.shells(for: release).contains(draft.linux.software.shell!) {
                    draft.linux.software.shell = .bash
                }
                draft.linux.software.developerTools.formIntersection(distribution.developerTools)
                draft.linux.software.agents.formIntersection(distribution.agents)
            }
        }
    }

    private var isInitialSetup: Bool {
        store.containers.isEmpty
    }

    @ViewBuilder
    private var linuxSourceRows: some View {
        Picker("Distribution", selection: clearingFocus($draft.linux.source)) {
            ForEach(LinuxDistribution.allCases) { distribution in
                Text(verbatim: distribution.displayName)
                    .tag(SetupDraft.Linux.Source.distribution(distribution))
            }
            Section("Custom") {
                Text("Local Archive")
                    .tag(SetupDraft.Linux.Source.localArchive)
                Text("Archive URL")
                    .tag(SetupDraft.Linux.Source.archiveURL)
                Text("Container Image")
                    .tag(SetupDraft.Linux.Source.image)
            }
        }

        switch draft.linux.source {
        case let .distribution(distribution):
            let selectedReleaseID = draft.linux.release(in: catalog)?.id
            SetupReleasePicker(
                selectedReleaseID: clearingFocus(Binding {
                    selectedReleaseID
                } set: { newValue in
                    draft.linux.selectedReleaseID = newValue
                }),
                loadState: catalog.loadState(for: distribution),
                releases: catalog.releases(for: distribution),
                onRetry: {
                    Task { await loadReleases(for: distribution) }
                }
            )
        case .localArchive:
            Button {
                focusedField = nil
                importsContainer = false
                showFileImporter = true
            } label: {
                LabeledContentCompat("Archive") {
                    if let customFileURL = draft.linux.customFileURL {
                        Text(customFileURL.lastPathComponent)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    } else {
                        Text("Choose File…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .foregroundStyle(.primary)
        case .archiveURL:
            TextField("Archive URL", text: $draft.linux.customRemoteURLText, prompt: Text(verbatim: "https://example.com/rootfs.tar.xz"))
                .focused($focusedField, equals: .archiveURL)
                .keyboardType(.URL)
                .textContentType(.URL)
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)
        case .image:
            TextField("Image", text: $draft.linux.customImageText, prompt: Text(verbatim: "docker.io/library/debian:trixie"))
                .focused($focusedField, equals: .image)
                .keyboardType(.URL)
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)
        }
    }

    private var createButton: some View {
        Button {
            startInstall()
        } label: {
            installTitle
                .frame(maxWidth: .infinity)
        }
        .disabled(!canInstall)
    }

    private var importButton: some View {
        Button {
            focusedField = nil
            importsContainer = true
            showFileImporter = true
        } label: {
            Text("Import…")
                .frame(maxWidth: .infinity)
        }
    }

    private func create(_ request: ContainerCreation.Request) {
        #if DEBUG || SIDELOAD
            step = nil
        #endif
        do {
            if let creation = try system.create(request) {
                onCreated(creation)
            }
        } catch {
            alert = AlertState(String(localized: "Can’t Create Container"), errorMessage: error.diagnosticMessage)
        }
    }

    private var softwareView: SetupSoftwareView {
        switch draft.platform {
        case .linux:
            SetupSoftwareView(
                platform: .linux,
                software: $draft.linux.software,
                ssh: $draft.ssh,
                shells: draft.linux.distribution?.shells(for: draft.linux.release(in: catalog)) ?? [],
                developerTools: draft.linux.distribution?.developerTools ?? DeveloperTool.allCases,
                agents: draft.linux.distribution?.agents ?? CodingAgent.allCases
            )
        case .macOS:
            SetupSoftwareView(
                platform: .macOS,
                software: $draft.macOSSoftware,
                ssh: $draft.ssh,
                shells: MacOSSoftware.shells,
                developerTools: MacOSSoftware.developerTools,
                agents: MacOSSoftware.agents
            )
        }
    }

    private var softwareLabel: some View {
        let software = switch draft.platform {
        case .linux: draft.linux.software
        case .macOS: draft.macOSSoftware
        }
        let shell = software.shell!.displayName
        let count = software.developerTools.count + software.agents.count + (draft.ssh.isEnabled ? 1 : 0)
        return LabeledContentCompat("Software") {
            count == 0 ? Text(shell) : Text("\(shell) + \(count)")
        }
    }

    #if DEBUG || SIDELOAD
        private var needsCertificate: Bool {
            draft.platform == .macOS && DarwinSupport.shared?.extensions != nil && certificates.status != .valid
        }

        private var needsJITSetup: Bool {
            jit.needsSwipDebug(for: draft.platform)
        }
    #endif

    private var installTitle: Text {
        #if DEBUG || SIDELOAD
            if needsCertificate || needsJITSetup { return Text("Next") }
        #endif
        return Text("Create")
    }

    private var platformFailure: String? {
        #if DEBUG || SIDELOAD
            if draft.platform == .macOS {
                return DarwinSupport.shared?.extensions?.configurationFailure?.diagnosticMessage
            }
        #endif
        return nil
    }

    private var canInstall: Bool {
        guard draft.platform == .linux else { return platformFailure == nil }
        let linux = draft.linux
        return switch linux.source {
        case .distribution:
            linux.release(in: catalog) != nil
        case .localArchive:
            linux.customFileURL != nil
        case .archiveURL:
            linux.remoteArchiveURL != nil
        case .image:
            linux.imageReference != nil
        }
    }

    private func clearingFocus<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding {
            binding.wrappedValue
        } set: { newValue in
            focusedField = nil
            binding.wrappedValue = newValue
        }
    }

    private func applyAutoContainerName(_ suggested: String) {
        let trimmed = draft.containerName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || draft.containerName == draft.lastAutoContainerName {
            draft.containerName = suggested
            draft.lastAutoContainerName = suggested
        }
    }

    private func applySource(_ source: SetupDraft.Linux.Source) {
        switch source {
        case let .distribution(distribution):
            applyAutoContainerName(distribution.defaultContainerName)
            if distribution.kernelSource == .none {
                draft.linux.kernel = .swipterm
            }
            syncSelectedRelease()
        case .localArchive:
            if let customFileURL = draft.linux.customFileURL {
                applyAutoContainerName(Self.suggestedContainerName(fromArchive: customFileURL.lastPathComponent))
            }
        case .archiveURL:
            if let url = draft.linux.remoteArchiveURL {
                applyAutoContainerName(Self.suggestedContainerName(fromArchive: url.lastPathComponent))
            }
        case .image:
            if let imageReference = draft.linux.imageReference {
                applyAutoContainerName(Self.suggestedContainerName(fromImage: imageReference))
            }
        }
    }

    private func syncSelectedRelease() {
        guard let distribution = draft.linux.distribution else { return }
        if let selectedReleaseID = draft.linux.selectedReleaseID,
           catalog.releases(for: distribution).contains(where: { $0.id == selectedReleaseID })
        {
            return
        }
        draft.linux.selectedReleaseID = catalog.defaultRelease(for: distribution)?.id
    }

    private var selectedDistribution: LinuxDistribution? {
        draft.platform == .linux ? draft.linux.distribution : nil
    }

    private func loadReleases(for distribution: LinuxDistribution) async {
        await catalog.loadIfNeeded(for: distribution)
        guard !Task.isCancelled, selectedDistribution == distribution else { return }
        if case let .failed(message) = catalog.loadState(for: distribution) {
            alert = AlertState(String(localized: "Couldn’t Load Versions"), errorMessage: message)
        }
    }

    private func startInstall() {
        focusedField = nil
        do {
            let request = try ContainerCreation.Request.create(draft.creation(
                release: draft.linux.release(in: catalog),
                defaultSSHPort: SSHServer.defaultPort(network: system.network),
                defaultUsername: Self.fallbackUsername
            ))
            #if DEBUG || SIDELOAD
                if needsCertificate {
                    step = .certificate(request)
                    return
                }
                if needsJITSetup {
                    step = .swipDebug(request)
                    return
                }
            #endif
            create(request)
        } catch {
            alert = AlertState(String(localized: "Can’t Create Container"), errorMessage: error.diagnosticMessage)
        }
    }

    static var fallbackUsername: String {
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: "iphone"
        case .pad: "ipad"
        default: "linux"
        }
    }

    private static func suggestedContainerName(fromArchive fileName: String) -> String {
        var name = fileName
        for suffix in [".tar.xz", ".tar.gz", ".tar.bz2", ".tar.lzma", ".txz", ".tgz", ".tbz2", ".tar"] {
            if name.lowercased().hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count))
                break
            }
        }
        return Container.sanitizedName(name, platform: .linux)
    }

    private static func suggestedContainerName(fromImage reference: OCIReference) -> String {
        Container.sanitizedName(String(reference.repository.split(separator: "/").last!), platform: .linux)
    }
}

private struct SetupReleasePicker: View {
    @Binding var selectedReleaseID: String?
    let loadState: LinuxDistributionCatalogStore.LoadState
    let releases: [LinuxReleaseImage]
    let onRetry: () -> Void

    var body: some View {
        if !releases.isEmpty {
            Picker("Version", selection: $selectedReleaseID) {
                ForEach(releases) { release in
                    Group {
                        if let localizedTitle = release.localizedTitle {
                            Text(localizedTitle)
                        } else {
                            Text(release.displayTitle)
                        }
                    }
                    .tag(Optional(release.id))
                }
            }
        } else {
            switch loadState {
            case .loading:
                LabeledContentCompat("Version") {
                    ProgressView()
                }
            case .loaded:
                LabeledContentCompat("Version") {
                    Text("No Results")
                        .foregroundStyle(.secondary)
                }
            case .failed:
                LabeledContentCompat("Version") {
                    Button("Retry", action: onRetry)
                }
            }
        }
    }
}

struct FormColumnModifier: ViewModifier {
    private static let maxWidth: CGFloat = 640

    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        let margin = (width - Self.maxWidth) / 2
        content
            .scrollContentMarginsCompat(.horizontal, margin > 20 ? margin : nil)
            .onGeometryChangeCompat(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                width = newWidth
            }
    }
}

private struct LegacySetupButtonStyle: ButtonStyle {
    let isPrimary: Bool
    let isEnabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .foregroundStyle(foregroundColor(isPressed: configuration.isPressed))
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
            )
    }

    private func foregroundColor(isPressed: Bool) -> Color {
        if isPrimary {
            guard isEnabled else { return Color(uiColor: .tertiaryLabel) }
            return isPressed ? Color.white.opacity(0.75) : .white
        }
        return isPressed ? Color.accentColor.opacity(0.5) : .accentColor
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        if isPrimary {
            guard isEnabled else { return Color(uiColor: .secondarySystemGroupedBackground) }
            return isPressed ? Color.accentColor.opacity(0.8) : .accentColor
        }
        return Color(uiColor: isPressed ? .systemFill : .secondarySystemGroupedBackground)
    }
}

private extension Binding<String> {
    func masked(revealed: @escaping () -> Bool) -> Binding<String> {
        Binding {
            revealed() ? wrappedValue : String(repeating: "•", count: wrappedValue.count)
        } set: {
            if revealed() {
                wrappedValue = $0
            }
        }
    }
}
