import SwiftUI
import UIKit

/// Couleurs d'Apple Music en mode sombre : fond noir pur, accent rouge, textes système.
enum Theme {
    static let background = Color.black
    static let elevated = Color(hex: 0x1C1C1E)
    static let card = Color.white.opacity(0.07)
    static let placeholder = Color.white.opacity(0.07)
    static let separator = Color.white.opacity(0.09)

    static let text = Color.white
    static let secondary = Color.white.opacity(0.62)
    static let tertiary = Color.white.opacity(0.38)

    /// Accent d'Apple Music (rouge) et dégradé de « Titres favoris ».
    static let brand = Color(hex: 0xFA2D48)
    static let brandGradient = LinearGradient(colors: [Color(hex: 0xFF6B86), Color(hex: 0xFA2D48), Color(hex: 0xD0103A)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing)

    // Mouvement
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.8)
    static let bouncy = Animation.spring(response: 0.34, dampingFraction: 0.62)
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.86)
    static let hero = Animation.spring(response: 0.5, dampingFraction: 0.86)

    static let gutter: CGFloat = 20
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

extension Font {
    /// Grand titre d'écran (SF Pro, gras, serré).
    static let screenTitle = Font.system(size: 34, weight: .bold)
    static let sectionTitle = Font.system(size: 22, weight: .bold)
    static let cardTitle = Font.system(size: 15, weight: .semibold)
    static let caption2Bold = Font.system(size: 11, weight: .semibold)
    /// Marque « onde » (SF Rounded).
    static func brand(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .rounded) }
}

// MARK: - Matériaux

extension View {
    /// Verre translucide : Liquid Glass sur iOS 26+, sinon .ultraThinMaterial.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self.background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint { shape.fill(tint) }
                    shape.hairline(.white.opacity(0.08), lineWidth: 0.5)
                }
            }
        }
    }
}

private extension Shape {
    func hairline(_ color: Color, lineWidth: CGFloat) -> some View {
        self.stroke(color, lineWidth: lineWidth)
    }
}

// MARK: - Boutons

/// Appui : légère compression + atténuation, relâchement en ressort.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // Comme les tuiles d'Apple Music : léger enfoncement et assombrissement, retour sans rebond.
            .scaleEffect(configuration.isPressed ? max(scale, 0.97) : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.12) : .easeOut(duration: 0.3), value: configuration.isPressed)
    }
}

/// Grand bouton capsule (Lecture / Aléatoire).
struct CapsuleButton: View {
    var title: String
    var icon: String
    var prominent = false
    var tint: Color = Theme.brand
    var action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 15, weight: .bold))
                Text(title).font(.system(size: 16, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .foregroundStyle(prominent ? Color.black : tint)
            .background(prominent ? AnyShapeStyle(tint) : AnyShapeStyle(Color.white.opacity(0.09)),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
    }
}

extension View {
    /// Repère de défilement (à placer en haut du contenu) : réduit la barre du bas quand on descend.
    func tracksScroll() -> some View {
        self.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
            Router.shared.scrolled(to: y)
        }
    }
}

// MARK: - Fondu sous la barre d'état

extension View {
    /// Le contenu qui défile s'efface sous l'heure et la batterie.
    func topFade() -> some View {
        overlay(alignment: .top) {
            GeometryReader { g in
                LinearGradient(colors: [Theme.background, Theme.background.opacity(0.85), Theme.background.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: g.safeAreaInsets.top + 14)
                    .ignoresSafeArea(edges: .top)
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Titres de section

/// Titre de section façon Apple Music : titre en gras, suivi d'un chevron quand il mène quelque part.
struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil      // conservé pour compatibilité ; Apple Music n'affiche pas de sur-titre
    var action: (() -> Void)? = nil

    var body: some View {
        Group {
            if let action {
                Button {
                    action()
                } label: { label(chevron: true) }
                .buttonStyle(.plain)
            } else {
                label(chevron: false)
            }
        }
        .padding(.horizontal, Theme.gutter)
    }

    private func label(chevron: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
