import SwiftUI

extension View {
    /// A sheet as tall as what's in it; where the display is shorter (iPhone SE, large text), it scrolls instead of
    /// running off the edges.
    func fittedSheet(height: Binding<CGFloat>) -> some View {
        let content = onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height.wrappedValue = $0 }
        return ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
        .presentationDetents([.height(height.wrappedValue)])
    }
}
