#if DEBUG || SIDELOAD
    import Perception
    import SwiftUI
    import SwiptermDarwin
    import UniformTypeIdentifiers

    private enum XcodeRoute: Hashable {
        case versions
        case major(String)
    }

    struct XcodePanel: View {
        let store: XcodeStore
        let onInstall: (XcodeInstallation.Input) -> Void

        @State private var editMode: EditMode = .inactive
        @State private var path: [XcodeRoute] = []
        @State private var isLoading = true
        @State private var isImporting = false
        @State private var preparation: Task<Void, Never>?
        @State private var signIn = AppleDeveloperFormPrompt()
        @State private var prepared: Result<XcodeInstallation.Input, any Error>?
        @State private var deletionTarget: DarwinXcode?
        @State private var alert: AlertState?

        var body: some View {
            WithPerceptionTracking {
                let installed = store.installed
                let deleting = store.deleting
                let releases = store.releases
                let isInstalling = store.isInstalling
                let isLoading = isLoading
                let latest = releases?.first { $0.channel == .release }
                NavigationStackCompat(path: $path) {
                    Form {
                        if !installed.isEmpty {
                            Section("Installed") {
                                ForEach(installed) { xcode in
                                    InstalledXcodeRow(
                                        xcode: xcode,
                                        version: version(of: xcode),
                                        isDeleting: deleting.contains(xcode.id)
                                    ) {
                                        if !editMode.isEditing { select(xcode) }
                                    }
                                    .deleteDisabled(editMode != .active || deleting.contains(xcode.id))
                                }
                                .onDelete { offsets in
                                    if let index = offsets.first { deletionTarget = installed[index] }
                                }
                            }
                        }
                        Section("Available") {
                            if let latest {
                                if !installed.contains(where: { $0.build == latest.build }) {
                                    XcodeReleaseRow(store: store, release: latest, isFeatured: true, onInstall: install)
                                }
                            } else {
                                LabeledContentCompat("Version") {
                                    if isLoading {
                                        ProgressView()
                                    } else {
                                        Button("Retry") {
                                            Task { await load() }
                                        }
                                    }
                                }
                                .frame(minHeight: 39)
                            }
                            NavigationLinkCompat(value: XcodeRoute.versions, path: $path) {
                                Text("All Versions")
                            }
                            .disabled(releases == nil)
                            Button("Import from File") {
                                isImporting = true
                            }
                            .disabled(isInstalling)
                        }
                    }
                    .navigationTitle(Text(verbatim: "Xcode"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarItemCompat(isPresent: !installed.isEmpty, placement: .navigationBarTrailing) {
                        EditButton()
                    }
                    .environment(\.editMode, $editMode)
                    .onChangeCompat(of: installed.isEmpty) { isEmpty in
                        if isEmpty { editMode = .inactive }
                    }
                    .navigationDestinationCompat(for: XcodeRoute.self, path: $path) { route in
                        Group {
                            switch route {
                            case .versions:
                                XcodeVersionsView(store: store, path: $path, onInstall: install)
                            case let .major(major):
                                XcodeMajorVersionView(store: store, major: major, onInstall: install)
                            }
                        }
                        .navigationBarTitleDisplayMode(.inline)
                    }
                }
                .frame(idealWidth: 320, idealHeight: 420)
                .presentationDetentsCompat([.medium, .large], dragIndicator: .visible)
                .sheet(isPresented: Perception.Bindable(signIn).isPresented, onDismiss: finishPreparation) {
                    AppleDeveloperSignInView(signIn: signIn) {
                        preparation?.cancel()
                    }
                    .onDisappear { preparation?.cancel() }
                }
                .fileImporter(isPresented: $isImporting, allowedContentTypes: [UTType(filenameExtension: "xip")!]) { result in
                    do {
                        try install(.archive(result.get()))
                    } catch {
                        alert = AlertState(String(localized: "Couldn’t Import File"), errorMessage: error.localizedDescription)
                    }
                }
                .confirmationDialog(
                    "Delete Xcode \(deletionTarget.map(displayName) ?? "")?",
                    isPresented: Binding { deletionTarget != nil } set: { if !$0 { deletionTarget = nil } },
                    titleVisibility: .visible,
                    presenting: deletionTarget
                ) { xcode in
                    Button("Delete", role: .destructive) {
                        delete(xcode)
                    }
                }
                .alert($alert)
                .onDisappear {
                    if !signIn.isPresented { preparation?.cancel() }
                }
                .task {
                    await load()
                }
            }
        }

        private func version(of xcode: DarwinXcode) -> String {
            store.releases?.first { $0.build == xcode.build }?.displayVersion ?? xcode.version
        }

        private func displayName(of xcode: DarwinXcode) -> String {
            "\(version(of: xcode)) (\(xcode.build))"
        }

        private func load() async {
            isLoading = true
            defer { isLoading = false }
            do {
                try await store.refresh()
                try await store.refreshReleases()
            } catch {
                guard !Task.isCancelled else { return }
                alert = AlertState(String(localized: "Couldn’t Load Versions"), errorMessage: error.localizedDescription)
            }
        }

        private func install(_ source: XcodeInstallation.Source) {
            guard preparation == nil else { return }
            preparation = Task {
                defer { preparation = nil }
                do {
                    let input = try await store.prepare(
                        source, authentication: AppleDeveloperAuth.supportsPasskeys ? .passkey : .password(signIn)
                    )
                    prepared = .success(input)
                } catch is CancellationError {
                } catch {
                    if !Task.isCancelled { prepared = .failure(error) }
                }
                if signIn.isPresented {
                    signIn.isPresented = false
                } else {
                    finishPreparation()
                }
            }
        }

        private func finishPreparation() {
            guard let prepared else { return }
            self.prepared = nil
            switch prepared {
            case let .success(input):
                onInstall(input)
            case let .failure(error):
                alert = AlertState(String(localized: "Couldn’t Install Xcode"), errorMessage: error.localizedDescription)
            }
        }

        private func select(_ xcode: DarwinXcode) {
            Task {
                do {
                    try await store.select(xcode)
                } catch {
                    alert = AlertState(String(localized: "Couldn’t Switch Xcode"), errorMessage: error.localizedDescription)
                }
            }
        }

        private func delete(_ xcode: DarwinXcode) {
            Task {
                do {
                    try await store.delete(xcode)
                } catch {
                    alert = AlertState(String(localized: "Couldn’t Delete Xcode"), errorMessage: error.localizedDescription)
                }
            }
        }
    }

    private struct InstalledXcodeRow: View {
        let xcode: DarwinXcode
        let version: String
        let isDeleting: Bool
        let onSelect: () -> Void

        var body: some View {
            Button {
                if !xcode.isSelected { onSelect() }
            } label: {
                HStack(spacing: 12) {
                    XcodeLabel(title: version, detail: xcode.build)
                    Spacer(minLength: 0)
                    if xcode.isSelected {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDeleting)
            .accessibilityAddTraits(xcode.isSelected ? .isSelected : [])
        }
    }

    private struct XcodeVersionsView: View {
        let store: XcodeStore
        @Binding var path: [XcodeRoute]
        let onInstall: (XcodeInstallation.Source) -> Void

        @State private var search = ""

        var body: some View {
            WithPerceptionTracking {
                let releases = store.releases ?? []
                let query = search.trimmingCharacters(in: .whitespaces)
                let matches = releases.filter {
                    "Xcode \($0.displayVersion)".localizedCaseInsensitiveContains(query) ||
                        $0.build.lowercased().hasPrefix(query.lowercased())
                }
                List {
                    if !query.isEmpty {
                        ForEach(matches) { release in
                            XcodeReleaseRow(store: store, release: release, onInstall: onInstall)
                        }
                    } else {
                        let prereleases = releases.filter { $0.channel != .release }
                        if !prereleases.isEmpty {
                            Section("Beta") {
                                ForEach(prereleases) { release in
                                    XcodeReleaseRow(store: store, release: release, onInstall: onInstall)
                                }
                            }
                        }
                        Section("Release") {
                            let majors = Set(releases.filter { $0.channel == .release }.map(\.major))
                                .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
                            ForEach(majors, id: \.self) { major in
                                NavigationLinkCompat(value: XcodeRoute.major(major), path: $path) {
                                    Text(verbatim: "Xcode \(major)")
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .overlay {
                    if #available(iOS 17, *), !query.isEmpty, matches.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                }
                .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
                .navigationTitle("All Versions")
            }
        }
    }

    private struct XcodeMajorVersionView: View {
        let store: XcodeStore
        let major: String
        let onInstall: (XcodeInstallation.Source) -> Void

        var body: some View {
            WithPerceptionTracking {
                List((store.releases ?? []).filter { $0.channel == .release && $0.major == major }) { release in
                    XcodeReleaseRow(store: store, release: release, onInstall: onInstall)
                }
                .listStyle(.insetGrouped)
                .navigationTitle(Text(verbatim: "Xcode \(major)"))
            }
        }
    }

    private struct XcodeLabel: View {
        let title: String
        let detail: String

        var body: some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                Text(verbatim: detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private struct XcodeReleaseRow: View {
        let store: XcodeStore
        let release: XcodeRelease
        var isFeatured = false
        let onInstall: (XcodeInstallation.Source) -> Void

        var body: some View {
            WithPerceptionTracking {
                HStack(spacing: 12) {
                    XcodeLabel(
                        title: release.displayVersion,
                        detail: [
                            release.build,
                            release.date.formatted(date: .abbreviated, time: .omitted),
                            release.archiveSize.formatted(.byteCount(style: .file)),
                        ].joined(separator: " · ")
                    )
                    Spacer(minLength: 0)
                    if store.installed.contains(where: { $0.build == release.build }) {
                        Text("Installed")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if case let .release(pending) = store.preparing, pending.build == release.build {
                        ProgressView()
                            .accessibilityLabel("Signing In")
                    } else if isFeatured {
                        Button("Install", action: install)
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .disabled(store.isInstalling)
                    } else {
                        Button(action: install) {
                            Image(systemName: "icloud.and.arrow.down")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .padding(.vertical, -4)
                        .padding(.trailing, -10)
                        .accessibilityLabel("Install")
                        .disabled(store.isInstalling)
                    }
                }
            }
        }

        private func install() {
            onInstall(.release(release))
        }
    }

    private extension XcodeRelease {
        var major: String {
            String(number.prefix { $0 != "." })
        }
    }
#endif
