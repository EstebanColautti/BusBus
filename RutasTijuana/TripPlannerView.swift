import SwiftUI
import MapKit
import Accessibility
import CoreLocation

/// Parada de subida o bajada: punto pequeño como las paradas de transporte de Apple Maps.
struct TransitStopDot: View {
    let symbol: String
    let fill: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(fill, in: Circle())
            .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

/// Ícono de etapa: naranja para caminar y azul de marca para el transporte, como las cápsulas del trayecto.
struct TripLegIcon: View {
    let leg: TripLeg
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: leg.isWalk ? "figure.walk" : "bus.fill")
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(leg.isWalk ? AppDesign.header : .white)
            .frame(width: size, height: size)
            .background(leg.isWalk ? AppNoticeTone.caution.accent : AppDesign.primary, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Tira del itinerario: 🚶 4 min › 🚌 R1 › 🚶 2 min.
struct TripLegChips: View {
    let legs: [TripLeg]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal, showsIndicators: false) { row }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(legs.map { leg -> String in
            switch leg {
            case .walk(_, _, let route): return "Caminar " + WalkingFormat.minutes(route.duration)
            case .ride(let service, _): return "Transporte " + service.name
            }
        }.joined(separator: ", "))
    }

    private var row: some View {
        HStack(spacing: 6) {
            ForEach(Array(legs.enumerated()), id: \.offset) { item in
                if item.offset > 0 {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(AppDesign.secondaryInk)
                }
                chip(item.element)
            }
        }
    }

    private func chip(_ leg: TripLeg) -> some View {
        let walking = leg.isWalk
        let text: String = switch leg {
        case .walk(_, _, let route): WalkingFormat.minutes(route.duration)
        case .ride(let service, _): service.shortName
        }
        return Label(text, systemImage: walking ? "figure.walk" : "bus.fill")
            .font(AppDesign.subtitle)
            .lineLimit(1)
            .foregroundStyle(walking ? AppDesign.header : .white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(walking ? AppNoticeTone.caution.accent : AppDesign.primary, in: Capsule())
    }
}

struct TripActionButton: View {
    let title: String
    let fullWidth: Bool
    let action: () -> Void

    init(_ title: String, fullWidth: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.fullWidth = fullWidth
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(AppDesign.subtitle)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 44, maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
                .contentShape(Rectangle())
        }
    }
}

@MainActor final class AppleTripWalkingProvider: TripWalkingProvider {
    private let provider = AppleWalkingRouteProvider()
    private var generation = UUID()
    private var nextRequest = Date.distantPast
    private var failures = 0

    func cancel() async {
        generation = UUID()
        provider.cancel()
    }

    func route(from: GeoPoint, to: GeoPoint) async throws -> WalkingRoute? {
        guard Date() >= nextRequest else { throw TripPlanningError.tryAgainLater }
        let token = UUID()
        generation = token
        let deadline = Task {
            do { try await Task.sleep(nanoseconds: 30_000_000_000) }
            catch { return }
            if generation == token { provider.cancel() }
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            do {
                let route = try await provider.route(from: from, to: .init(id: "walk", name: "Destino", point: to))
                failures = 0
                return route
            } catch let error as MKError where error.code == .directionsNotFound {
                failures = 0
                return nil
            } catch {
                if Task.isCancelled || generation != token { throw CancellationError() }
                nextRequest = Date().addingTimeInterval(WalkingPolicy.retryDelays[min(failures, 2)])
                failures += 1
                throw error
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, generation == token else { return }
                provider.cancel()
            }
        }
    }
}

/// Trazos del itinerario ya calculados. Al desplazar el mapa SwiftUI redibuja Inicio en cada cuadro;
/// recalcular los tramos del recorrido en cada uno saturaba la CPU y la memoria.
struct TripOverlay {
    let index: Int
    let walk: Bool
    let coordinates: [CLLocationCoordinate2D]
    /// Partes del recorrido completo si no se pudo recortar el tramo.
    let fallback: [[CLLocationCoordinate2D]]
    let boarding: TransitStop?
    let alighting: TransitStop?
}

@MainActor final class TripOverlayCache {
    private var key = ""
    private var cached: [TripOverlay] = []
    private(set) var badge: CLLocationCoordinate2D?

    func overlays(for trip: PlannedTrip) -> [TripOverlay] {
        let signature = trip.catalogVersion + "|" + trip.legs.map { leg -> String in
            switch leg {
            case .walk(let from, let to, let route): "w\(from.latitude),\(from.longitude),\(to.latitude),\(to.longitude),\(route.points.count)"
            case .ride(let service, let stops): "r" + service.id + stops.map(\.id).joined(separator: ",")
            }
        }.joined(separator: ";")
        guard signature != key else { return cached }
        key = signature
        badge = nil
        cached = trip.legs.enumerated().map { item in
            func points(_ list: [GeoPoint]) -> [CLLocationCoordinate2D] { list.map { .init(latitude: $0.latitude, longitude: $0.longitude) } }
            switch item.element {
            case .walk(_, _, let route):
                return TripOverlay(index: item.offset, walk: true, coordinates: points(route.points), fallback: [], boarding: nil, alighting: nil)
            case .ride(let service, let stops):
                let path = service.section(through: stops) ?? []
                if badge == nil, !path.isEmpty {
                    let middle = path[path.count / 2]
                    badge = .init(latitude: middle.latitude, longitude: middle.longitude)
                }
                return TripOverlay(index: item.offset, walk: false, coordinates: points(path),
                                   fallback: path.isEmpty ? service.geometry.map(points) : [],
                                   boarding: stops.first, alighting: stops.last)
            }
        }
        return cached
    }
}

struct TripPlannerView: View {

    let catalog: RouteCatalog
    @Environment(\.homeTripActive) private var homeTripActive
    @State private var useCurrentOrigin = true
    @State private var centeredOnLocation = false
    private enum HomePanelHeight: Int {
        case collapsed, regular, expanded

        var accessibilityValue: String {
            switch self {
            case .collapsed: "Reducido"
            case .regular: "Medio"
            case .expanded: "Expandido"
            }
        }

        func moved(up: Bool) -> Self {
            Self(rawValue: rawValue + (up ? 1 : -1)) ?? self
        }
    }

    @State private var homePanelHeight: HomePanelHeight = .regular
    @State private var homePanelDrag: CGFloat = 0
    @State private var stableBottomInset: CGFloat = 0
    @State private var overlayCache = TripOverlayCache()
    @AppStorage(RecentDestinations.key) private var recentData = Data()
    @State private var homeFeature: MapFeature?
    @State private var lastFeatureTap = Date.distantPast
    @State private var homeMapTap: Task<Void, Never>?
    @State private var placeLookup: Task<Void, Never>?
    @State private var geocoder = CLGeocoder()
    @State private var homeStagesExpanded = false
    @State private var alternative: PlannedTrip?
    @State private var recommended: PlannedTrip?
    @State private var showingAlternative = false
    @State private var alternativeTask: Task<Void, Never>?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var location = LocationService()
    @State private var origin: GeoPoint?
    @State private var destination: GeoPoint?
    @State private var originName = ""
    @State private var destinationName = ""
    @State private var query = ""
    @State private var searchExpanded = false
    @State private var searchMessage = ""
    @State private var searchingPlaces = false
    @State private var placeSearchFailed = false
    @State private var searchDelay: Task<Void, Never>?
    @State private var selectingOrigin = false
    @State private var places: [MKMapItem] = []
    @State private var message = ""
    @State private var transferCache = TripTransferCache()
    /// Red de recorridos de la versión actual del catálogo; se arma una vez y la comparten itinerario y alternativa.
    @State private var cachedNetwork: TripNetwork?
    @State private var planner: TripPlanner?
    @State private var plannedVersion: String?
    @State private var trip: PlannedTrip?
    /// Viaje en curso recuperado del disco (iOS cerró la app en segundo plano).
    @State private var resumeSnapshot: TripSnapshot?
    /// Aviso visible al retomar un viaje guardado («Retomamos tu viaje a X»).
    @State private var restoredNotice: String?
    @AppStorage(SavedPlaces.key) private var savedPlacesData = Data()
    /// Al elegir el próximo lugar, se guarda como Casa o Trabajo.
    @State private var savingPlace: SavedPlaceKind?
    /// Dirección del destino elegido en la búsqueda (para los recientes).
    @State private var destinationDetail: String?
    /// Opción de ir a pie todo el camino (un viaje de una sola etapa).
    @State private var walkOnly: PlannedTrip?
    /// Minutos hasta la salida (0 = ahora).
    @State private var departureDelay: Int = 0
    /// Ruta pedida desde «Ir con esta ruta».
    @State private var requiredRouteName: String?
    @State private var showingSteps = false
    @State private var mapReady = false
    /// Aviso breve sobre el mapa («Casa guardada»).
    @State private var toast: String?
    @State private var searchingAlternative = false
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var requests = TripRequests.shared
    @ObservedObject private var network = NetworkStatus.shared
    @State private var selectedLegIndex: Int?
    @State private var working = false
    @State private var paused = false
    @State private var canRetry = false
    @State private var task: Task<Void, Never>?
    @State private var search: MKLocalSearch?
    @State private var searchGeneration = UUID()
    @State private var travelling = false
    @FocusState private var searchFocused: Bool
    @State private var camera: MapCameraPosition = .region(AppDesign.city)
    @State private var requiredRouteID: String?
    @State private var canSearchAll = false

    init(catalog: RouteCatalog) {
        self.catalog = catalog
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--capture-walking-stage") {
            _origin = State(initialValue: GeoPoint(latitude: 32.5149, longitude: -117.0382))
            _destination = State(initialValue: GeoPoint(latitude: 32.5158, longitude: -117.0362))
            _originName = State(initialValue: "Hipódromo")
            _destinationName = State(initialValue: "Avenida Hipódromo")
            _useCurrentOrigin = State(initialValue: false)
        } else if ProcessInfo.processInfo.arguments.contains("--capture-catalog"),
           let line = catalog.features.first(where: { $0.kind == .route && !$0.geometry.lines.isEmpty })?.geometry.lines.first,
           line.count >= 2 {
            _origin = State(initialValue: line[Int((Double(line.count - 1) * 0.2).rounded())].point)
            _destination = State(initialValue: line[Int((Double(line.count - 1) * 0.6).rounded())].point)
            _originName = State(initialValue: "Punto de origen")
            _destinationName = State(initialValue: "Punto de destino")
            _planner = State(initialValue: TripPlanner(network: .init(catalog: catalog), provider: AppleTripWalkingProvider()))
            _plannedVersion = State(initialValue: catalog.version)
        }
        #endif
    }

    var body: some View {
        homeMap
    }

    private var homeMotion: Animation? {
        reduceMotion ? nil : AppDesign.navigationMotion
    }

    private var homeTransition: AnyTransition {
        reduceMotion ? .identity : .opacity.combined(with: .offset(y: 8))
    }

    private var homeMap: some View {
        GeometryReader { geometry in
            let regularHeight = geometry.size.height * 0.54
            let idleHeight: CGFloat = (recents.isEmpty ? 150 : 170 + CGFloat(recents.count) * 57) + (requiredRouteName == nil ? 0 : 56)
            let panelHeight = travelling || trip != nil || textSize.isAccessibilitySize
                ? regularHeight
                : min(regularHeight, destination == nil ? idleHeight : working || !message.isEmpty ? 250 : 210)
            let canExpand = travelling || destination != nil
            let tallHeight = canExpand ? max(panelHeight, min(geometry.size.height * 0.78, geometry.size.height - 170)) : panelHeight
            let height = switch homePanelHeight {
            case .collapsed: CGFloat(44)
            case .regular: panelHeight
            case .expanded: tallHeight
            }
            let visibleHeight = min(tallHeight, max(44, height - homePanelDrag))
            // Con el teclado abierto el área segura incluye su altura; se conserva la de sin teclado (dock y borde).
            let bottomInset = searchFocused && stableBottomInset > 0 ? stableBottomInset : geometry.safeAreaInsets.bottom
            VStack(spacing: 0) {
                AppBrandTitle()
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.bottom, 10)
                    .background { AppDesign.header.ignoresSafeArea(edges: .top) }
                    .accessibilityIdentifier("home-title")

                ZStack(alignment: .bottom) {
                MapReader { proxy in
                    Map(position: $camera, selection: $homeFeature) {
                        UserAnnotation()
                        mapContents
                    }
                    .mapStyle(.standard(elevation: .flat))
                    .safeAreaPadding(.top, travelling ? 0 : 64)
                    // El margen sigue la altura en reposo del panel (no el dedo): «Mapas · Aviso legal» queda siempre
                    // justo encima del panel y el mapa no tiembla mientras se arrastra.
                    // Al expandir, el mapa no se reencuadra (como en Apple Maps): el margen no pasa de la altura media.
                    .safeAreaPadding(.bottom, min(height, panelHeight) + bottomInset)
                    .accessibilityLabel("Mapa de Tijuana")
                    // Carga suave del mapa en vez de un fondo vacío.
                    .overlay {
                        if !mapReady {
                            ZStack {
                                Color(uiColor: .secondarySystemBackground)
                                ProgressView().controlSize(.large).tint(AppDesign.accent)
                            }
                            .allowsHitTesting(false)
                            .transition(.opacity)
                        }
                    }
                    .onMapCameraChange(frequency: .onEnd) { _ in
                        guard !mapReady else { return }
                        Task {
                            try? await Task.sleep(for: .milliseconds(450))
                            withAnimation(.easeOut(duration: 0.35)) { mapReady = true }
                        }
                    }
                    .task {
                        try? await Task.sleep(for: .seconds(2.5))
                        if !mapReady { withAnimation(.easeOut(duration: 0.35)) { mapReady = true } }
                    }
                    .onChange(of: geometry.safeAreaInsets.bottom, initial: true) { _, inset in
                        if !searchFocused { stableBottomInset = inset }
                    }
                    .onTapGesture { position in
                        guard !travelling, let coordinate = proxy.convert(position, from: .local) else { return }
                        homeMapTap?.cancel()
                        homeMapTap = Task {
                            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                            guard homeFeature == nil, Date().timeIntervalSince(lastFeatureTap) > 0.35 else { return }
                            markHomeCoordinate(coordinate)
                        }
                    }
                    .onChange(of: homeFeature) { _, feature in
                        guard !travelling, let feature else { return }
                        homeMapTap?.cancel()
                        lastFeatureTap = Date()
                        homeFeature = nil
                        markHomeCoordinate(feature.coordinate, label: feature.title)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let point = location.point {
                            Button {
                                centerHome(on: point, close: true)
                            } label: {
                                Image(systemName: "location.fill")
                                    .frame(width: 44, height: 44)
                                    .appGlass(in: Circle(), interactive: true)
                            }
                            .accessibilityLabel("Centrar en mi ubicación")
                            .padding(12)
                            .padding(.bottom, visibleHeight + bottomInset)
                            .transition(reduceMotion ? .identity : .opacity)
                        }
                    }
                    .animation(homeMotion, value: location.point != nil)
                }
                .ignoresSafeArea([.container, .keyboard], edges: .bottom)
                VStack(spacing: 0) {
                    Button {
                        resizeHomePanel(up: homePanelHeight == .collapsed, canExpand: canExpand)
                    } label: {
                        // Mientras se arrastra, el asa toma el acento lila.
                        Capsule().fill(homePanelDrag == 0 ? AnyShapeStyle(.secondary.opacity(0.55)) : AnyShapeStyle(AppDesign.accent))
                            .frame(width: homePanelDrag == 0 ? 34 : 44, height: 5)
                            .animation(reduceMotion ? nil : AppDesign.selectionMotion, value: homePanelDrag == 0)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(homePanelHeight == .collapsed ? "Ampliar panel" : "Reducir panel")
                    .accessibilityIdentifier("home-panel-handle")
                    .accessibilityValue(homePanelHeight.accessibilityValue)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: resizeHomePanel(up: true, canExpand: canExpand)
                        case .decrement: resizeHomePanel(up: false, canExpand: canExpand)
                        @unknown default: break
                        }
                    }
                    .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { homePanelDrag = $0.translation.height }
                        .onEnded { value in
                            if abs(value.translation.height) > 24 {
                                resizeHomePanel(up: value.translation.height < 0, canExpand: canExpand)
                            } else if abs(value.translation.height) < 8 {
                                resizeHomePanel(up: homePanelHeight == .collapsed, canExpand: canExpand)
                            } else {
                                withAnimation(reduceMotion ? nil : AppDesign.navigationMotion) { homePanelDrag = 0 }
                            }
                        })
                    if travelling, let trip {
                        TripTravelView(trip: trip, destinationName: destinationName, resume: resumeSnapshot, onReplan: { point in
                            travelling = false
                            useCurrentOrigin = false
                            origin = point
                            originName = "Tu ubicación"
                            invalidate()
                            calculate()
                        }, inlineFinish: {
                            travelling = false
                            invalidate()
                            destination = nil
                            destinationName = ""
                            homePanelHeight = .regular
                            // Al terminar se vuelve al punto de partida normal: tu ubicación (no el origen del viaje anterior).
                            resumeSnapshot = nil
                            restoredNotice = nil
                            useCurrentOrigin = true
                            origin = location.point
                            originName = location.point == nil ? "" : "Mi ubicación"
                        }, onStageChange: { index in
                            homeTripActive?.wrappedValue = trip.legs.indices.contains(index)
                            if trip.legs.indices.contains(index) {
                                selectedLegIndex = index
                                showLeg(trip.legs[index])
                                // Tras mostrar la etapa, el mapa te sigue (como la navegación de Apple Maps).
                                Task {
                                    try? await Task.sleep(for: .seconds(4))
                                    guard travelling, location.point != nil else { return }
                                    withAnimation(homeMotion) { camera = .userLocation(followsHeading: false, fallback: camera) }
                                }
                            }
                        })
                        .transition(homeTransition)
                    } else {
                        VStack(spacing: 0) {
                            ScrollView {
                                homeDetails.frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16).padding(.bottom, 6)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            // Como en el trayecto, la acción principal queda fija y siempre visible sobre el dock.
                            if trip != nil {
                                startTripButton
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .transition(homeTransition)
                            }
                        }
                        .transition(homeTransition)
                    }
                }
                .frame(height: visibleHeight, alignment: .top)
                .clipped()
                .contentShape(Rectangle())
                .background { AppDesign.glassPanel().ignoresSafeArea(.container, edges: .bottom) }
                // Como en Apple Maps, el panel se queda detrás del teclado; los resultados van bajo la barra de búsqueda.
                .ignoresSafeArea(.keyboard, edges: .bottom)
                }
                // La búsqueda va sobre el conjunto, no dentro del mapa: el mapa cambia su área segura con el panel
                // y el teclado, y eso separaba el fondo de la barra de su contenido.
                .overlay(alignment: .top) {
                    // Sin evitación automática del teclado: SwiftUI desplazaba el campo enfocado y el fondo de vidrio
                    // de la barra se quedaba atrás (se veía partida). La barra ya está arriba, lejos del teclado.
                    // Anclada arriba con su altura natural: si el teclado estira el contenedor, la barra no se centra
                    // (antes bajaba media altura de teclado y el vidrio se quedaba separado de su contenido).
                    if !travelling {
                        VStack(spacing: 0) {
                            homeSearch.fixedSize(horizontal: false, vertical: true).padding(14)
                            if let toast {
                                Label(toast, systemImage: "checkmark.circle.fill")
                                    .font(AppDesign.subtitle)
                                    .padding(.horizontal, 14).frame(minHeight: 40)
                                    .appSearchSurface()
                                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                                    .accessibilityIdentifier("home-toast")
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                        .transition(homeTransition)
                    }
                    else if restoredNotice != nil { restoredBanner.transition(homeTransition) }
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
            // El teclado no encoge el mapa: así no salta ni se aleja al abrir la búsqueda.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .animation(homeMotion, value: travelling)
            .animation(homeMotion, value: destination != nil)
            .animation(homeMotion, value: trip != nil)
            .animation(homeMotion, value: working)
        }
        .tint(AppDesign.primaryInk)
        .onAppear {
            restoreTrip()
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--ui-testing") { return }
            #endif
            location.request(continuously: true)
            if !useCurrentOrigin && origin != nil && destination != nil && trip == nil { calculate() }
        }
        .onChange(of: travelling) { _, active in homeTripActive?.wrappedValue = active }
        // Al volver a la app se pide una ubicación nueva y, sin destino, el mapa vuelve a centrarse en ti.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, !travelling else { return }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") { return }
            #endif
            centeredOnLocation = destination != nil
            location.request(continuously: true)
        }
        .onChange(of: mapReady) { _, ready in
            if ready, !travelling, destination == nil, let point = location.point { centerHome(on: point, close: true) }
        }
        .onReceive(requests.objectWillChange) { _ in Task { @MainActor in handleRequests() } }
        .task { handleRequests() }
        .task(id: catalog.version) {
            // Prepara la red en segundo plano: la primera búsqueda ya no espera ese cálculo.
            guard catalog.readyForDistribution else { return }
            let services = currentNetwork().services
            await Task.detached(priority: .utility) { RouteAccess.warm(services) }.value
        }
        .onChange(of: destinationName) { _, _ in rememberDestination() }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: homePanelHeight)
        .sensoryFeedback(.selection, trigger: destination)
        .sensoryFeedback(.success, trigger: trip != nil) { _, ready in ready }
        .sensoryFeedback(.warning, trigger: message) { _, now in !now.isEmpty }
        .onChange(of: catalog.version, initial: true) { _, _ in
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--capture-catalog"), origin == nil, destination == nil,
               let line = catalog.features.first(where: { $0.kind == .route })?.geometry.lines.first, line.count > 2 {
                useCurrentOrigin = false
                origin = line[Int(Double(line.count - 1) * 0.2)].point
                destination = line[Int(Double(line.count - 1) * 0.6)].point
                originName = "Punto de origen"
                destinationName = "Punto de destino"
            }
            if ProcessInfo.processInfo.arguments.contains("--capture-catalog") { resolveCaptureNames() }
            #endif
            if origin != nil && destination != nil && trip == nil && !working { calculate() }
        }
        .onChange(of: location.point) { _, point in
            guard let point else {
                if useCurrentOrigin && !travelling { invalidate(); origin = nil; originName = "" }
                return
            }
            if !centeredOnLocation {
                centeredOnLocation = true
                if !travelling && destination == nil { centerHome(on: point, close: true) }
            }
            if useCurrentOrigin, origin == nil {
                origin = point
                originName = "Mi ubicación"
                if destination != nil { calculate() }
            }
        }
        .onDisappear {
            location.cancel()
            homeMapTap?.cancel()
            cancelPlaceLookup()
            searchDelay?.cancel()
            search?.cancel()
            if !travelling { invalidate() }
        }
    }

    private func resizeHomePanel(up: Bool, canExpand: Bool) {
        withAnimation(reduceMotion ? nil : AppDesign.navigationMotion) {
            let next = homePanelHeight.moved(up: up)
            homePanelHeight = next == .expanded && !canExpand ? .regular : next
            homePanelDrag = 0
        }
    }

    private var homeSearch: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                let placeholder = savingPlace.map { $0 == .home ? "Busca tu casa" : "Busca tu trabajo" }
                    ?? (selectingOrigin ? "Buscar origen" : "Buscar destino")
                TextField(placeholder, text: $query, prompt: Text(placeholder).foregroundStyle(AppDesign.secondaryInk))
                    .frame(minHeight: 44)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { findPlaces() }
                    .accessibilityIdentifier("trip-place-search")
                if searchExpanded {
                    Button("Cerrar", systemImage: "xmark") {
                        searchFocused = false
                        searchExpanded = false
                        selectingOrigin = false
                        savingPlace = nil
                        query = ""
                    }
                    .buttonStyle(AppIconButtonStyle())
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
            .onTapGesture { searchFocused = true }
            // La barra lleva su propio vidrio de tamaño fijo (como en Rutas). Antes el vidrio envolvía también los
            // resultados y, al cambiar de alto con el teclado abierto, se separaba de su contenido.
            .appSearchSurface()
            if searchExpanded && (!places.isEmpty || !searchMessage.isEmpty || searchingPlaces || showsSearchShortcuts) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if searchingPlaces {
                            AppLoadingView(title: "Buscando lugares…", symbol: "magnifyingglass", compact: true).padding(.vertical, 8)
                        }
                        if !searchMessage.isEmpty {
                            Text(searchMessage).font(AppDesign.explanation).foregroundStyle(AppDesign.secondaryInk)
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                        }
                        if showsSearchShortcuts {
                            // Sin texto aún: atajos como en Apple Maps (tu ubicación al elegir origen y los recientes).
                            if selectingOrigin, let current = location.point {
                                searchRow(icon: .navigation, title: "Mi ubicación", subtitle: nil, distance: nil,
                                          identifier: "trip-place-current") {
                                    useCurrentOrigin = true
                                    searchFocused = false
                                    searchExpanded = false
                                    selectingOrigin = false
                                    invalidate()
                                    origin = current
                                    originName = "Mi ubicación"
                                    if destination != nil { calculate() }
                                }
                            }
                            ForEach(Array(recents.prefix(4).enumerated()), id: \.element.id) { row in
                                searchRow(icon: .pin, title: row.element.name, subtitle: "Reciente",
                                          distance: distanceText(to: row.element.point), identifier: "trip-recent-\(row.offset)") {
                                    chooseHomePoint(row.element.point, name: row.element.name)
                                }
                            }
                        }
                        ForEach(Array(places.prefix(8).enumerated()), id: \.offset) { row in
                            let item = row.element
                            let coordinate = item.placemark.coordinate
                            let point = GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)
                            searchRow(icon: .pin, title: item.name ?? "Lugar",
                                      subtitle: item.placemark.title.flatMap { $0 == item.name ? nil : $0 },
                                      distance: distanceText(to: point), identifier: "trip-place-\(row.offset)") {
                                destinationDetail = item.placemark.title.flatMap { $0 == item.name ? nil : $0 }
                                chooseHomePoint(point, name: item.name ?? "Punto en el mapa")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                }
                .frame(height: min(300, CGFloat(max(1, searchRowCount)) * 62 + 12))
                .scrollBounceBehavior(.basedOnSize)
                // Resultados en su propia tarjeta sólida bajo la barra, como en Apple Maps.
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .transition(.opacity)
            }
        }
        .foregroundStyle(.primary)
        .animation(homeMotion, value: searchExpanded)
        .onChange(of: searchFocused) { _, focused in if focused { searchExpanded = true } }
        .onChange(of: query) { _, value in
            searchDelay?.cancel()
            search?.cancel()
            searchGeneration = UUID()
            places = []
            searchMessage = ""
            searchingPlaces = false
            guard searchExpanded, value.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return }
            searchDelay = Task {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                if searchExpanded { findPlaces(dismissKeyboard: false) }
            }
        }
    }

    private var showsSearchShortcuts: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && places.isEmpty && !searchingPlaces
            && (!recents.isEmpty || (selectingOrigin && location.point != nil))
    }

    private var searchRowCount: Int {
        if showsSearchShortcuts { return min(4, recents.count) + (selectingOrigin && location.point != nil ? 1 : 0) }
        return max(places.prefix(8).count, searchingPlaces || !searchMessage.isEmpty ? 1 : 0)
    }

    private func distanceText(to point: GeoPoint) -> String? {
        location.point.map { WalkingFormat.distance($0.distance(to: point)) }
    }

    /// Fila de resultado: icono propio en círculo, nombre, dirección en una línea y distancia a ti.
    private func searchRow(icon: AppIcon, title: String, subtitle: String?, distance: String?,
                           identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                AppResultIcon(icon: icon, tint: AppDesign.primaryInk,
                              fill: AppDesign.selectionFill)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(AppDesign.subtitle).foregroundStyle(.primary).lineLimit(2)
                    if let subtitle {
                        Text(subtitle).font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let distance {
                    Text(distance).font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk).monospacedDigit()
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(AppPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private var homeDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let destination {
                AppPanelHeading(title: "Tu trayecto") {
                    Button("Quitar destino", systemImage: "xmark") {
                        invalidate()
                        cancelPlaceLookup()
                        homeFeature = nil
                        self.destination = nil
                        destinationName = ""
                        homePanelHeight = .regular
                        selectingOrigin = false
                        query = ""
                        searchFocused = false
                        searchExpanded = false
                        homeStagesExpanded = false
                        requiredRouteID = nil
                        requiredRouteName = nil
                    }
                    .buttonStyle(AppIconButtonStyle())
                }
                VStack(spacing: 0) {
                    Button {
                        selectingOrigin = true
                        searchExpanded = true
                        query = ""
                        searchFocused = true
                    } label: {
                        endpointRow(originName.isEmpty ? "Elegir origen" : originName,
                                    caption: "Origen", symbol: "location.fill", editable: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(originName.isEmpty ? "Elegir origen" : "Cambiar origen: " + originName)
                    Divider().padding(.leading, 52)
                    endpointRow(destinationName, caption: "Destino", symbol: "mappin", editable: false)
                        .accessibilityIdentifier("home-destination")
                }
                .padding(.horizontal, 10)
                .appCard()

                saveDestinationRow(destination)
                if let requiredRouteName { requiredRouteChip(requiredRouteName) }
                if !useCurrentOrigin, let current = location.point, current != destination {
                    Button("Usar mi ubicación") {
                        useCurrentOrigin = true
                        cancelPlaceLookup()
                        invalidate()
                        origin = current
                        originName = "Mi ubicación"
                        calculate()
                    }.frame(minHeight: 44)
                }
                if working {
                    AppLoadingView(title: "Calculando itinerario…")
                        .transition(homeTransition)
                }
                if !message.isEmpty {
                    Text(message).accessibilityIdentifier("trip-status")
                    if canRetry { Button("Volver a calcular", action: calculate).frame(minHeight: 44) }
                }
                if let trip {
                    homeItineraryCard(trip)
                        .transition(homeTransition)
                    departureRow
                    itineraryOptions(current: trip)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Etapas").font(AppDesign.subtitle).foregroundStyle(AppDesign.secondaryInk)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(Array(trip.legs.enumerated()), id: \.offset) { row in
                            tripLegCard(row.element, index: row.offset, total: trip.legs.count)
                        }
                    }
                    .padding(.top, 4)
                }
            } else {
                if let requiredRouteName { requiredRouteChip(requiredRouteName) }
                savedPlacesRow
                if recents.isEmpty {
                    Text("Elige un destino en el mapa o búscalo arriba.")
                        .font(AppDesign.explanation)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 4)
                } else {
                    recentList
                }
            }
        }
    }

    /// Nombre corto de las rutas del viaje («CUIT», «R1 + CAM»).
    static func routeLabel(_ trip: PlannedTrip) -> String? {
        let names = trip.legs.compactMap { leg -> String? in
            if case .ride(let service, _) = leg { return service.shortName.count <= 12 ? service.shortName : nil }
            return nil
        }
        return names.isEmpty ? nil : names.joined(separator: " + ")
    }

    private func showToast(_ text: String) {
        withAnimation(homeMotion) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(homeMotion) { if toast == text { toast = nil } }
        }
    }

    /// «Guardar como Casa / Trabajo» visible bajo el destino (antes un ⊕ difícil de entender).
    @ViewBuilder private func saveDestinationRow(_ point: GeoPoint) -> some View {
        let saved = savedPlaces
        let missing = SavedPlaceKind.allCases.filter { kind in
            saved[kind].map { $0.point.distance(to: point) > 60 } ?? true
        }
        if !travelling, !missing.isEmpty, !SavedPlaceKind.allCases.contains(where: { $0.title == destinationName }) {
            HStack(spacing: 8) {
                ForEach(missing) { kind in
                    Button {
                        savedPlacesData = SavedPlaces.setting(SavedPlace(name: destinationName, latitude: point.latitude,
                                                                         longitude: point.longitude), for: kind, in: savedPlacesData)
                        showToast(kind == .home ? "Casa guardada" : "Trabajo guardado")
                    } label: {
                        Label("Guardar como " + kind.title, systemImage: kind.symbol)
                            .font(AppDesign.note.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .background(AppDesign.selectionFill, in: Capsule())
                    }
                    .buttonStyle(AppPressStyle())
                    .foregroundStyle(AppDesign.primaryInk)
                    .accessibilityIdentifier("home-save-" + kind.rawValue)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var departureDate: Date? { departureDelay == 0 ? nil : Date().addingTimeInterval(Double(departureDelay * 60)) }

    private var savedPlaces: [SavedPlaceKind: SavedPlace] { SavedPlaces.decode(savedPlacesData) }

    /// Casa y Trabajo a un toque; si aún no están, el toque abre la búsqueda para guardarlos.
    private var savedPlacesRow: some View {
        HStack(spacing: 10) {
            ForEach(SavedPlaceKind.allCases) { kind in
                let place = savedPlaces[kind]
                Button {
                    if let place {
                        destinationDetail = nil
                        chooseHomePoint(place.point, name: kind.title)
                    } else {
                        savingPlace = kind
                        searchExpanded = true
                        searchFocused = true
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: kind.symbol)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AppDesign.primaryInk)
                            .frame(width: 34, height: 34)
                            .background(AppDesign.selectionFill, in: Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.title).font(AppDesign.subtitle).foregroundStyle(.primary)
                            Text(place.flatMap { distanceText(to: $0.point) } ?? (place == nil ? "Agregar" : " "))
                                .font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .appCard()
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(AppPressStyle())
                .accessibilityLabel(place == nil ? "Agregar " + kind.title : "Ir a " + kind.title)
                .accessibilityIdentifier("home-place-" + kind.rawValue)
                .contextMenu {
                    if place != nil {
                        Button("Cambiar " + kind.title, systemImage: "pencil") {
                            savingPlace = kind; searchExpanded = true; searchFocused = true
                        }
                        Button("Quitar " + kind.title, systemImage: "trash", role: .destructive) {
                            savedPlacesData = SavedPlaces.setting(nil, for: kind, in: savedPlacesData)
                        }
                    }
                }
            }
        }
    }

    /// Aviso de «Ir con esta ruta»: el próximo viaje se calcula usando esa ruta.
    private func requiredRouteChip(_ name: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bus.fill").foregroundStyle(.white)
                .frame(width: 30, height: 30).background(AppDesign.primary, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text("Con la ruta").font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                Text(name).font(AppDesign.subtitle).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Quitar ruta", systemImage: "xmark") {
                requiredRouteID = nil
                requiredRouteName = nil
                if destination != nil { invalidate(); calculate() }
            }
            .buttonStyle(AppIconButtonStyle())
            .foregroundStyle(AppDesign.secondaryInk)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .appCard(selected: true)
        .accessibilityIdentifier("home-required-route")
    }

    /// Opciones lado a lado (como en Apple Maps): recomendada, alternativa y a pie, con minutos, caminata y pasaje.
    @ViewBuilder private func itineraryOptions(current: PlannedTrip) -> some View {
        let options: [(title: String, trip: PlannedTrip)] = [
            recommended.map { ("Recomendada", $0) },
            alternative.map { (Self.routeLabel($0) ?? "Otra ruta", $0) },
            walkOnly.map { ("A pie", $0) },
        ].compactMap { $0 }
        if options.count > 1 || searchingAlternative {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(options.enumerated()), id: \.offset) { item in
                        let option = item.element
                        let selected = WalkingFormat.sameText(option.trip.summary, current.summary)
                            && option.trip.duration == current.duration && option.trip.legs.count == current.legs.count
                        Button {
                            showingAlternative = option.title != "Recomendada"
                            chooseItinerary(option.trip)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.title).font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                                Text(option.trip.duration.map { WalkingFormat.minutes($0) } ?? "—")
                                    .font(AppDesign.type(19, relativeTo: .title3, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text([option.trip.walkingMeters >= 1 ? WalkingFormat.distance(option.trip.walkingMeters) + " a pie" : nil,
                                      option.trip.fare.map(Fare.text)].compactMap { $0 }.joined(separator: " · "))
                                    .font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                                    .lineLimit(1)
                            }
                            .padding(12)
                            .frame(minWidth: 116, alignment: .leading)
                            .appCard(selected: selected)
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(selected ? AppDesign.accent : .clear, lineWidth: 2)
                            }
                        }
                        .buttonStyle(AppPressStyle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("trip-option-\(item.offset)")
                    }
                    // Lugar reservado mientras se busca otra ruta: el panel no salta cuando aparece.
                    if searchingAlternative && alternative == nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Otra ruta").font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                            ProgressView().controlSize(.small).frame(height: 26)
                            Text("Buscando…").font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                        }
                        .padding(12)
                        .frame(minWidth: 116, alignment: .leading)
                        .appCard()
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .scrollClipDisabled()
            .transition(homeTransition)
        }
    }

    /// «Salir ahora» o más tarde: cambia la llegada y los horarios que se consideran.
    private var departureRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock").foregroundStyle(AppDesign.primaryInk).accessibilityHidden(true)
            Text("Salida").font(AppDesign.subtitle)
            Spacer(minLength: 0)
            Menu {
                ForEach([0, 15, 30, 60, 120], id: \.self) { minutes in
                    Button(minutes == 0 ? "Ahora" : "En " + WalkingFormat.minutes(Double(minutes * 60))) {
                        guard departureDelay != minutes else { return }
                        departureDelay = minutes
                        invalidate()
                        calculate()
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(departureDelay == 0 ? "Ahora" : WalkingFormat.arrival(after: Double(departureDelay * 60)))
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                }
                .font(AppDesign.subtitle)
                .foregroundStyle(AppDesign.primaryInk)
                .frame(minHeight: 44)
            }
            .accessibilityLabel("Hora de salida")
            .accessibilityIdentifier("trip-departure")
        }
        .padding(.horizontal, 14)
        .appCard()
    }

    /// Opción de caminar todo el camino (si está a menos de 6 km), para comparar con el transporte.
    private func findWalking(origin: GeoPoint, destination: GeoPoint) {
        guard origin.distance(to: destination) < 6000 else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { return }
        #endif
        Task {
            guard let route = try? await AppleTripWalkingProvider().route(from: origin, to: destination),
                  self.origin == origin, self.destination == destination, trip != nil else { return }
            walkOnly = PlannedTrip(catalogVersion: catalog.version, legs: [.walk(from: origin, to: destination, route: route)],
                                   transfers: 0, walkingMeters: route.length, exceedsPreferences: route.length > 800)
            if recommended == nil, let trip { recommended = trip }
        }
    }

    /// Pedidos de Siri, el widget, enlaces y «Ir con esta ruta».
    private func handleRequests() {
        if let kind = requests.place {
            requests.place = nil
            if let place = savedPlaces[kind] {
                destinationDetail = nil
                chooseHomePoint(place.point, name: kind.title)
            } else {
                savingPlace = kind
                searchExpanded = true
                searchFocused = true
                searchMessage = "Busca tu " + kind.title.lowercased() + " para guardarla."
            }
        }
        if requests.search {
            requests.search = false
            searchExpanded = true
            searchFocused = true
        }
        if let route = requests.route {
            requests.route = nil
            requiredRouteID = route.id
            requiredRouteName = route.name
            if destination != nil {
                invalidate()
                calculate()
            } else {
                searchExpanded = true
                searchFocused = true
            }
        }
    }

    private var recents: [RecentDestination] {
        #if DEBUG
        // Las pruebas de interfaz solo ven recientes cuando los piden, para no depender del orden de ejecución.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing") && !arguments.contains("--recents") { return [] }
        #endif
        return RecentDestinations.decode(recentData).filter { !["Casa", "Trabajo"].contains($0.name) }
    }

    /// Destinos recientes: el atajo principal del panel cuando aún no hay destino.
    /// Título centrado como «Tu trayecto» y filas iguales a las de la búsqueda, juntas en una tarjeta.
    private var recentList: some View {
        VStack(spacing: 10) {
            AppPanelHeading(title: "Recientes") {
                Button("Borrar recientes", systemImage: "trash") {
                    withAnimation(homeMotion) { recentData = Data() }
                }
                .buttonStyle(AppIconButtonStyle())
                .foregroundStyle(AppDesign.secondaryInk)
                .accessibilityIdentifier("home-recents-clear")
            }
            VStack(spacing: 0) {
                ForEach(Array(recents.enumerated()), id: \.element.id) { row in
                    if row.offset > 0 { Divider().padding(.leading, 58) }
                    searchRow(icon: .pin, title: row.element.name, subtitle: row.element.detail,
                              distance: distanceText(to: row.element.point), identifier: "home-recent-\(row.offset)") {
                        destinationDetail = row.element.detail
                        chooseHomePoint(row.element.point, name: row.element.name)
                    }
                    .accessibilityLabel("Ir a " + row.element.name)
                    .contextMenu {
                        Button("Quitar de recientes", systemImage: "trash", role: .destructive) {
                            withAnimation(homeMotion) { recentData = RecentDestinations.removing(row.element, from: recentData) }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .appCard()
        }
        .transition(homeTransition)
    }

    /// Si había un viaje en curso al cerrarse la app, se retoma en la misma etapa.
    private func restoreTrip() {
        // Solo al abrir la app: si Inicio vuelve a aparecer después, nunca se retoma un viaje por sorpresa.
        guard !Self.restoreAttempted else { return }
        Self.restoreAttempted = true
        guard trip == nil, !travelling else { return }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing") && !arguments.contains("--restore-trip") { return }
        #endif
        guard let snapshot = TripSnapshot.load() else { return }
        let restored = snapshot.restoredTrip
        func start(_ leg: TripLeg) -> GeoPoint? {
            switch leg {
            case .walk(let from, _, _): from
            case .ride(_, let stops): stops.first?.point
            }
        }
        func end(_ leg: TripLeg) -> GeoPoint? {
            switch leg {
            case .walk(_, let to, _): to
            case .ride(_, let stops): stops.last?.point
            }
        }
        useCurrentOrigin = false
        origin = restored.legs.first.flatMap(start)
        destination = restored.legs.last.flatMap(end)
        originName = "Origen"
        destinationName = snapshot.destinationName
        resumeSnapshot = snapshot
        trip = restored
        travelling = true
        restoredNotice = "Retomamos tu viaje a " + snapshot.destinationName
        if let origin, let destination { showTrip(restored, origin: origin, destination: destination) }
    }

    @MainActor private static var restoreAttempted = false

    /// Aviso de viaje retomado, arriba del mapa: se puede terminar ahí mismo o se oculta solo.
    private var restoredBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.forward.circle.fill").foregroundStyle(AppDesign.primaryInk)
            Text(restoredNotice ?? "").font(AppDesign.subtitle).lineLimit(2)
            Spacer(minLength: 4)
            Button("Terminar") {
                restoredNotice = nil
                travelling = false
                invalidate()
                destination = nil
                destinationName = ""
                resumeSnapshot = nil
                useCurrentOrigin = true
                origin = location.point
                originName = location.point == nil ? "" : "Mi ubicación"
                TripSnapshot.clear()
            }
            .font(AppDesign.subtitle)
            .accessibilityIdentifier("trip-restored-end")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
        .appSearchSurface()
        .padding(14)
        .accessibilityIdentifier("trip-restored")
        .task {
            try? await Task.sleep(for: .seconds(8))
            withAnimation(homeMotion) { restoredNotice = nil }
        }
    }

    private func rememberDestination() {
        // Casa y Trabajo ya tienen su atajo: no se repiten en Recientes.
        guard let destination, !travelling,
              !["", "Buscando dirección…", "Ubicación sin dirección", "Punto de destino", "Casa", "Trabajo"].contains(destinationName) else { return }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing") && !arguments.contains("--recents") { return }
        #endif
        recentData = RecentDestinations.adding(
            RecentDestination(name: destinationName, latitude: destination.latitude, longitude: destination.longitude,
                              detail: destinationDetail),
            to: recentData)
    }

    private func endpointRow(_ title: String, caption: String, symbol: String, editable: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(AppDesign.primaryInk)
                .frame(width: 32, height: 32)
                .background(AppDesign.selectionFill, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(caption).font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                Text(title).font(AppDesign.subtitle)
                    .foregroundStyle(editable && originName.isEmpty ? AppDesign.primaryInk : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if editable { Image(systemName: "pencil").foregroundStyle(AppDesign.secondaryInk).accessibilityHidden(true) }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func homeItineraryCard(_ trip: PlannedTrip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(trip.duration.map { WalkingFormat.minutes($0) } ?? "Itinerario")
                    .font(AppDesign.type(24, relativeTo: .title, weight: .semibold))
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("trip-result")
                if let seconds = trip.duration {
                    TimelineView(.everyMinute) { context in
                        Text("Llegada " + WalkingFormat.arrival(after: seconds + Double(departureDelay * 60), from: context.date))
                            .font(AppDesign.explanation).foregroundStyle(AppDesign.secondaryInk)
                    }
                }
            }
            TripLegChips(legs: trip.legs)
            Text(trip.summary).font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
            if trip.walkingMeters > 1500, let walkOnly, walkOnly.legs.count == 1,
               let walkTime = walkOnly.duration, let tripTime = trip.duration, walkTime <= tripTime + 600 {
                Label {
                    Text("Caminar todo el camino toma " + WalkingFormat.minutes(walkTime) + ".").foregroundStyle(AppDesign.secondaryInk)
                } icon: {
                    Image(systemName: "figure.walk").foregroundStyle(AppNoticeTone.caution.accent)
                }
                .font(AppDesign.note)
            }
            if let notice = trip.scheduleNotice(at: departureDate ?? Date()) {
                Label {
                    Text(notice).foregroundStyle(AppDesign.secondaryInk)
                } icon: {
                    Image(systemName: "clock.badge.exclamationmark").foregroundStyle(AppNoticeTone.caution.accent)
                }
                .font(AppDesign.note)
                .accessibilityIdentifier("trip-schedule")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
        .animation(homeMotion, value: trip.duration)
    }

    private var startTripButton: some View {
        TripActionButton("Iniciar viaje", fullWidth: true) {
            searchFocused = false
            alternativeTask?.cancel()
            selectedLegIndex = nil
            travelling = true
        }
        .buttonStyle(AppActionStyle())
        .accessibilityIdentifier("trip-begin")
    }

    private func cancelPlaceLookup() {
        placeLookup?.cancel()
        geocoder.cancelGeocode()
    }

    private func markHomeCoordinate(_ coordinate: CLLocationCoordinate2D, label: String? = nil) {
        let pickingOrigin = selectingOrigin
        let point = GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let knownName = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        chooseHomePoint(point, name: knownName.flatMap { $0.isEmpty ? nil : $0 } ?? "Buscando dirección…")
        guard knownName == nil || knownName == "" else { return }
        placeLookup = Task {
            let place = try? await geocoder.reverseGeocodeLocation(
                CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            ).first
            guard !Task.isCancelled else { return }
            let street = [place?.thoroughfare, place?.subThoroughfare].compactMap { $0 }.joined(separator: " ")
            let name = street.isEmpty ? (place?.subLocality ?? place?.locality ?? "Ubicación sin dirección") : street
            if pickingOrigin, origin == point { originName = name }
            if !pickingOrigin, destination == point { destinationName = name }
        }
    }

    #if DEBUG
    /// Las capturas parten de puntos del catálogo; muestra la dirección real en lugar del rótulo provisional.
    private func resolveCaptureNames() {
        guard let origin, let destination,
              originName == "Punto de origen" || destinationName == "Punto de destino" else { return }
        Task {
            let lookup = CLGeocoder()
            for (point, isOrigin) in [(origin, true), (destination, false)] {
                guard let place = try? await lookup.reverseGeocodeLocation(
                    CLLocation(latitude: point.latitude, longitude: point.longitude)
                ).first else { continue }
                let street = [place.thoroughfare, place.subThoroughfare].compactMap { $0 }.joined(separator: " ")
                guard let name = street.isEmpty ? (place.subLocality ?? place.locality) : street else { continue }
                if isOrigin, self.origin == point, originName == "Punto de origen" { originName = name }
                if !isOrigin, self.destination == point, destinationName == "Punto de destino" { destinationName = name }
            }
        }
    }
    #endif

    /// `close` acerca a nivel de calle (tu ubicación); sin él se ve el barrio alrededor del punto.
    private func centerHome(on point: GeoPoint, close: Bool = false) {
        let span = close ? MKCoordinateSpan(latitudeDelta: 0.006, longitudeDelta: 0.0075)
                         : MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.015)
        withAnimation(homeMotion) {
            camera = .region(.init(center: .init(latitude: point.latitude, longitude: point.longitude), span: span))
        }
    }

    private func chooseHomePoint(_ point: GeoPoint, name: String) {
        if let kind = savingPlace {
            // Solo se guarda el lugar: no se planea un viaje hacia él.
            savingPlace = nil
            savedPlacesData = SavedPlaces.setting(SavedPlace(name: name, latitude: point.latitude, longitude: point.longitude),
                                                  for: kind, in: savedPlacesData)
            search?.cancel()
            searchFocused = false
            searchExpanded = false
            query = ""
            places = []
            searchMessage = ""
            showToast(kind == .home ? "Casa guardada" : "Trabajo guardado")
            return
        }
        let pickingOrigin = selectingOrigin
        cancelPlaceLookup()
        invalidate()
        homeStagesExpanded = false
        search?.cancel()
        searchGeneration = UUID()
        searchFocused = false
        searchExpanded = false
        selectingOrigin = false
        query = ""
        places = []
        if pickingOrigin {
            useCurrentOrigin = false
            origin = point
            originName = name
        } else {
            destination = point
            destinationName = name
            if useCurrentOrigin {
                origin = location.point
                originName = origin == nil ? "" : "Mi ubicación"
            }
        }
        homePanelHeight = .regular
        centerHome(on: point)
        if origin != nil && destination != nil { calculate() }
    }

    private func chooseItinerary(_ itinerary: PlannedTrip) {
        guard let origin, let destination else { return }
        trip = itinerary
        selectedLegIndex = nil
        showTrip(itinerary, origin: origin, destination: destination)
    }

    private func tripLegCard(_ leg: TripLeg, index: Int, total: Int) -> some View {
        Button {
            selectedLegIndex = selectedLegIndex == index ? nil : index
            if selectedLegIndex != nil { showLeg(leg) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                TripLegIcon(leg: leg)
                VStack(alignment: .leading, spacing: 2) {
                    switch leg {
                    case .walk(_, _, let route):
                        Text("Camina \(WalkingFormat.distance(route.length))").font(AppDesign.subtitle)
                        Text(index == total - 1 ? "Hasta tu destino" : "Hasta la parada").font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                    case .ride(let service, let stops):
                        Text(service.name).font(AppDesign.subtitle).fixedSize(horizontal: false, vertical: true)
                        Text(stops.first?.suggested == true ? "Subida y bajada sugeridas" : "\(stops.first?.name ?? "") → \(stops.last?.name ?? "")")
                            .font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
                    }
                }
                Spacer(minLength: 0)
                // Con la espera en parada, las etapas suman lo mismo que el total del itinerario.
                if let seconds = leg.duration {
                    Text(WalkingFormat.minutes(seconds + leg.wait)).font(AppDesign.subtitle).foregroundStyle(AppDesign.secondaryInk)
                        .accessibilityLabel(WalkingFormat.minutes(seconds + leg.wait) + (leg.isWalk ? "" : ", con espera"))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .appCard(selected: selectedLegIndex == index)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(AppPressStyle())
        .accessibilityHint("Muestra la etapa en el mapa")
        .accessibilityAddTraits(selectedLegIndex == index ? .isSelected : [])
        .accessibilityIdentifier("trip-show-leg-\(index)")
    }

    private func estimatedDuration(_ trip: PlannedTrip) -> TimeInterval? { trip.duration }

    @MapContentBuilder private var mapContents: some MapContent {

        if let origin, !useCurrentOrigin || travelling {
            Marker("Origen", systemImage: "a.circle.fill", coordinate: .init(latitude: origin.latitude, longitude: origin.longitude))
                .tint(.blue)
        }
        if let destination {
            Marker("Destino", systemImage: "b.circle.fill", coordinate: .init(latitude: destination.latitude, longitude: destination.longitude))
                .tint(colorScheme == .dark ? .indigo : .black)
        }
        if let trip {
            let overlays = overlayCache.overlays(for: trip)
            // Durante el viaje el tiempo ya está en el panel; el rótulo taparía paradas.
            if !travelling, let middle = overlayCache.badge {
                Annotation("Recorrido", coordinate: middle, anchor: .bottom) {
                    MapRouteBadge(title: estimatedDuration(trip).map { WalkingFormat.duration($0, arrived: false) } ?? "Recorrido",
                                  detail: nil)
                }
                .annotationTitles(.hidden)
            }
            ForEach(overlays, id: \.index) { overlay in
                let emphasis = selectedLegIndex == nil || selectedLegIndex == overlay.index ? 1.0 : 0.4
                let selected = selectedLegIndex == overlay.index
                if overlay.walk {
                    if overlay.coordinates.count > 1 {
                        MapPolyline(coordinates: overlay.coordinates)
                            .stroke(.white.opacity(emphasis), style: StrokeStyle(lineWidth: selected ? 11 : 9, lineCap: .round, dash: [0.1, 12]))
                        MapPolyline(coordinates: overlay.coordinates)
                            .stroke(.blue.opacity(emphasis), style: StrokeStyle(lineWidth: selected ? 8 : 6, lineCap: .round, dash: [0.1, 12]))
                    }
                } else {
                    if overlay.coordinates.count > 1 {
                        MapPolyline(coordinates: overlay.coordinates)
                            .stroke(.white.opacity(emphasis), style: StrokeStyle(lineWidth: selected ? 11 : 9, lineCap: .round, lineJoin: .round))
                        MapPolyline(coordinates: overlay.coordinates)
                            .stroke(AppDesign.routeInk.opacity(emphasis), style: StrokeStyle(lineWidth: selected ? 8 : 6, lineCap: .round, lineJoin: .round))
                    } else {
                        ForEach(Array(overlay.fallback.enumerated()), id: \.offset) { part in
                            if part.element.count > 1 {
                                MapPolyline(coordinates: part.element).stroke(.gray, lineWidth: 3)
                            }
                        }
                    }
                    if let stop = overlay.boarding, origin.map({ stop.point.distance(to: $0) > 60 }) ?? true {
                        Annotation(stop.suggested ? "Subida" : "Sube en " + stop.name,
                                   coordinate: .init(latitude: stop.point.latitude, longitude: stop.point.longitude)) {
                            TransitStopDot(symbol: "bus.fill", fill: AppDesign.primary)
                        }
                        .annotationTitles(.hidden)
                    }
                    if let stop = overlay.alighting, destination.map({ stop.point.distance(to: $0) > 60 }) ?? true {
                        Annotation(stop.suggested ? "Bajada" : "Baja en " + stop.name,
                                   coordinate: .init(latitude: stop.point.latitude, longitude: stop.point.longitude)) {
                            TransitStopDot(symbol: "arrow.down", fill: AppDesign.routeInk)
                        }
                        .annotationTitles(.hidden)
                    }
                }
            }
        }
    }

    private func invalidate() {
        task?.cancel()
        alternativeTask?.cancel()
        recommended = nil
        alternative = nil
        walkOnly = nil
        searchingAlternative = false
        showingAlternative = false
        let cancelledPlanner = planner
        Task { await cancelledPlanner?.cancel() }
        planner = nil
        plannedVersion = nil
        trip = nil
        selectedLegIndex = nil
        paused = false
        canRetry = false
        canSearchAll = false
        working = false
        message = ""
    }

    private func findPlaces(dismissKeyboard: Bool = true) {
        searchDelay?.cancel()
        search?.cancel()
        search = nil
        searchingPlaces = false
        let token = UUID()
        searchGeneration = token
        let request = MKLocalSearch.Request()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { places = []; searchMessage = "Escribe el nombre de un lugar."; return }
        guard network.online else {
            places = []
            searchMessage = "Sin conexión. Toca el mapa para elegir el destino o busca en Rutas."
            return
        }
        places = []
        searchMessage = ""
        placeSearchFailed = false
        if dismissKeyboard { searchFocused = false }

        request.naturalLanguageQuery = text
        let center = location.point ?? GeoPoint(latitude: 32.53, longitude: -117)
        request.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
                                            span: MKCoordinateSpan(latitudeDelta: 0.25, longitudeDelta: 0.25))
        request.resultTypes = [.pointOfInterest, .address]
        let operation = MKLocalSearch(request: request)
        search = operation
        searchingPlaces = true
        operation.start { response, error in
            guard searchGeneration == token else { return }
            searchingPlaces = false
            search = nil
            placeSearchFailed = error != nil
            places = response?.mapItems ?? []
            searchMessage = error == nil ? (places.isEmpty ? "No se encontraron lugares." : "")
                : network.online ? "No se pudo buscar. Intenta de nuevo." : "Sin conexión. Toca el mapa para elegir el destino."
        }
    }

    private func showTrip(_ trip: PlannedTrip, origin: GeoPoint, destination: GeoPoint) {
        var points = [origin, destination]
        for leg in trip.legs {
            switch leg {
            case .walk(_, _, let route):
                points.append(contentsOf: route.points)
            case .ride(let service, let stops):
                points.append(contentsOf: service.section(through: stops) ?? service.geometry.flatMap { $0 })
                points.append(contentsOf: stops.map(\.point))
            }
        }
        showPoints(points)
    }

    private func showLeg(_ leg: TripLeg) {
        switch leg {
        case .walk(_, _, let route): showPoints(route.points)
        case .ride(let service, let stops):
            showPoints((service.section(through: stops) ?? service.geometry.flatMap { $0 }) + stops.map(\.point))
        }
    }

    private func showPoints(_ points: [GeoPoint]) {
        if let position = AppDesign.routeCamera(points, padding: 2.1) {
            withAnimation(homeMotion) { camera = position }
        }
    }

    private func calculate() {
        guard !working else { return }
        guard catalog.readyForDistribution else {
            message = "El catálogo aún no está disponible."
            return
        }
        guard let origin, let destination, origin != destination else {
            message = "Elige un destino distinto del origen."
            return
        }
        if planner == nil || (!paused && plannedVersion != catalog.version) {
            if plannedVersion != catalog.version { trip = nil }
            planner = TripPlanner(network: currentNetwork(), provider: AppleTripWalkingProvider(),
                                  preferences: .init(requiredRouteID: requiredRouteID, departure: departureDate),
                                  transferCache: transferCache)
            plannedVersion = catalog.version
        }
        guard let activePlanner = planner else { return }
        working = true
        canRetry = false
        message = ""
        task = Task {
            do {
                try Task.checkCancellation()
                let result = try await activePlanner.searchContinuously(from: origin, to: destination)
                guard !Task.isCancelled else { return }
                switch result {
                case .found(let result):
                    trip = result
                    paused = false
                    showTrip(result, origin: origin, destination: destination)
                    findAlternative(to: result, origin: origin, destination: destination)
                    findWalking(origin: origin, destination: destination)
                case .paused: paused = true; message = "La búsqueda necesita continuar."
                case .unavailable:
                    trip = nil
                    paused = false
                    canSearchAll = requiredRouteID != nil
                    message = canSearchAll ? "No se encontró un viaje que use esta ruta." : "No se encontró una conexión con los recorridos disponibles."
                }
            } catch TripPlanningError.tryAgainLater {
                guard !Task.isCancelled else { return }
                canRetry = true
                message = "No se pudo completar el cálculo en este momento."
            } catch {
                guard !Task.isCancelled else { return }
                canRetry = true
                message = "No se pudo calcular el viaje. Comprueba la conexión y vuelve a intentar."
            }
            working = false
        }
    }
    private func currentNetwork() -> TripNetwork {
        if let cachedNetwork, cachedNetwork.version == catalog.version { return cachedNetwork }
        let network = TripNetwork(catalog: catalog)
        cachedNetwork = network
        return network
    }

    private func findAlternative(to result: PlannedTrip, origin: GeoPoint, destination: GeoPoint) {
        let routeIDs = Set(result.legs.compactMap { leg -> String? in
            guard case .ride(let service, _) = leg else { return nil }
            return service.catalogRouteID ?? service.id
        })
        guard !routeIDs.isEmpty else { return }
        recommended = result
        alternativeTask?.cancel()
        searchingAlternative = true
        alternativeTask = Task {
            defer { if !Task.isCancelled { searchingAlternative = false } }
            // La misma red (ya preparada y en caché) sin las rutas del recomendado, a la misma hora de salida.
            let options = TripPlanner(network: currentNetwork(), provider: AppleTripWalkingProvider(),
                                      preferences: .init(departure: departureDate, excludedRouteIDs: routeIDs),
                                      transferCache: transferCache)
            if case .found(let candidate)? = try? await options.searchContinuously(
                from: origin, to: destination, timeout: .seconds(35)
            ), !Task.isCancelled, candidate.legs.contains(where: { if case .ride = $0 { return true }; return false }),
               // Solo si de verdad es distinta: otra ruta y no el mismo tiempo y caminata.
               Self.routeLabel(candidate) != Self.routeLabel(result),
               abs((candidate.duration ?? 0) - (result.duration ?? 0)) >= 60
                || abs(candidate.walkingMeters - result.walkingMeters) >= 100 {
                withAnimation(homeMotion) { alternative = candidate }
            }
        }
    }

}
