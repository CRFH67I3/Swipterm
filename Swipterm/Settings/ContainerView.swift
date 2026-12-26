import Perception
import SwiftUI
import SwiptermKit

struct ContainerView: View {
    let container: Container
    let dismissSettings: () -> Void

    @Environment(ContainerSystem.self) private var system
    @Environment(ContainerStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var dataSize: Result<Int64, any Error>?
    @State private var installedKernels: [String]?
    @State private var isConfirmingExport = false
    @State private var isConfirmingDelete = false
    @State private var exportTask: Task<Void, Never>?
    @State private var exportedArchiveURL: URL?
    @State private var isSavingArchive = false
    @State private var alert: AlertState?
    @State private var isPresentingExportAlert = false
    @State private var isPromptingRestart = false

    var body: some View {
        WithPerceptionTracking {
            let isActive = container.id == store.activeContainerID
            let occupancy = store.occupancy(of: container.id)
            Form {
                Section {
                    if ContainerPlatform.available.count > 1 {
                        LabeledContentCompat("Platform") {
                            Text(verbatim: container.metadata.platform.displayName)
                        }
                    }
                    if let distribution = container.metadata.linux?.distribution {
                        LabeledContentCompat("Distribution") {
                            Text(verbatim: distribution.displayName)
                        }
                    }
                    LabeledContentCompat("Data Size") {
                        switch dataSize {
                        case nil:
                            ProgressView()
                                .task { await loadDataSize() }
                        case let .success(size):
                            Text(size.formatted(.byteCount(style: .file)))
                        case .failure:
                            Button("Retry") { dataSize = nil }
                        }
                    }
                    switch occupancy {
                    case let .mounted(path, readOnly):
                        LabeledContentCompat("Status") {
                            if readOnly {
                                Text("Mounted Read-Only at \(Text(verbatim: path))")
                            } else {
                                Text("Mounted at \(Text(verbatim: path))")
                            }
                        }
                    case .entered:
                        LabeledContentCompat("Status") {
                            Text("In Use")
                        }
                    case .exporting, nil:
                        EmptyView()
                    }
                }
                if let linux = container.metadata.linux {
                    Section("Configuration") {
                        let selectedKernel = linux.effectiveKernel
                        Picker("Kernel", selection: Binding {
                            selectedKernel
                        } set: { kernel in
                            updateKernel(kernel)
                        }) {
                            Text(verbatim: "Swipterm").tag(ContainerKernel.swipterm)
                            Text("Container").tag(ContainerKernel.container)
                            if let installedKernels, !installedKernels.isEmpty {
                                Section {
                                    ForEach(installedKernels, id: \.self) { release in
                                        Text(verbatim: release).tag(ContainerKernel.release(release))
                                    }
                                }
                            }
                        }
                        .disabled(installedKernels == nil)
                    }
                }
                Section("Actions") {
                    if !isActive {
                        Button("Activate") {
                            dismissSettings()
                            system.activate(container)
                        }
                        .disabled(occupancy != nil)
                    }
                    Button("Export") {
                        isConfirmingExport = true
                    }
                    .disabled(occupancy != nil || (isActive && system.state == .booting))
                    Button("Delete", role: .destructive) {
                        isConfirmingDelete = true
                    }
                    .disabled(occupancy != nil)
                    .confirmationDialog("Delete Container?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            do {
                                try system.delete(container)
                                dismiss()
                            } catch {
                                alert = AlertState(String(localized: "Couldn’t Delete Container"), errorMessage: error.localizedDescription)
                            }
                        }
                    }
                }
            }
            .navigationTitle(Text(verbatim: container.metadata.name))
            .navigationBarTitleDisplayMode(.inline)
            .alert("Export Container?", isPresented: $isConfirmingExport) {
                Button("Export") {
                    export()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if isActive, system.state == .running {
                    Text("Exporting takes a long time. The container shuts down during the export and restarts afterward.")
                } else {
                    Text("Exporting takes a long time.")
                }
            }
            .background {
                ExportProgressAlert(containerName: container.metadata.name, progress: store.exportProgress[container.id]) {
                    exportTask?.cancel()
                } onDismiss: {
                    isPresentingExportAlert = false
                    isSavingArchive = exportedArchiveURL != nil
                }
            }
            .onChangeCompat(of: store.exportProgress[container.id] != nil) { active in
                if active {
                    isPresentingExportAlert = true
                }
            }
            .interactiveDismissDisabled(store.exportProgress[container.id] != nil || isPresentingExportAlert)
            .fileMoverCompat(isPresented: $isSavingArchive, file: exportedArchiveURL) { result in
                if case let .failure(error) = result {
                    try! FileManager.default.removeItem(at: exportedArchiveURL!)
                    alert = AlertState(String(localized: "Couldn’t Export Container"), errorMessage: error.localizedDescription)
                }
            } onCancellation: {
                try! FileManager.default.removeItem(at: exportedArchiveURL!)
            }
            .restartRequiredAlert(isPresented: $isPromptingRestart) {
                dismissSettings()
                system.restart()
            }
            .alert(isPresentingExportAlert || isSavingArchive ? .constant(nil) : $alert)
            .task {
                guard var linux = container.metadata.linux else { return }
                let kernels = await Task.detached(priority: .utility) {
                    (try? LinuxRootImage.installedKernels(at: ContainerStore.rootURL(for: container.id, platform: .linux))) ?? []
                }.value
                installedKernels = kernels
                let kernel = linux.effectiveKernel.resolved(in: kernels)
                if kernel != linux.effectiveKernel {
                    linux.kernel = kernel
                    var updated = container
                    updated.metadata.configuration = .linux(linux)
                    store.update(updated)
                }
            }
        }
    }

    private func loadDataSize() async {
        let result = await Task.detached(priority: .utility) {
            Result { try ContainerStore.dataSize(of: container) }
        }.value
        guard !Task.isCancelled else { return }
        dataSize = result
        if case let .failure(error) = result {
            alert = AlertState(String(localized: "Data Size"), errorMessage: error.localizedDescription)
        }
    }

    private func updateKernel(_ kernel: ContainerKernel) {
        guard let installedKernels, var linux = container.metadata.linux else { return }
        guard kernel.isInstalled(in: installedKernels) else {
            alert = AlertState(
                title: String(localized: "Missing Kernel in Container"),
                message: String(localized: "No Linux kernel is installed in this container. Install one and try again.")
            )
            return
        }
        linux.kernel = kernel
        var container = container
        container.metadata.configuration = .linux(linux)
        store.update(container)
        if container.id == store.activeContainerID, system.state == .running {
            isPromptingRestart = true
        }
    }

    private func export() {
        exportedArchiveURL = nil
        exportTask = Task {
            do {
                exportedArchiveURL = try await system.export(container)
            } catch is CancellationError {
            } catch {
                alert = AlertState(String(localized: "Couldn’t Export Container"), errorMessage: error.localizedDescription)
            }
        }
    }
}

private struct ExportProgressAlert: UIViewControllerRepresentable {
    let containerName: String
    let progress: Double?
    let onCancel: () -> Void
    let onDismiss: () -> Void

    final class Presenter: UIViewController {
        var alert: ProgressAlert?
        var didPresent = false
        var isPresenting = false
        var pendingDismiss = false
        var onDismiss: () -> Void = {}

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentAlertIfNeeded()
        }

        func presentAlertIfNeeded() {
            guard let alert, !didPresent, !isPresenting, !pendingDismiss else {
                return
            }
            var host: UIViewController = self
            while let parent = host.parent {
                host = parent
            }
            guard host.viewIfLoaded?.window != nil else {
                return
            }
            if let presented = host.presentedViewController {
                presented.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.presentAlertIfNeeded()
                }
                return
            }
            didPresent = true
            isPresenting = true
            host.present(alert.controller, animated: true) { [weak self] in
                guard let self else { return }
                isPresenting = false
                if pendingDismiss {
                    finishDismiss()
                }
            }
        }

        func dismissAlert() {
            guard alert != nil else { return }
            if isPresenting {
                pendingDismiss = true
                return
            }
            finishDismiss()
        }

        private func finishDismiss() {
            pendingDismiss = false
            didPresent = false
            guard let alert else { return }
            self.alert = nil
            if alert.controller.presentingViewController != nil {
                alert.controller.dismiss(animated: true, completion: onDismiss)
            } else {
                onDismiss()
            }
        }
    }

    func makeUIViewController(context _: Context) -> Presenter {
        Presenter()
    }

    func updateUIViewController(_ presenter: Presenter, context _: Context) {
        presenter.onDismiss = onDismiss
        guard let progress else {
            presenter.dismissAlert()
            return
        }
        if let alert = presenter.alert {
            alert.update(progress)
        } else {
            let alert = ProgressAlert(title: String(localized: "Exporting \(containerName)…"), onCancel: onCancel)
            alert.update(progress)
            presenter.alert = alert
            presenter.didPresent = false
            presenter.pendingDismiss = false
        }
        presenter.presentAlertIfNeeded()
    }
}
