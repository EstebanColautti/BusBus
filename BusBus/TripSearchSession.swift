import Combine
import Foundation

/// Búsqueda de Inicio: el viaje recomendado, otra opción con rutas distintas y la opción a pie.
/// Antes vivía en `TripPlannerView` como una docena de `@State` y tareas sueltas; aquí se puede probar sin la vista
/// (el proveedor de caminatas se inyecta). La vista solo encuadra el mapa y anima lo que cambia.
@MainActor final class TripSearchSession: ObservableObject {
    @Published var trip: PlannedTrip?
    @Published var message = ""
    @Published var showingAlternative = false
    @Published private(set) var recommended: PlannedTrip?
    @Published private(set) var alternative: PlannedTrip?
    @Published private(set) var walkOnly: PlannedTrip?
    @Published private(set) var searchingAlternative = false
    @Published private(set) var working = false
    @Published private(set) var paused = false
    @Published private(set) var canRetry = false
    @Published private(set) var canSearchAll = false
    /// Caminatas del recomendado que se estimaron sin cupo en Apple Maps y se están confirmando.
    @Published private(set) var confirmingWalks = false

    private let makeProvider: () -> any TripWalkingProvider
    /// La opción a pie usa Apple Maps directamente; las pruebas de interfaz la omiten.
    private let walkOnlyEnabled: Bool
    private let transferCache = TripTransferCache()
    private var cachedNetwork: TripNetwork?
    private var planner: TripPlanner?
    private var plannedVersion: String?
    private var task: Task<Void, Never>?
    private var alternativeTask: Task<Void, Never>?
    private var walkTask: Task<Void, Never>?
    private var confirmTask: Task<Void, Never>?
    private let ledger: WalkRequestLedger
    /// Consulta vigente: lo que llega de una anterior se descarta.
    private var query: (origin: GeoPoint, destination: GeoPoint)?

    init(walkOnlyEnabled: Bool = true, ledger: WalkRequestLedger = .shared,
         makeProvider: @escaping () -> any TripWalkingProvider) {
        self.walkOnlyEnabled = walkOnlyEnabled
        self.ledger = ledger
        self.makeProvider = makeProvider
    }

    /// Red del catálogo, armada una vez por versión.
    func network(for catalog: RouteCatalog) -> TripNetwork {
        if let cachedNetwork, cachedNetwork.version == catalog.version { return cachedNetwork }
        let network = TripNetwork(catalog: catalog)
        cachedNetwork = network
        return network
    }

    /// Calcula el viaje. `onFound` encuadra el mapa; `animate` envuelve la llegada de la alternativa.
    func calculate(catalog: RouteCatalog, origin: GeoPoint?, destination: GeoPoint?, requiredRouteID: String?,
                   departure: Date?, animate: @escaping (@escaping () -> Void) -> Void = { $0() },
                   onFound: @escaping (PlannedTrip) -> Void = { _ in }) {
        guard !working else { return }
        guard catalog.readyForDistribution else {
            message = "El catálogo aún no está disponible."
            return
        }
        calculate(network: network(for: catalog), origin: origin, destination: destination, requiredRouteID: requiredRouteID,
                  departure: departure, animate: animate, onFound: onFound)
    }

    /// Lo mismo sobre una red ya armada (las pruebas la construyen sin catálogo).
    func calculate(network: TripNetwork, origin: GeoPoint?, destination: GeoPoint?, requiredRouteID: String?,
                   departure: Date?, animate: @escaping (@escaping () -> Void) -> Void = { $0() },
                   onFound: @escaping (PlannedTrip) -> Void = { _ in }) {
        guard !working else { return }
        guard let origin, let destination, origin != destination else {
            message = "Elige un destino distinto del origen."
            return
        }
        if planner == nil || (!paused && plannedVersion != network.version) {
            if plannedVersion != network.version { trip = nil }
            planner = TripPlanner(network: network, provider: makeProvider(),
                                  preferences: .init(requiredRouteID: requiredRouteID, departure: departure),
                                  transferCache: transferCache, ledger: ledger)
            plannedVersion = network.version
        }
        guard let activePlanner = planner else { return }
        query = (origin, destination)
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
                    onFound(result)
                    confirmWalks(result, origin: origin, destination: destination)
                    findAlternative(to: result, network: network, origin: origin, destination: destination,
                                    departure: departure, promotes: requiredRouteID == nil, animate: animate, onFound: onFound)
                    findWalking(catalogVersion: network.version, origin: origin, destination: destination)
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

    /// Descarta la búsqueda y sus opciones (otro origen, otro destino u otra ruta pedida).
    func invalidate() {
        // Sin nada que descartar no se publica nada: salir de Inicio ya no redibuja la pantalla oculta.
        guard planner != nil || query != nil || trip != nil || working || !message.isEmpty || walkOnly != nil else { return }
        task?.cancel()
        alternativeTask?.cancel()
        walkTask?.cancel()
        confirmTask?.cancel()
        confirmingWalks = false
        query = nil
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
        paused = false
        canRetry = false
        canSearchAll = false
        working = false
        message = ""
    }

    /// Al empezar el viaje: la búsqueda de otra opción ya no sirve y no debe ocupar el turno de caminatas.
    func stopAlternatives() {
        alternativeTask?.cancel()
        walkTask?.cancel()
        // El modo viaje pide la caminata real de cada tramo estimado al llegar a él.
        confirmTask?.cancel()
        confirmingWalks = false
    }

    /// Nombre corto de las rutas del viaje («CUIT», «R1 + CAM»).
    static func routeLabel(_ trip: PlannedTrip) -> String? {
        let names = trip.legs.compactMap { leg -> String? in
            if case .ride(let service, _) = leg { return service.shortName.count <= 12 ? service.shortName : nil }
            return nil
        }
        return names.isEmpty ? nil : names.joined(separator: " + ")
    }

    /// Solo se ofrece si de verdad es distinta: viaja en transporte, con otras rutas y no el mismo tiempo y caminata.
    static func isDistinctAlternative(_ candidate: PlannedTrip, to result: PlannedTrip) -> Bool {
        candidate.legs.contains(where: { if case .ride = $0 { return true }; return false })
            && routeLabel(candidate) != routeLabel(result)
            && (abs((candidate.duration ?? 0) - (result.duration ?? 0)) >= 60 || abs(candidate.walkingMeters - result.walkingMeters) >= 100)
    }

    /// La otra opción pasa a recomendada si llega al menos 5 min antes sin caminar más: el costo del planificador usa
    /// tiempos fijos y la duración mostrada los aprendidos y las caminatas medidas, así que a veces no coinciden.
    static func isClearlyFaster(_ candidate: PlannedTrip, than result: PlannedTrip) -> Bool {
        guard let fast = candidate.duration, let slow = result.duration else { return false }
        return fast <= slow - 300 && candidate.walkingMeters <= result.walkingMeters + 100
            && (!candidate.exceedsPreferences || result.exceedsPreferences)
    }

    private func findAlternative(to result: PlannedTrip, network: TripNetwork, origin: GeoPoint, destination: GeoPoint,
                                 departure: Date?, promotes: Bool, animate: @escaping (@escaping () -> Void) -> Void,
                                 onFound: @escaping (PlannedTrip) -> Void) {
        let routeIDs = Set(result.legs.compactMap { leg -> String? in
            guard case .ride(let service, _) = leg else { return nil }
            return service.catalogRouteID ?? service.id
        })
        guard !routeIDs.isEmpty else { return }
        recommended = result
        alternativeTask?.cancel()
        searchingAlternative = true
        // La misma red (ya preparada y en caché) sin las rutas del recomendado, a la misma hora de salida.
        let options = TripPlanner(network: network, provider: makeProvider(),
                                  preferences: .init(departure: departure, excludedRouteIDs: routeIDs),
                                  transferCache: transferCache, ledger: ledger)
        alternativeTask = Task {
            defer { if !Task.isCancelled { searchingAlternative = false } }
            if case .found(let candidate)? = try? await options.searchContinuously(from: origin, to: destination, timeout: .seconds(35)),
               !Task.isCancelled, Self.isDistinctAlternative(candidate, to: result) {
                let current = recommended ?? result
                guard promotes, Self.isClearlyFaster(candidate, than: current) else {
                    animate { self.alternative = candidate }
                    return
                }
                // Se intercambian: la más rápida queda como recomendada y sus caminatas estimadas se confirman.
                let viewing = !showingAlternative
                animate {
                    self.recommended = candidate
                    self.alternative = current
                    if viewing { self.trip = candidate }
                }
                if viewing { onFound(candidate) }
                confirmWalks(candidate, origin: origin, destination: destination)
            }
        }
    }

    /// Sin cupo en Apple Maps el planificador estima algunas caminatas para no detenerse hasta un minuto. Aquí se
    /// confirman de a una apenas vuelve a haber cupo; si una resulta imposible, se pide volver a calcular.
    private func confirmWalks(_ found: PlannedTrip, origin: GeoPoint, destination: GeoPoint) {
        confirmTask?.cancel()
        confirmingWalks = found.hasEstimatedWalks
        guard confirmingWalks else { return }
        let provider = makeProvider()
        confirmTask = Task {
            var current = found
            var attempts = 0
            defer { if !Task.isCancelled { confirmingWalks = false } }
            while let index = current.legs.firstIndex(where: { if case .walk(_, _, let route) = $0 { return route.estimated } else { return false } }) {
                guard case .walk(let from, let to, _) = current.legs[index] else { return }
                let wait = ledger.nextAvailable().timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                guard !Task.isCancelled, query?.origin == origin, query?.destination == destination else { return }
                let measured: WalkingRoute?
                do { measured = try await provider.route(from: from, to: to) }
                catch TripPlanningError.throttled { continue }
                catch {
                    // Sin conexión u otro fallo: se reintenta un par de veces; si no, queda la estimación y el modo
                    // viaje la pide al llegar a ese tramo.
                    attempts += 1
                    if attempts >= 3 || Task.isCancelled { return }
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    continue
                }
                guard !Task.isCancelled, query?.origin == origin, query?.destination == destination else { return }
                guard let measured, let fitted = measured.fitted(from: from, to: to) else {
                    canRetry = true
                    message = "Una caminata de este viaje no tiene paso a pie. Vuelve a calcular."
                    return
                }
                attempts = 0
                current = current.replacingWalk(at: index, with: fitted)
                if !showingAlternative { trip = current }
                if recommended != nil { recommended = current }
            }
        }
    }

    private func findWalking(catalogVersion: String, origin: GeoPoint, destination: GeoPoint) {
        guard walkOnlyEnabled, origin.distance(to: destination) < 6000 else { return }
        let provider = makeProvider()
        walkTask?.cancel()
        walkTask = Task {
            guard let route = try? await provider.route(from: origin, to: destination), !Task.isCancelled,
                  query?.origin == origin, query?.destination == destination, let trip else { return }
            walkOnly = PlannedTrip(catalogVersion: catalogVersion, legs: [.walk(from: origin, to: destination, route: route)],
                                   transfers: 0, walkingMeters: route.length, exceedsPreferences: route.length > 800)
            if recommended == nil { recommended = trip }
        }
    }
}
