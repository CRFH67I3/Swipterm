import Perception
import SwiftUI

struct ManageShortcutsView: View {
    let services: AppServices

    @State private var suggestions: [TerminalShortcut]?
    @State private var editing: TerminalShortcut?
    @State private var alert: AlertState?

    var body: some View {
        WithPerceptionTracking {
            let commands = Set(services.settings.shortcuts.map(\.command))
            let visibleSuggestions = (suggestions ?? []).filter { !commands.contains($0.command) }
            List {
                if !services.settings.shortcuts.isEmpty {
                    Section("Shortcuts") {
                        ForEach(services.settings.shortcuts) { shortcut in
                            row(shortcut)
                        }
                        .onDelete { services.settings.shortcuts.remove(atOffsets: $0) }
                    }
                }
                if !visibleSuggestions.isEmpty {
                    Section("Suggested") {
                        ForEach(visibleSuggestions) { shortcut in
                            row(shortcut)
                        }
                    }
                }
            }
            .overlay {
                if suggestions != nil, services.settings.shortcuts.isEmpty, visibleSuggestions.isEmpty {
                    ContentUnavailableViewCompat(title: "No Shortcuts", systemImage: "terminal")
                }
            }
            .navigationTitle("Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editing = TerminalShortcut()
                    } label: {
                        Label("New Shortcut", systemImage: "plus")
                    }
                }
            }
            .sheet(item: $editing) { shortcut in
                WithPerceptionTracking {
                    NavigationStackCompat {
                        ShortcutEditorView(
                            shortcut: shortcut,
                            isNew: !services.settings.shortcuts.contains { $0.id == shortcut.id }
                        ) { saved in
                            if let index = services.settings.shortcuts.firstIndex(where: { $0.id == saved.id }) {
                                services.settings.shortcuts[index] = saved
                            } else {
                                services.settings.shortcuts.append(saved)
                            }
                            return services.settings.shortcuts.contains(saved)
                        }
                    }
                }
            }
            .alert($alert)
            .task { await loadSuggestions() }
        }
    }

    private func loadSuggestions() async {
        do {
            guard let container = services.containers.activeContainer else { throw ContainerError.noMachine }
            suggestions = try await TerminalShortcut.suggestions(
                fileSystem: services.system.guestFileSystem,
                user: container.metadata.defaultUser
            )
        } catch {
            guard !Task.isCancelled else { return }
            alert = AlertState(String(localized: "Couldn’t Load Suggestions"), errorMessage: error.diagnosticMessage, actions: [
                .init(label: String(localized: "Retry"), role: nil) {
                    Task { await loadSuggestions() }
                },
            ])
        }
    }

    private func row(_ shortcut: TerminalShortcut) -> some View {
        let directory = shortcut.directory.trimmingCharacters(in: .whitespaces)
        let command = shortcut.command
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "; ")
        return Button {
            editing = shortcut
        } label: {
            HStack(spacing: 12) {
                Image(systemName: shortcut.symbolName)
                    .font(.body)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: shortcut.name)
                        .foregroundStyle(.primary)
                    if !directory.isEmpty || !command.isEmpty {
                        HStack(spacing: 6) {
                            if !directory.isEmpty {
                                codeChip(directory)
                            }
                            if !directory.isEmpty, !command.isEmpty {
                                Text(verbatim: "·")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            if !command.isEmpty {
                                codeChip(command)
                            }
                        }
                    }
                }
            }
        }
        .tint(.primary)
    }

    private func codeChip(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

private struct ShortcutEditorView: View {
    @State var shortcut: TerminalShortcut
    let isNew: Bool
    let onSave: (TerminalShortcut) -> Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $shortcut.name)
            }
            Section("Icon") {
                NavigationLink {
                    SymbolPickerView(selection: $shortcut.symbolName)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: shortcut.symbolName)
                            .frame(width: 28)
                        Text(verbatim: shortcut.symbolName)
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Directory") {
                TextField("Directory", text: $shortcut.directory, prompt: Text(verbatim: "~"))
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
            }
            Section("Command") {
                CodeEditor(text: $shortcut.command, textStyle: .body)
                    .frame(minHeight: 120)
            }
        }
        .navigationTitle(isNew ? "New Shortcut" : "Edit Shortcut")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Add" : "Save") {
                    if onSave(shortcut) {
                        dismiss()
                    }
                }
                .disabled(shortcut.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
