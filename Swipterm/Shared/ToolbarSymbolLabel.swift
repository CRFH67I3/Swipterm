import SwiftUI

struct ToolbarSymbolLabel: View {
    static let usesSystemStyle: Bool = if #available(iOS 26.0, *) {
        true
    } else {
        false
    }

    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        if Self.usesSystemStyle {
            Label(title, systemImage: symbol)
        } else {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .imageScale(.large)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .accessibilityLabel(title)
        }
    }
}

extension View {
    /// Toolbar items are tinted with the accent color before iOS 26, which overrides the label's own foreground style.
    @ViewBuilder
    func toolbarSymbolTint() -> some View {
        if ToolbarSymbolLabel.usesSystemStyle {
            self
        } else {
            tint(.primary)
        }
    }
}
