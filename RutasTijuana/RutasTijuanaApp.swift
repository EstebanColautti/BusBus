import SwiftUI
import MapKit
import CoreLocation

@main
struct RutasTijuanaApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        // Las pruebas de interfaz empiezan sin favoritos ni listas guardadas por ejecuciones anteriores.
        if ProcessInfo.processInfo.arguments.contains("--reset-saved-data") {
            for key in ["favorite-routes", "route-lists", RecentDestinations.key, SavedPlaces.key] + RouteLearning.keys { UserDefaults.standard.removeObject(forKey: key) }
            TripSnapshot.clear()
        }
        #endif
    }
    @ViewBuilder private var root: some View {
        MainTabs()
    }
    var body: some Scene {
        WindowGroup {
            root
                .font(AppDesign.body)
                .background(KeyboardDismissal())
                .task { await NavigationActivityController.clearPreviousSession(); await CatalogRepository.shared.open() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await CatalogRepository.shared.update(force: false) } }
                }
        }
    }
}

private struct MainTabs: View {
    @State private var selected: AppDestination = .home
    @State private var tabResets: [AppDestination: Int] = [:]
    @State private var tripActive = false
    @State private var dockHeight: CGFloat = 66
    /// Cuenta las entradas a cada pestaña para animar la llegada de su contenido.
    @State private var entrances: [AppDestination: Int] = [:]
    /// Con el teclado abierto el dock queda debajo; su espacio dejaba una franja vacía sobre el teclado.
    @State private var keyboardVisible = false
    @AppStorage("welcome-seen") private var welcomeSeen = false
    @ObservedObject private var requests = TripRequests.shared
    @ObservedObject private var repository = CatalogRepository.shared

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selected) {
                NavigationStack {
                    CatalogView(routesTab: true)
                        .toolbarBackground(AppDesign.header, for: .navigationBar)
                        .toolbarBackground(.visible, for: .navigationBar)
                        .toolbarColorScheme(.dark, for: .navigationBar)
                }
                .padding(.bottom, keyboardVisible ? 0 : dockHeight)
                .tabEntrance(entrances[.routes, default: 0])
                .toolbar(.hidden, for: .tabBar)
                // Sin .id: recrear el NavigationStack durante su maquetación aborta en iOS 18.
                .environment(\.tabReset, tabResets[.routes, default: 0])
                .tag(AppDestination.routes)

                integratedPlanner
                    .safeAreaPadding(.bottom, dockHeight)
                    // Inicio no se reacomoda con el teclado: el mapa y el panel quedan quietos detrás.
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .tabEntrance(entrances[.home, default: 0])
                    .toolbar(.hidden, for: .tabBar)
                    .id("home-\(tabResets[.home, default: 0])")
                    .tag(AppDestination.home)

                NavigationStack {
                    CatalogView(favoritesOnly: true)
                        .toolbarBackground(AppDesign.header, for: .navigationBar)
                        .toolbarBackground(.visible, for: .navigationBar)
                        .toolbarColorScheme(.dark, for: .navigationBar)
                }
                    .padding(.bottom, keyboardVisible ? 0 : dockHeight)
                    .tabEntrance(entrances[.favorites, default: 0])
                    .toolbar(.hidden, for: .tabBar)
                    .environment(\.tabReset, tabResets[.favorites, default: 0])
                    .tag(AppDestination.favorites)
            }

            AppDock(selection: selected, confirmsSelection: selected == .home && tripActive,
                    confirmsReselectionOnly: true, onSelect: select)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { dockHeight = $0 }
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onOpenURL { url in if requests.handle(url) { select(.home) } }
        // Siri, el widget y «Ir con esta ruta» llevan a Inicio.
        .onChange(of: requests.place) { _, place in if place != nil && selected != .home { select(.home) } }
        .onChange(of: requests.search) { _, search in if search && selected != .home { select(.home) } }
        .onChange(of: requests.route?.id) { _, route in if route != nil && selected != .home { select(.home) } }
        .sheet(isPresented: Binding(get: { !welcomeSeen && !Self.skipsWelcome }, set: { if !$0 { welcomeSeen = true } })) {
            WelcomeView {
                welcomeSeen = true
                // El administrador debe seguir vivo para que aparezca el diálogo del sistema.
                Self.permissionManager.requestWhenInUseAuthorization()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .environment(\.homeTripActive, $tripActive)
        .environment(\.activeAppDestination, selected)
        .environment(\.openAppDestination, select)
        .tint(AppDesign.primaryInk)
    }

    private var integratedPlanner: some View {
        TripPlannerView(
            catalog: repository.catalog ?? RouteCatalog(schemaVersion: 1, version: "", publishable: false,
                                                        licenseStatus: "", groups: [], features: [])
        )
    }

    private static let permissionManager = CLLocationManager()

    private static var skipsWelcome: Bool {
        #if DEBUG
        // Cualquier lanzamiento de prueba (también los de catálogo sin «--ui-testing»): en un simulador nuevo,
        // como el del iPhone SE, la bienvenida tapaba el dock.
        return ProcessInfo.processInfo.arguments.contains { $0 == "--ui-testing" || $0.hasPrefix("--catalog-") }
        #else
        return false
        #endif
    }

    private func select(_ destination: AppDestination) {
        if selected == destination {
            if destination == .home { tripActive = false }
            tabResets[destination, default: 0] += 1
        } else {
            entrances[destination, default: 0] += 1
        }
        // La entrada de la página la anima `tabEntrance`; la burbuja del dock, su propia animación.
        selected = destination
    }
}

private struct TabEntrance: ViewModifier {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            // Fundido breve (~0,18 s). Solo opacidad: desplazar la página movía también el encabezado oscuro.
            // MoveKeyframe salta al valor inicial sin interpolar; un fotograma de duración 0 daba NaN y cerraba la app.
            content.keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, opacity in
                view.opacity(opacity)
            } keyframes: { _ in
                MoveKeyframe(0.4)
                CubicKeyframe(1, duration: 0.18)
            }
        }
    }
}

private extension View {
    func tabEntrance(_ trigger: Int) -> some View { modifier(TabEntrance(trigger: trigger)) }
}

private extension UIResponder {
    private static weak var captured: UIResponder?
    /// El que tiene el foco del teclado, sin recorrer las vistas: antes cada toque recorría toda la jerarquía
    /// de la ventana (el mapa incluido). Una acción enviada sin destino la recibe el primero en responder.
    static var current: UIResponder? {
        captured = nil
        UIApplication.shared.sendAction(#selector(captureCurrent), to: nil, from: nil, for: nil)
        return captured
    }
    @objc private func captureCurrent() { UIResponder.captured = self }
}

/// Tocar fuera de un campo de texto cierra el teclado en toda la app.
/// El reconocedor va en la ventana, no cancela otros toques (un botón sigue funcionando) e ignora los campos de texto.
private struct KeyboardDismissal: UIViewRepresentable {
    func makeUIView(context: Context) -> Installer { Installer() }
    func updateUIView(_ uiView: Installer, context: Context) {}

    final class Installer: UIView, UIGestureRecognizerDelegate {
        private var recognizer: UITapGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, recognizer == nil else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(dismiss))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            recognizer = tap
        }

        @objc private func dismiss() { window?.endEditing(true) }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window, let editor = UIResponder.current as? UIView, editor.window === window else { return false }
            // En un diálogo (p. ej. «Nueva lista») el teclado es parte del diálogo: sus botones deciden.
            var presented = window.rootViewController?.presentedViewController
            while let current = presented {
                if current is UIAlertController { return false }
                presented = current.presentedViewController
            }
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView { return false }
                view = current.superview
            }
            // La fila del campo (borrar, iconos de la barra de búsqueda) no cierra el teclado, como en las apps de Apple.
            let row = editor.convert(editor.bounds, to: window).insetBy(dx: -window.bounds.width, dy: -14)
            return !row.contains(touch.location(in: window))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
