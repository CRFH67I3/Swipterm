import SwiftUI
import UniformTypeIdentifiers

struct EditGhosttyConfigView: View {
    private let scheme: ThemePickerView.Scheme
    private let configuration: ReferenceWritableKeyPath<AppSettings, String>
    private let settings: AppSettings

    @State private var content: String
    @State private var showFileImporter = false
    @State private var alert: AlertState?

    init(scheme: ThemePickerView.Scheme, settings: AppSettings) {
        self.scheme = scheme
        self.settings = settings
        configuration = scheme == .dark ? \.darkConfig : \.lightConfig
        _content = State(initialValue: settings[keyPath: configuration])
    }

    var body: some View {
        CodeEditor(text: $content, textStyle: .caption2)
            .task(id: content) {
                try? await Task.sleep(seconds: 0.3)
                guard !Task.isCancelled else { return }
                settings[keyPath: configuration] = content
            }
            .navigationTitle(scheme == .dark ? "Dark Custom Configuration" : "Light Custom Configuration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Import from File", systemImage: "doc.badge.plus")
                    }
                } label: {
                    Label("More", systemImage: "line.3.horizontal.circle")
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
                do {
                    let url = try result.get()
                    content = try url.withSecurityScopedAccess {
                        try String(contentsOf: url, encoding: .utf8)
                    }
                } catch {
                    alert = AlertState(String(localized: "Couldn’t Import Configuration"), errorMessage: error.diagnosticMessage)
                }
            }
            .alert($alert)
            .onDisappear {
                settings[keyPath: configuration] = content
            }
    }
}
