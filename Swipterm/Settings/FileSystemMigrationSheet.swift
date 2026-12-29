import Perception
import SwiftUI

struct FileSystemMigrationSheet: View {
    let containerID: String?
    let dismissesStartupPrompt: Bool
    let onDismiss: () -> Void
    let onComplete: () -> Void

    @Environment(ContainerStore.self) private var store
    @Environment(ContainerSystem.self) private var system
    @State private var isMigrating = false
    @State private var progress: Double = 0
    @State private var alert: AlertState?
    @State private var hasFailed = false
    @State private var migrationTask: Task<Void, Never>?

    var body: some View {
        NavigationStackCompat {
            page(
                description: Text("Swipterm’s macOS containers now use a faster native file system. Migration may take a few minutes.")
            ) {
                EmptyView()
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        startMigration()
                    } label: {
                        Text("Migrate")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MigrationButtonStyle(primary: true))
                    Button {
                        if dismissesStartupPrompt {
                            store.dismissFileSystemMigrationPrompt()
                        }
                        onDismiss()
                    } label: {
                        Text("Not Now")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MigrationButtonStyle(primary: false))
                }
                .controlSize(.large)
                .frame(maxWidth: 480)
                .padding(.horizontal, 32)
                .padding(.vertical, 8)
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestinationCompat(isPresented: $isMigrating) {
                page(
                    description: Text("This may take a few minutes and can continue in the background.")
                ) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 320)
                }
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden(true)
                .interactiveDismissDisabled(true)
                .alert($alert)
                .onChangeCompat(of: alert == nil) { dismissed in
                    if dismissed, hasFailed {
                        hasFailed = false
                        isMigrating = false
                    }
                }
            }
        }
        .interactiveDismissDisabled(isMigrating)
    }

    private func page<Content: View>(
        description: Text,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let extra = content()
        return GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 56))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Migrate File System")
                        .font(.largeTitle.bold())
                    description
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 520)
                    extra
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    private func startMigration() {
        guard migrationTask == nil else { return }
        let targets: [Container] = if let containerID {
            store.containers.filter { $0.id == containerID && $0.metadata.macOSFileSystem == .fakefs }
        } else {
            store.containersNeedingMigration
        }
        guard !targets.isEmpty else {
            onComplete()
            return
        }
        progress = 0
        hasFailed = false
        isMigrating = true
        migrationTask = Task {
            do {
                try await system.migrateToAPFS(targets) { fraction in
                    progress = fraction
                }
                progress = 1
                migrationTask = nil
                onComplete()
            } catch {
                migrationTask = nil
                hasFailed = true
                alert = AlertState(
                    String(localized: "Couldn’t Migrate File System"),
                    errorMessage: error.diagnosticMessage
                )
            }
        }
    }
}

private struct MigrationButtonStyle: PrimitiveButtonStyle {
    let primary: Bool

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26, *) {
            if primary {
                Button(configuration).buttonStyle(.glassProminent)
            } else {
                Button(configuration).buttonStyle(.glass)
            }
        } else if primary {
            Button(configuration).buttonStyle(.borderedProminent)
        } else {
            Button(configuration).buttonStyle(.bordered)
        }
    }
}
