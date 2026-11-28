import CoreText
import MapKit
import UIKit
import SwiftUI

enum AppDesign {
    static let panelRadius: CGFloat = 36
    /// Liquid Glass existe desde iOS 26; antes se usan materiales y colores sólidos.
    static var hasLiquidGlass: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }
    static let panelOverlap: CGFloat = 32
    static let dockSelection = Color(white: 81 / 255)
    static let city = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 32.5304, longitude: -117.0250),
        span: MKCoordinateSpan(latitudeDelta: 0.032, longitudeDelta: 0.037)
    )
    /// Fondo de selección lila: claro sobre blanco, profundo sobre negro.
    static let selectionFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 58 / 255, green: 52 / 255, blue: 92 / 255, alpha: 1)
            : UIColor(red: 228 / 255, green: 223 / 255, blue: 1, alpha: 1)
    })

    @MainActor static func panelSurface(_ edge: MapPanelEdge = .shallow) -> some View {
        MapPanelShape(edge: edge)
            .fill(Color(uiColor: .systemBackground))
            .shadow(color: .black.opacity(0.16), radius: 7, x: 0, y: -2)
    }

    /// Panel flotante sobre el mapa, en vidrio como la hoja de Apple Maps.
    @MainActor static func glassPanel(_ edge: MapPanelEdge = .shallow) -> some View {
        // En modo oscuro un velo neutro sobre el vidrio evita que el panel tome el azul del mar.
        panelVeil.clipShape(MapPanelShape(edge: edge))
            .appGlass(in: MapPanelShape(edge: edge), glassTint: panelTint)
            .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: -2)
    }

    /// En modo oscuro el vidrio recoge el azul del mar del mapa; se vela un poco más para que el panel se vea neutro.
    static let panelTint = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor.systemBackground.withAlphaComponent(0.95)
                                           : UIColor.systemBackground.withAlphaComponent(0.88)
    })

    static let panelVeil = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.07, alpha: 0.62) : .clear
    })

    static func routeCamera(_ points: [GeoPoint], padding: Double = 1.3, minimumSpan: Double = 0.0025) -> MapCameraPosition? {
        let valid = points.filter { (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude) }
        guard let minLat = valid.map(\.latitude).min(), let maxLat = valid.map(\.latitude).max(),
              let minLon = valid.map(\.longitude).min(), let maxLon = valid.map(\.longitude).max() else { return nil }
        return .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(minimumSpan, (maxLat - minLat) * padding),
                                   longitudeDelta: max(minimumSpan, (maxLon - minLon) * padding))
        ))
    }

    static let navigationMotion = Animation.easeInOut(duration: 0.20)
    static let selectionMotion = Animation.easeOut(duration: 0.16)
    static let header = Color(red: 23 / 255, green: 25 / 255, blue: 30 / 255)
    static let primary = Color(red: 0, green: 80 / 255, blue: 208 / 255)
    static let accent = Color(red: 184 / 255, green: 170 / 255, blue: 1)
    /// Azul de marca para texto, iconos y controles: se aclara en modo oscuro para conservar el contraste.
    static let primaryInk = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.65, green: 0.81, blue: 1, alpha: 1)
            : UIColor(red: 0, green: 80 / 255, blue: 208 / 255, alpha: 1)
    })
    static let dock = Color(red: 38 / 255, green: 38 / 255, blue: 38 / 255)
    static let routeInk = Color(red: 43 / 255, green: 24 / 255, blue: 202 / 255)
    static let routeOutline = StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round)
    static let routeStroke = StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
    static let fieldError = Color(red: 197 / 255, green: 26 / 255, blue: 26 / 255)
    static let focus = Color(red: 5 / 255, green: 149 / 255, blue: 240 / 255)
    static let danger = Color(red: 215 / 255, green: 0, blue: 21 / 255)
    /// Texto secundario con contraste suficiente sobre blanco, tarjetas y vidrio (WCAG AA).
    static let secondaryInk = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.74, alpha: 1) : UIColor(white: 0.36, alpha: 1)
    })

    static var title: Font { type(17, relativeTo: .headline, weight: .semibold) }
    static var subtitle: Font { type(14, relativeTo: .subheadline, weight: .semibold) }
    static var body: Font { type(14, relativeTo: .body, weight: .light) }
    static var note: Font { type(12, relativeTo: .footnote, weight: .lightItalic) }
    /// Texto explicativo de estados vacíos e indicaciones: peso regular para leerse sobre vidrio.
    static var explanation: Font { type(15, relativeTo: .subheadline, weight: .regular) }

    enum Face: String, CaseIterable {
        case light = "Light"
        case regular = "Regular"
        case medium = "Medium"
        case semibold = "SemiBold"
        case lightItalic = "LightItalic"

        var systemWeight: Font.Weight {
            switch self {
            case .light, .lightItalic: return .light
            case .regular: return .regular
            case .medium: return .medium
            case .semibold: return .semibold
            }
        }
    }

    private static let interNames: [Face: String] = {
        var names: [Face: String] = [:]
        for face in Face.allCases {
            let resource = "Inter-" + face.rawValue
            guard let url = Bundle.main.url(forResource: resource, withExtension: "ttf", subdirectory: "Typography")
                    ?? Bundle.main.url(forResource: resource, withExtension: "ttf"),
                  let provider = CGDataProvider(url: url as CFURL),
                  let font = CGFont(provider),
                  let name = font.postScriptName else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            names[face] = name as String
        }
        return names
    }()

    static func type(_ size: CGFloat, relativeTo style: Font.TextStyle, weight: Face = .regular) -> Font {
        if let name = interNames[weight] {
            return .custom(name, size: size, relativeTo: style)
        }
        let fallback = Font.system(style, design: .default).weight(weight.systemWeight)
        return weight == .lightItalic ? fallback.italic() : fallback
    }
}

enum MapPanelEdge: Equatable {
    case shallow, deep

    var depth: CGFloat { self == .deep ? 42 : 16 }
    var width: CGFloat { self == .deep ? 68 : 52 }
}

private struct MapPanelShape: Shape {
    let edge: MapPanelEdge

    func path(in rect: CGRect) -> Path {
        let width = min(rect.width / 2, edge.width)
        let depth = min(rect.height, edge.depth)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + depth))
            path.addQuadCurve(to: CGPoint(x: rect.minX + width, y: rect.minY),
                              control: CGPoint(x: rect.minX + 5, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - width, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + depth),
                              control: CGPoint(x: rect.maxX - 5, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// Logotipo BusBus (símbolo + nombre) en vectores; se tiñe con el estilo de primer plano.
struct AppBrandTitle: View {
    var height: CGFloat = 20
    var color: Color = .white
    @ScaledMetric(relativeTo: .headline) private var scale: CGFloat = 1

    var body: some View {
        let size = height * min(scale, 1.35)
        HStack(spacing: size * 0.3) {
            Image("brand-mark").resizable().scaledToFit().frame(height: size * 1.25)
            Image("brand-wordmark").resizable().scaledToFit().frame(height: size)
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("BusBus")
        .accessibilityAddTraits(.isHeader)
    }
}

struct AppPanelHeading<Trailing: View>: View {
    let title: String
    var backLabel: String = "Regresar"
    var backIdentifier: String?
    var back: (() -> Void)?
    var centered = true
    var sideWidth: CGFloat = 48
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Text(title)
            .font(AppDesign.type(21, relativeTo: .title2, weight: .semibold).bold())
            .multilineTextAlignment(centered ? .center : .leading)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .padding(.leading, sideWidth)
            .padding(.trailing, centered ? sideWidth : 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: centered ? .center : .leading)
            .contentTransition(.opacity)
            .accessibilityAddTraits(.isHeader)
            .overlay(alignment: .leading) {
                if let back {
                    Button(action: back) {
                        Image(systemName: "arrow.left")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(backLabel)
                    .accessibilityIdentifier(backIdentifier ?? backLabel)
                }
            }
            .overlay(alignment: .trailing, content: trailing)
            .foregroundStyle(.primary)
    }
}

/// Cuenta los toques sobre la pestaña ya activa; las pantallas vuelven a su raíz al cambiar.
private struct TabResetKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var tabReset: Int {
        get { self[TabResetKey.self] }
        set { self[TabResetKey.self] = newValue }
    }
}

/// Pestañas de la app, compartidas por referencia. Antes las pantallas recibían un cierre y un `Binding` nuevos
/// en cada cambio de pestaña; SwiftUI no puede compararlos, así que Inicio, Rutas y Favoritos (con sus mapas) se
/// volvían a dibujar en cada toque del dock y el cambio se sentía lento. Las pantallas no observan este objeto:
/// solo abren otra pestaña o marcan el viaje activo.
@MainActor final class AppTabs: ObservableObject {
    @Published private(set) var selected: AppDestination = .home
    @Published var tripActive = false
    /// Toques sobre la pestaña ya activa: las pantallas vuelven a su raíz.
    @Published private(set) var resets: [AppDestination: Int] = [:]

    /// Pestañas ya montadas: siguen así aunque no se vean.
    @Published private(set) var visited: Set<AppDestination> = [.home]

    /// Monta una pestaña oculta antes de que se abra: crear Rutas al primer toque congelaba el cambio ~0,4 s.
    func prepare(_ destination: AppDestination) {
        visited.insert(destination)
    }

    func open(_ destination: AppDestination) {
        if selected == destination {
            if destination == .home { tripActive = false }
            resets[destination, default: 0] += 1
        } else {
            visited.insert(destination)
            selected = destination
        }
    }
}

private struct AppTabsKey: EnvironmentKey {
    static let defaultValue: AppTabs? = nil
}

extension EnvironmentValues {
    var appTabs: AppTabs? {
        get { self[AppTabsKey.self] }
        set { self[AppTabsKey.self] = newValue }
    }
}

struct MapRouteBadge: View {
    let title: String
    let detail: String?

    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(AppDesign.subtitle)
            if let detail { Text(detail).font(AppDesign.note) }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .appGlass(in: Capsule(), tint: AppDesign.primary, glassTint: Color(red: 0, green: 52 / 255, blue: 150 / 255))
        .background(AppDesign.primary, in: Capsule())
        .shadow(color: .black.opacity(0.22), radius: 4, x: 0, y: 2)
        .accessibilityElement(children: .combine)
    }
}

enum AppDestination: String, CaseIterable {
    case routes = "Rutas"
    case home = "Inicio"
    case favorites = "Favoritos"

    var icon: AppIcon {
        switch self {
        case .routes: return .compass
        case .home: return .home
        case .favorites: return .star
        }
    }

}

enum AppIcon: String {
    case compass = "app-compass"
    case pin = "app-pin"
    case home = "app-home"
    case chevron = "app-chevron"
    case turn = "app-turn"
    case navigation = "app-navigation"
    case star = "app-star"
    case vehicle = "app-vehicle"
}

struct AppGlyph: View {
    let icon: AppIcon
    var size: CGFloat = 20

    var body: some View {
        Image(icon.rawValue)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Icono de resultado común (búsquedas, rutas, favoritos, recientes): glifo propio en un círculo de su color.
struct AppResultIcon: View {
    let icon: AppIcon
    var tint: Color = AppDesign.primaryInk
    var fill: Color? = nil
    @ScaledMetric(relativeTo: .body) private var size = 40.0

    var body: some View {
        AppGlyph(icon: icon, size: size * 0.48)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(fill ?? tint.opacity(0.16), in: Circle())
            .accessibilityHidden(true)
    }
}

struct AppFavoriteIcon: View {
    var filled = false
    var scale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var size = 19.0

    var body: some View {
        Group {
            if filled {
                Image(systemName: "star.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(AppDesign.accent)
                    .frame(width: size * scale, height: size * scale)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                AppGlyph(icon: .star, size: size * scale)
            }
        }
        .accessibilityHidden(true)
    }
}

struct AppDock: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .body) private var iconSize = 23.0
    var selection: AppDestination?
    var confirmsSelection = false
    var confirmsReselectionOnly = false
    var onSelect: (AppDestination) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppDestination.allCases, id: \.self) { destination in
                destinationButton(destination)
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
        .padding(3)
        .appGlass(in: Capsule(), dark: true)
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .padding(.horizontal, textSize.isAccessibilitySize ? 14 : 32)
        .padding(.vertical, 6)
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("app-dock")
    }

    @State private var confirmationDestination: AppDestination?
    /// Pestaña abierta al apoyar el dedo (como Instagram), para no repetirla cuando el botón la confirma al soltar.
    @State private var touchedDown: (destination: AppDestination, at: Date)?
    @Namespace private var selectionSpace

    /// Cambiar a otra pestaña no espera a que se levante el dedo; volver a tocar la activa o lo que pide
    /// confirmación (terminar un viaje) sí, para no actuar con un roce.
    private func opensOnTouchDown(_ destination: AppDestination) -> Bool {
        destination != selection && !(confirmsSelection && !confirmsReselectionOnly)
    }

    private func destinationButton(_ destination: AppDestination) -> some View {
        Button {
            if let touchedDown, touchedDown.destination == destination, Date().timeIntervalSince(touchedDown.at) < 1 {
                self.touchedDown = nil
                return
            }
            if confirmsSelection && (!confirmsReselectionOnly || selection == destination) {
                confirmationDestination = destination
            }
            else { onSelect(destination) }
        } label: {
            VStack(spacing: 2) {
                if !textSize.isAccessibilitySize {
                    AppGlyph(icon: destination.icon, size: iconSize)
                        .foregroundStyle(selection == destination ? AppDesign.accent : .white)
                }
                DockCaption(title: destination.rawValue,
                            color: selection == destination ? UIColor(AppDesign.accent) : .white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(destination.rawValue)
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 48)
            .background {
                if selection == destination {
                    Capsule().fill(AppDesign.dockSelection)
                        .overlay { Capsule().strokeBorder(.white.opacity(0.17), lineWidth: 1) }
                        .matchedGeometryEffect(id: "dock-selection", in: selectionSpace)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: selection)
        }
        .buttonStyle(DockPressStyle())
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
            guard touchedDown?.destination != destination, opensOnTouchDown(destination) else { return }
            touchedDown = (destination, Date())
            onSelect(destination)
        })
        .accessibilityLabel(destination.rawValue)
        .accessibilityIdentifier("dock-" + destination.rawValue)
        .accessibilityAddTraits(selection == destination ? .isSelected : [])
        .confirmationDialog("¿Finalizar el trayecto?", isPresented: Binding(
            get: { confirmationDestination == destination },
            set: { if !$0 && confirmationDestination == destination { confirmationDestination = nil } }
        ), titleVisibility: .visible) {
            Button("Finalizar trayecto", role: .destructive) { onSelect(destination) }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

private struct DockCaption: UIViewRepresentable {
    let title: String
    var color: UIColor = .white

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = false
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = title
        label.textColor = color
        label.font = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: label.traitCollection)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        uiView.sizeThatFits(CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width,
                                  height: .greatestFiniteMagnitude))
    }
}

private struct ActiveAppDestination: EnvironmentKey {
    static let defaultValue: AppDestination? = nil
}

extension EnvironmentValues {
    var activeAppDestination: AppDestination? {
        get { self[ActiveAppDestination.self] }
        set { self[ActiveAppDestination.self] = newValue }
    }
}

extension View {
    /// `tint` colorea el vidrio y su respaldo opaco; `glassTint` solo matiza el vidrio de iOS 26.
    func appGlass<S: Shape>(in shape: S, dark: Bool = false, interactive: Bool = false,
                            tint: Color? = nil, glassTint: Color? = nil) -> some View {
        modifier(AppGlassSurface(shape: shape, dark: dark, interactive: interactive, tint: tint, glassTint: glassTint))
    }
}

/// Agrupa superficies de vidrio cercanas para que se combinen y transformen juntas (iOS 26).
struct AppGlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

private struct AppGlassSurface<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    let dark: Bool
    let interactive: Bool
    var tint: Color?
    var glassTint: Color?

    private var solid: Color { tint ?? (dark ? AppDesign.dock : Color(uiColor: .systemBackground)) }

    func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content.background(solid, in: shape)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.tint(glassTint ?? tint ?? (dark ? AppDesign.dock : Color(uiColor: .systemBackground).opacity(0.55)))
                    .interactive(interactive), in: shape)
            } else {
                fallback(content)
            }
            #else
            fallback(content)
            #endif
        }
    }

    @ViewBuilder private func fallback(_ content: Content) -> some View {
        if let tint {
            content.background(tint, in: shape)
        } else if dark {
            content.background(AppDesign.dock, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

enum AppNoticeTone {
    case information, caution, success

    var accent: Color {
        switch self {
        case .information: return Color(red: 83 / 255, green: 162 / 255, blue: 183 / 255)
        case .caution: return Color(red: 244 / 255, green: 162 / 255, blue: 62 / 255)
        case .success: return Color(red: 0.10, green: 0.62, blue: 0.33)
        }
    }
}

struct AppNotice: View {
    let text: String
    let tone: AppNoticeTone

    var body: some View {
        Text(text)
            .font(AppDesign.body)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(tone.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(tone.accent, lineWidth: 1) }
    }
}

/// Espera común de la app: icono en círculo lila con pulso y una barra que avanza.
/// `compact` la reduce a una fila para espacios pequeños, como los resultados de búsqueda.
struct AppLoadingView: View {
    let title: String
    var symbol = "bus.fill"
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweeping = false

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 10) {
                    badge(size: 28)
                    Text(title).font(AppDesign.subtitle).foregroundStyle(AppDesign.secondaryInk)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
            } else {
                VStack(spacing: 12) {
                    badge(size: 48)
                    Text(title).font(AppDesign.subtitle).multilineTextAlignment(.center)
                    track.frame(width: 120)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .appCard()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.updatesFrequently)
        .onAppear { sweeping = true }
    }

    private func badge(size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(AppDesign.primaryInk)
            .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            .frame(width: size, height: size)
            .background(AppDesign.selectionFill, in: Circle())
    }

    private var track: some View {
        Capsule().fill(Color(uiColor: .tertiarySystemFill))
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule().fill(AppDesign.accent)
                        .frame(width: geometry.size.width * 0.38)
                        .offset(x: reduceMotion ? geometry.size.width * 0.31 : (sweeping ? geometry.size.width * 0.62 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: sweeping)
                }
            }
            .clipShape(Capsule())
    }
}

/// Botón de icono con área táctil mínima de 44 pt dentro del propio botón.
struct AppIconButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            // Al tocar, un halo lila breve (el acento de la app) y una vibración suave.
            .background {
                Circle().fill(AppDesign.accent.opacity(configuration.isPressed ? 0.28 : 0))
                    .frame(width: 40, height: 40)
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .appTouchFeedback(configuration.isPressed)
    }
}

extension View {
    /// Vibración suave al presionar; común a todos los estilos de botón de la app.
    func appTouchFeedback(_ pressed: Bool, intensity: Double = 0.5) -> some View {
        sensoryFeedback(.impact(flexibility: .soft, intensity: intensity), trigger: pressed) { _, now in now }
    }
}

/// Dock: se hunde un poco al tocar, sin vibración propia (la da el cambio de pestaña, una sola vez).
private struct DockPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.75), value: configuration.isPressed)
    }
}

/// Respuesta táctil discreta y común para controles sin relleno propio.
struct AppPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .appTouchFeedback(configuration.isPressed, intensity: 0.4)
    }
}

struct AppActionStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var fill = AppDesign.primary
    var ink = Color.white
    var verticalInset: CGFloat = 8

    /// El vidrio aclara su tinte; se tiñe con un tono más profundo para que el resultado
    /// se vea como el color de marca y el texto blanco conserve el contraste AA.
    private var glassFill: Color {
        if fill == AppDesign.primary { return Color(red: 0, green: 52 / 255, blue: 150 / 255) }
        if fill == AppDesign.danger { return Color(red: 170 / 255, green: 0, blue: 16 / 255) }
        return fill
    }

    private var pressedFill: Color {
        if fill == AppDesign.primary { return Color(red: 0, green: 56 / 255, blue: 145 / 255) }
        if fill == AppDesign.danger { return Color(red: 233 / 255, green: 77 / 255, blue: 49 / 255) }
        return fill
    }
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        surface(configuration.label
            .font(AppDesign.subtitle)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(!isEnabled ? AppDesign.secondaryInk : configuration.isPressed && fill == AppDesign.danger ? Color.black : ink)
            .padding(.horizontal, 16)
            .padding(.vertical, verticalInset)
            .frame(minWidth: 44, minHeight: 44), pressed: configuration.isPressed)
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .appTouchFeedback(configuration.isPressed && isEnabled, intensity: 0.65)
    }

    /// Botón principal: vidrio teñido con el color de la acción (equivalente a `.glassProminent`).
    @ViewBuilder private func surface(_ label: some View, pressed: Bool) -> some View {
        if isEnabled {
            // El color va sobre el vidrio y bajo el texto: el brillo del vidrio no reduce el contraste.
            label
                .background(pressed ? pressedFill : fill, in: Capsule())
                .appGlass(in: Capsule(), interactive: true, tint: pressed ? pressedFill : fill,
                          glassTint: pressed ? pressedFill : glassFill)
                .shadow(color: fill.opacity(pressed || !AppDesign.hasLiquidGlass ? 0 : 0.28), radius: 6, y: 3)
        } else {
            label.background(Color(uiColor: .systemGray5), in: Capsule())
        }
    }
}

extension View {
    /// Tarjeta común de la app: la misma superficie que el itinerario de Inicio.
    func appCard(selected: Bool = false, radius: CGFloat = 18) -> some View {
        background(selected ? AppDesign.selectionFill : Color(uiColor: .secondarySystemBackground),
                   in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// Superficie flotante de búsqueda, compartida por Inicio y Rutas.
    func appSearchSurface() -> some View {
        self
            .appGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
            // Borde fino de vidrio. Además ancla el vidrio a su contenido: sin esta capa, al escribir con el
            // teclado abierto el fondo de la barra de Inicio se quedaba en otra posición que el texto.
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.white.opacity(0.35), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }

    func appField(focused: Bool, invalid: Bool = false) -> some View {
        self
            .font(AppDesign.body)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(invalid ? AppDesign.fieldError : focused ? AppDesign.focus : Color.secondary.opacity(0.38),
                                  lineWidth: invalid || focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}
