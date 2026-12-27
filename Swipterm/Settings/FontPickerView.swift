import Perception
import SwiftUI
import UniformTypeIdentifiers

struct FontPickerView: View {
    @Binding var selection: String

    @Environment(ImportedFontStore.self) private var fontStore
    @State private var families: [String] = []
    @State private var searchText = ""
    @State private var showFileImporter = false
    @State private var alert: AlertState?
    @State private var editMode: EditMode = .inactive
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            List {
                if searchText.isEmpty {
                    Section {
                        familyRow(name: "", label: Text("Follow Theme"))
                    }
                    if hasImportedFonts {
                        Section("Imported") {
                            ForEach(fontStore.fonts) { font in
                                familyRow(name: font.familyName, label: Text(font.familyName))
                            }
                            .onDelete { offsets in
                                let targets = offsets.map { fontStore.fonts[$0].fileURL }
                                Task { await deleteImported(targets) }
                            }
                            ForEach(fontStore.unavailable) { failure in
                                Button {
                                    alert = AlertState(String(localized: "Couldn’t Load Font"), errorMessage: failure.diagnosticMessage, actions: [
                                        .init(label: String(localized: "Delete"), role: .destructive) {
                                            Task { await deleteImported([failure.fileURL]) }
                                        },
                                    ])
                                } label: {
                                    Label(failure.fileURL.lastPathComponent, systemImage: "exclamationmark.triangle")
                                }
                            }
                            .onDelete { offsets in
                                let targets = offsets.map { fontStore.unavailable[$0].fileURL }
                                Task { await deleteImported(targets) }
                            }
                        }
                    }
                    ForEach(grouped, id: \.letter) { letter, families in
                        Section(letter) {
                            ForEach(families, id: \.self) { family in
                                familyRow(name: family, label: Text(family))
                            }
                        }
                    }
                } else {
                    Section("Fonts") {
                        ForEach(filteredFamilies, id: \.self) { family in
                            familyRow(name: family, label: Text(family))
                        }
                    }
                }
            }
            .searchable(text: $searchText)
            .navigationTitle("Font")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, $editMode)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Import from File", systemImage: "doc.badge.plus")
                        }
                        if hasImportedFonts {
                            Button {
                                withAnimation {
                                    editMode = editMode.isEditing ? .inactive : .active
                                }
                            } label: {
                                Label(editMode.isEditing ? "Done" : "Manage Imported Fonts", systemImage: "slider.horizontal.3")
                            }
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
            .alert($alert)
            .task { await loadFonts() }
            .onChangeCompat(of: fontStore.fonts, initial: true) { _ in
                families = HostCommands.monospaceFontFamilies()
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.font], allowsMultipleSelection: true) { result in
                Task {
                    do {
                        for url in try result.get() {
                            try await fontStore.importFile(from: url)
                        }
                    } catch {
                        alert = AlertState(String(localized: "Couldn’t Update Fonts"), errorMessage: error.diagnosticMessage)
                    }
                }
            }
        }
    }

    private var hasImportedFonts: Bool {
        !fontStore.fonts.isEmpty || !fontStore.unavailable.isEmpty
    }

    private func loadFonts() async {
        do {
            try await fontStore.bootstrap()
        } catch {
            guard !Task.isCancelled else { return }
            alert = AlertState(String(localized: "Couldn’t Update Fonts"), errorMessage: error.diagnosticMessage, actions: [
                .init(label: String(localized: "Retry"), role: nil) {
                    Task { await loadFonts() }
                },
            ])
        }
    }

    private func familyRow(name: String, label: Text) -> some View {
        Button {
            selection = name
            if selection == name {
                dismiss()
            }
        } label: {
            HStack {
                label
                    .font(name.isEmpty ? .body : .custom(name, size: 17))
                    .foregroundStyle(.primary)
                Spacer()
                if selection == name {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var filteredFamilies: [String] {
        var seen = Set<String>()
        return (fontStore.fonts.map(\.familyName) + families)
            .filter { seen.insert($0).inserted && $0.localizedCaseInsensitiveContains(searchText) }
    }

    private var grouped: [(letter: String, families: [String])] {
        let imported = Set(fontStore.fonts.map(\.familyName))
        return Dictionary(grouping: families.filter { !imported.contains($0) }) { family in
            let first = family.prefix(1).uppercased()
            return first.first?.isLetter == true ? first : "#"
        }
        .sorted { $0.key < $1.key }
        .map { (letter: $0.key, families: $0.value) }
    }

    private func deleteImported(_ targets: [URL]) async {
        for url in targets {
            do {
                try await fontStore.delete(url)
            } catch {
                alert = AlertState(String(localized: "Couldn’t Update Fonts"), errorMessage: error.diagnosticMessage)
                return
            }
        }
        if !hasImportedFonts, editMode.isEditing {
            withAnimation { editMode = .inactive }
        }
    }
}
