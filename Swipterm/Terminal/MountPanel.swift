import Perception
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MountPanel: View {
    private enum Route: Hashable {
        case new
        case edit(HostMountStore.Entry)
    }

    @Environment(HostMountStore.self) private var hostMounts
    @State private var path: [Route] = []

    var body: some View {
        WithPerceptionTracking {
            let entries = hostMounts.entries
            NavigationStackCompat(path: $path) {
                Form {
                    if entries.isEmpty {
                        Button("New Mount") {
                            path.append(.new)
                        }
                    } else {
                        ForEach(entries) { entry in
                            NavigationLinkCompat(value: Route.edit(entry), path: $path) {
                                HostMountRow(entry: entry)
                            }
                        }
                    }
                }
                .navigationTitle("Mounts")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarItemCompat(isPresent: !entries.isEmpty, placement: .navigationBarTrailing) {
                    Button {
                        path.append(.new)
                    } label: {
                        Label("New Mount", systemImage: "plus")
                    }
                }
                .navigationDestinationCompat(for: Route.self, path: $path) { route in
                    switch route {
                    case .new:
                        HostMountEditorView(existing: nil)
                    case let .edit(entry):
                        HostMountEditorView(existing: entry)
                    }
                }
            }
            .frame(idealWidth: 320, idealHeight: 420)
        }
    }
}

private struct HostMountRow: View {
    let entry: HostMountStore.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(verbatim: entry.mount.guestPath)
                    .font(.body.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                if entry.mount.isReadOnly {
                    Text("Read-Only")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if !entry.isSaved {
                    Text("Temporary")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            Text(verbatim: entry.mount.displayHost)
                .font(HostMount.allowsArbitraryPaths ? .footnote.monospaced() : .footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let failure = entry.failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }
}

private struct HostMountEditorView: View {
    private enum Field {
        case hostPath
        case guestPath
    }

    private struct PickedFolder: Equatable {
        let path: String
        let displayName: String
        let bookmark: Data?
    }

    private let original: HostMount?

    @Environment(HostMountStore.self) private var hostMounts
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?
    @State private var hostPath: String
    @State private var pickedFolder: PickedFolder?
    @State private var guestPath: String
    @State private var isReadOnly: Bool
    @State private var isChoosingFolder = false
    @State private var isBusy = false
    @State private var alert: AlertState?

    init(existing: HostMountStore.Entry?) {
        original = existing?.mount
        if let existing {
            _hostPath = State(initialValue: existing.mount.hostPath)
            _pickedFolder = State(initialValue: PickedFolder(
                path: existing.mount.hostPath,
                displayName: existing.mount.displayHost,
                bookmark: existing.mount.bookmark
            ))
            _guestPath = State(initialValue: existing.mount.guestPath)
            _isReadOnly = State(initialValue: existing.mount.isReadOnly)
        } else {
            _hostPath = State(initialValue: "")
            _pickedFolder = State(initialValue: nil)
            _guestPath = State(initialValue: "")
            _isReadOnly = State(initialValue: false)
        }
    }

    private var defaultGuestPath: String {
        let path = HostMount.allowsArbitraryPaths ? hostPath : (pickedFolder?.path ?? "")
        return HostMount.defaultGuestPath(forHostPath: path, displayName: pickedFolder?.displayName)
    }

    private var canSave: Bool {
        if let original {
            return original.hostPath != hostPath || original.guestPath != guestPath
                || original.isReadOnly != isReadOnly || original.bookmark != pickedFolder?.bookmark
        }
        if HostMount.allowsArbitraryPaths {
            return HostMount.normalizedHostPath(hostPath) != nil
        }
        return pickedFolder != nil
    }

    var body: some View {
        WithPerceptionTracking {
            let liveFailure = original.flatMap { current in
                hostMounts.entries.first { $0.mount.guestPath == current.guestPath }?.failure
            }
            Form {
                Section {
                    if HostMount.allowsArbitraryPaths {
                        LabeledContentCompat("Directory") {
                            HStack(spacing: 8) {
                                TextField("Directory", text: $hostPath, prompt: Text(verbatim: "/var/mobile/Documents"))
                                    .font(.body.monospaced())
                                    .foregroundStyle(.primary)
                                    .focused($focusedField, equals: .hostPath)
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .textInputAutocapitalization(.never)
                                    .disableAutocorrection(true)
                                    .submitLabel(.done)
                                    .onChangeCompat(of: hostPath) { newValue in
                                        if pickedFolder?.path != newValue {
                                            pickedFolder = nil
                                        }
                                    }
                                Button {
                                    focusedField = nil
                                    isChoosingFolder = true
                                } label: {
                                    Image(systemName: "folder")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(Text("Choose Folder…"))
                            }
                        }
                    } else {
                        Button {
                            focusedField = nil
                            isChoosingFolder = true
                        } label: {
                            LabeledContentCompat("Directory") {
                                if let pickedFolder {
                                    Text(verbatim: pickedFolder.displayName)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                } else {
                                    Text("Choose Folder…")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }

                    LabeledContentCompat("Mount Point") {
                        TextField("Mount Point", text: $guestPath, prompt: Text(verbatim: defaultGuestPath))
                            .font(.body.monospaced())
                            .foregroundStyle(.primary)
                            .focused($focusedField, equals: .guestPath)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .submitLabel(.done)
                    }

                    Toggle("Read-Only", isOn: $isReadOnly)
                } footer: {
                    if let liveFailure {
                        Text(liveFailure)
                            .foregroundStyle(.red)
                    }
                }

                if original != nil {
                    Section {
                        Button("Delete", role: .destructive) {
                            deleteMount()
                        }
                    }
                }
            }
            .disabled(isBusy)
            .scrollDismissesKeyboardInteractivelyCompat()
            .navigationTitle(original.map { Text(verbatim: $0.guestPath) } ?? Text("New Mount"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .interactiveDismissDisabled(isBusy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(original == nil ? "Add" : "Save") {
                        saveMount()
                    }
                    .disabled(isBusy || !canSave)
                }
            }
            .background {
                FolderPicker(isPresented: $isChoosingFolder) { url in
                    do {
                        let folder = try url.withSecurityScopedAccess {
                            let bookmark = try url.bookmarkData(
                                options: .minimalBookmark,
                                includingResourceValuesForKeys: nil,
                                relativeTo: nil
                            )
                            let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
                            return PickedFolder(
                                path: url.path,
                                displayName: name.isEmpty ? url.lastPathComponent : name,
                                bookmark: bookmark
                            )
                        }
                        if let original, guestPath == defaultGuestPath {
                            let candidate = HostMount.defaultGuestPath(
                                forHostPath: folder.path,
                                displayName: folder.displayName
                            )
                            let occupied = hostMounts.entries.contains {
                                $0.mount.guestPath == candidate && $0.mount.guestPath != original.guestPath
                            }
                            if !occupied {
                                guestPath = candidate
                            }
                        }
                        pickedFolder = folder
                        hostPath = folder.path
                    } catch {
                        alert = AlertState(
                            String(localized: "Couldn’t Access Folder"),
                            errorMessage: error.localizedDescription
                        )
                    }
                }
            }
            .alert($alert)
        }
    }

    private func buildMount() throws -> HostMount {
        let normalizedHost: String
        let displayName: String?
        let bookmark: Data?

        if let pickedFolder, !HostMount.allowsArbitraryPaths || pickedFolder.path == hostPath {
            normalizedHost = pickedFolder.path
            displayName = pickedFolder.displayName
            bookmark = pickedFolder.bookmark
        } else if HostMount.allowsArbitraryPaths, let normalized = HostMount.normalizedHostPath(hostPath) {
            normalizedHost = normalized
            displayName = nil
            bookmark = nil
        } else {
            throw HostMountError.invalidHostPath(hostPath)
        }

        let rawGuest = guestPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedGuest: String
        if rawGuest.isEmpty {
            resolvedGuest = HostMount.defaultGuestPath(forHostPath: normalizedHost, displayName: displayName)
        } else if let normalized = HostMount.normalizedGuestPath(rawGuest) {
            resolvedGuest = normalized
        } else {
            throw HostMountError.invalidGuestPath(rawGuest)
        }

        return HostMount(
            hostPath: normalizedHost,
            guestPath: resolvedGuest,
            isReadOnly: isReadOnly,
            displayName: displayName,
            bookmark: bookmark
        )
    }

    private func saveMount() {
        focusedField = nil
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let item = try buildMount()
                if let original {
                    try await hostMounts.update(from: original.guestPath, to: item)
                } else {
                    try await hostMounts.mount(item, persist: true)
                }
                dismiss()
            } catch {
                alert = AlertState(
                    String(localized: "Couldn’t Mount Directory"),
                    errorMessage: HostMountStore.describe(error)
                )
            }
        }
    }

    private func deleteMount() {
        guard let current = original else { return }
        focusedField = nil
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                try await hostMounts.unmount(
                    guestPath: current.guestPath,
                    removeSaved: true
                )
                dismiss()
            } catch {
                alert = AlertState(
                    String(localized: "Couldn’t Unmount Directory"),
                    errorMessage: HostMountStore.describe(error)
                )
            }
        }
    }
}

private struct FolderPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onPick: (URL) -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var onPick: (URL) -> Void
        var onDismiss: () -> Void
        weak var presenter: Presenter?
        weak var picker: UIDocumentPickerViewController?

        init(onPick: @escaping (URL) -> Void, onDismiss: @escaping () -> Void) {
            self.onPick = onPick
            self.onDismiss = onDismiss
        }

        private func finish() {
            presenter?.wantsPresentation = false
            picker = nil
            onDismiss()
        }

        func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let url = urls.first
            finish()
            if let url {
                onPick(url)
            }
        }

        func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
            finish()
        }

        func presentationControllerDidDismiss(_: UIPresentationController) {
            finish()
        }
    }

    final class Presenter: UIViewController {
        var wantsPresentation = false
        var coordinator: Coordinator?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentIfNeeded()
        }

        func presentIfNeeded() {
            guard wantsPresentation, let coordinator, coordinator.picker == nil, viewIfLoaded?.window != nil else {
                return
            }
            var host: UIViewController = self
            while let parent = host.parent {
                host = parent
            }
            if let presented = host.presentedViewController {
                presented.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.presentIfNeeded()
                }
                return
            }
            host.view.endEditing(true)
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            picker.delegate = coordinator
            picker.presentationController?.delegate = coordinator
            coordinator.picker = picker
            host.present(picker, animated: true)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onPick: onPick,
            onDismiss: {
                if isPresented {
                    isPresented = false
                }
            }
        )
    }

    func makeUIViewController(context: Context) -> Presenter {
        let presenter = Presenter()
        presenter.coordinator = context.coordinator
        context.coordinator.presenter = presenter
        return presenter
    }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onDismiss = {
            if isPresented {
                isPresented = false
            }
        }
        context.coordinator.presenter = presenter
        presenter.coordinator = context.coordinator
        presenter.wantsPresentation = isPresented
        if isPresented {
            presenter.presentIfNeeded()
        }
    }
}
