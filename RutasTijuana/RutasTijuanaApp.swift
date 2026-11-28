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
    @StateObject private var tabs = AppTabs()
    @State private var dockHeight: CGFloat = 66
    /// Con el teclado abierto el dock queda debajo; su espacio dejaba una franja vacía sobre el teclado.
    @State private var keyboardVisible = false
    @AppStorage("welcome-seen") private var welcomeSeen = false
    @ObservedObject private var requests = TripRequests.shared
    var body: some View {
        ZStack(alignment: .bottom) {
            // Las tres pestañas quedan montadas y solo se ocultan. Con TabView, al salir de Inicio el sistema
            // sacaba el mapa de la ventana y al volver MapKit lo cargaba de nuevo; además cada cambio redibujaba
            // las pantallas. Cada pestaña se crea la primera vez que se abre.
            PersistentTabs(selected: tabs.selected, visited: tabs.visited) { destination in
                // Cada pestaña vive en su propio controlador: el entorno de esta vista no le llega solo.
                AnyView(tabContent(destination)
                    .font(AppDesign.body)
                    .tint(AppDesign.primaryInk)
                    .environment(\.appTabs, tabs)
                    .environment(\.activeAppDestination, tabs.selected))
            }
            .ignoresSafeArea()

            AppDock(selection: tabs.selected, confirmsSelection: tabs.selected == .home && tabs.tripActive,
                    confirmsReselectionOnly: true, onSelect: tabs.open)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { dockHeight = $0 }
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .task {
            // Con Inicio ya en pantalla se montan las otras pestañas, de a una, para que abrirlas sea inmediato.
            for destination in [AppDestination.routes, .favorites] {
                try? await Task.sleep(for: .seconds(1.5))
                tabs.prepare(destination)
            }
        }
        .onOpenURL { url in if requests.handle(url) { tabs.open(.home) } }
        // Siri, el widget y «Ir con esta ruta» llevan a Inicio.
        .onChange(of: requests.place) { _, place in if place != nil && tabs.selected != .home { tabs.open(.home) } }
        .onChange(of: requests.search) { _, search in if search && tabs.selected != .home { tabs.open(.home) } }
        .onChange(of: requests.route?.id) { _, route in if route != nil && tabs.selected != .home { tabs.open(.home) } }
        .sheet(isPresented: Binding(get: { !welcomeSeen && !Self.skipsWelcome }, set: { if !$0 { welcomeSeen = true } })) {
            WelcomeView {
                welcomeSeen = true
                // El administrador debe seguir vivo para que aparezca el diálogo del sistema.
                Self.permissionManager.requestWhenInUseAuthorization()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .environment(\.appTabs, tabs)
        .environment(\.activeAppDestination, tabs.selected)
        .tint(AppDesign.primaryInk)
    }

    @ViewBuilder private func tabContent(_ destination: AppDestination) -> some View {
        switch destination {
        case .routes:
            RoutesTab()
                .padding(.bottom, keyboardVisible ? 0 : dockHeight)
                // Sin .id: recrear el NavigationStack durante su maquetación aborta en iOS 18.
                .environment(\.tabReset, tabs.resets[.routes, default: 0])
        case .home:
            HomeTab()
                .safeAreaPadding(.bottom, dockHeight)
                // Inicio no se reacomoda con el teclado: el mapa y el panel quedan quietos detrás.
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .id("home-\(tabs.resets[.home, default: 0])")
        case .favorites:
            FavoritesTab()
                .padding(.bottom, keyboardVisible ? 0 : dockHeight)
                .environment(\.tabReset, tabs.resets[.favorites, default: 0])
        }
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
}

/// Pestañas montadas a la vez, cada una en su controlador. Las que no se ven quedan detrás de la visible, sin
/// toques y fuera de VoiceOver (con `opacity` en SwiftUI sus mapas, campos y tarjetas seguían expuestos). No se
/// ocultan con `isHidden`: MapKit soltaba lo dibujado y al volver Inicio parpadeaba en gris y recargaba el mapa.
private struct PersistentTabs: UIViewControllerRepresentable {
    let selected: AppDestination
    let visited: Set<AppDestination>
    let content: (AppDestination) -> AnyView

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        for destination in AppDestination.allCases where destination == selected || visited.contains(destination) {
            controller.show(destination, content(destination), visible: destination == selected)
        }
    }

    final class Controller: UIViewController {
        private var hosts: [AppDestination: UIHostingController<AnyView>] = [:]

        override func loadView() {
            view = UIView()
            view.backgroundColor = .systemBackground
        }

        func show(_ destination: AppDestination, _ root: AnyView, visible: Bool) {
            let host: UIHostingController<AnyView>
            if let existing = hosts[destination] {
                host = existing
                host.rootView = root
            } else {
                host = UIHostingController(rootView: root)
                addChild(host)
                host.view.frame = view.bounds
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                // Opaca: tapa por completo a las de detrás.
                host.view.backgroundColor = .systemBackground
                // Una pestaña preparada de antemano entra debajo de la que se está viendo.
                view.insertSubview(host.view, at: 0)
                host.didMove(toParent: self)
                hosts[destination] = host
            }
            guard host.view.isUserInteractionEnabled != visible || (visible && view.subviews.last !== host.view)
            else { return }
            host.view.isUserInteractionEnabled = visible
            host.view.accessibilityElementsHidden = !visible
            if visible {
                view.bringSubviewToFront(host.view)
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }
    }
}

/// Pestañas sin datos de entrada: al cambiar de pestaña SwiftUI no vuelve a evaluarlas (antes Inicio recibía el
/// catálogo como valor y se redibujaba entero en cada toque del dock).
private struct HomeTab: View {
    @ObservedObject private var repository = CatalogRepository.shared
    var body: some View {
        TripPlannerView(
            catalog: repository.catalog ?? RouteCatalog(schemaVersion: 1, version: "", publishable: false,
                                                        licenseStatus: "", groups: [], features: [])
        )
    }
}

private struct RoutesTab: View {
    var body: some View {
        NavigationStack {
            CatalogView(routesTab: true)
                .toolbarBackground(AppDesign.header, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

private struct FavoritesTab: View {
    var body: some View {
        NavigationStack {
            CatalogView(favoritesOnly: true)
                .toolbarBackground(AppDesign.header, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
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
