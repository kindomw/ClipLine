import SwiftUI

struct LiquidGlassIconView: View {
    let symbol: String
    let title: String
    var tint: Color = .accentColor
    var diameter: CGFloat = 28
    var selected = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false


    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: diameter < 26 ? 10 : 12, weight: .semibold))
                .foregroundStyle(selected ? tint : .primary)
                .frame(width: diameter, height: diameter)
                .background {
                    Circle().fill(reduceTransparency ? Color(white: 0.19) : .white.opacity(0.06))
                    if selected {
                        Circle().fill(RadialGradient(colors: [tint.opacity(0.18), .clear],
                                                     center: .topLeading, startRadius: 0, endRadius: diameter))
                    }
                }
                .overlay {
                    Circle().strokeBorder(
                        LinearGradient(colors: [.white.opacity(selected || hovering ? 0.48 : 0.16),
                                                tint.opacity(selected ? 0.26 : 0.06), .white.opacity(0.06)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.7)
                }
                .shadow(color: selected ? tint.opacity(0.13) : .clear, radius: 3)
                .contentShape(Circle())
                .rotation3DEffect(.degrees(hovering && !reduceMotion ? 8 : 0), axis: (x: 1, y: -1, z: 0))
                .scaleEffect(hovering && !reduceMotion ? 1.05 : 1)
                .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.75), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
