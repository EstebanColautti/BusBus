import Foundation

struct TripService: Codable, Sendable {
    var id: String
    let name: String
    let direction: String?
    var stops: [TransitStop]
    var circular: Bool
    var geometry: [[GeoPoint]] = []
    var accessPositions: [String: Double] = [:]
    var catalogRouteID: String? = nil
    /// Datos publicados de la ruta que también usa el viaje: código corto, cómo reconocer el vehículo,
    /// pasaje y horario de servicio (minutos desde medianoche; el cierre puede pasar de medianoche).
    var code: String? = nil
    var vehicle: String? = nil
    var group: String? = nil
    var fare: Double? = nil
    var hours: ServiceHours? = nil

    func section(through selected: [TransitStop]) -> [GeoPoint]? {
        if let first = selected.first, let last = selected.last,
           let start = accessPositions[first.id], let end = accessPositions[last.id], let points = geometry.first {
            let measure = RouteMeasure(points)
            if end > start { return measure.section(from: start, to: end) }
            guard circular, points.first == points.last else { return nil }
            if end == 0 { return measure.section(from: start, to: measure.length) }
            if start == measure.length { return measure.section(from: 0, to: end) }
            guard let beforeSeam = measure.section(from: start, to: measure.length),
                  let afterSeam = measure.section(from: 0, to: end) else { return nil }
            return beforeSeam + afterSeam.dropFirst()
        }
        return JourneyScenario(schemaVersion: 1, name: name, coverageRadius: 1000,
            stops: stops, places: [], circular: circular, routeGeometry: geometry).mappedSection(for: selected)
    }
}

struct TripNetwork: Sendable {
    let version: String
    let services: [TripService]

    init(catalog: RouteCatalog) {
        version = catalog.version
        let groups = Dictionary(catalog.groups.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        func enrich(_ service: TripService, _ feature: CatalogFeature) -> TripService {
            var service = service
            let code = feature.routeDetails?.code?.trimmingCharacters(in: .whitespacesAndNewlines)
            service.code = code?.isEmpty == false ? code : nil
            service.vehicle = feature.routeDetails?.vehicleColor
            service.group = groups[feature.groupID]
            service.fare = feature.publishedValues(for: "fare").lazy.compactMap(Fare.parse).first
            service.hours = feature.publishedValues(for: "schedule").lazy.compactMap(ServiceHours.parse).first
            return service
        }
        services = catalog.features.compactMap { feature in
            let exclusions = Set(feature.routeDetails?.excludedEdges ?? [])
            if exclusions.isEmpty, let scenario = catalog.journeyScenario(for: feature) {
                return enrich(TripService(id: feature.id, name: feature.name, direction: scenario.direction,
                               stops: scenario.stops, circular: scenario.circular == true && (scenario.routeGeometry.map { $0.count == 1 && $0[0].first == $0[0].last } ?? false),
                               geometry: scenario.routeGeometry ?? []), feature)
            }
            guard catalog.readyForDistribution, feature.kind == .route, !feature.geometry.lines.isEmpty else { return nil }
            var edge = 0
            var parts: [[GeoPoint]] = []
            for line in feature.geometry.lines {
                var part: [GeoPoint] = []
                for vertex in line {
                    if !part.isEmpty {
                        if exclusions.contains(edge) {
                            if part.count > 1 { parts.append(part) }
                            part = []
                        }
                        edge += 1
                    }
                    part.append(vertex.point)
                }
                if part.count > 1 { parts.append(part) }
            }
            guard !parts.isEmpty else { return nil }
            return enrich(TripService(id: feature.id, name: feature.name, direction: feature.routeDetails?.direction,
                stops: [], circular: exclusions.isEmpty && feature.routeDetails?.circular == true, geometry: parts), feature)
        }.sorted { $0.id < $1.id }
    }

    init(version: String, services: [TripService]) {
        self.version = version
        self.services = services.sorted { $0.id < $1.id }
    }
}

enum TripCost {
    static let walkingSpeed = 1.3
    /// Calafias y taxis de ruta circulan al ritmo de los autos en ciudad (~27 km/h con tráfico y paradas breves).
    static let ridingSpeed = 7.5
    /// Espera media en la parada: pasan seguido, así que se cuentan unos 3 min sin horarios publicados.
    static let boardingWait = 180.0
    /// Molestia de transbordar además de la espera (que ya cuenta `boardingWait`): 3 + 3 = 6 min por transbordo.
    static let transferPenalty = 180.0
    static let extraTransferPenalty = 900.0
    /// Ruta fuera de su horario publicado a la hora de salida: solo se sugiere si no hay otra forma.
    static let closedPenalty = 3600.0
}

struct TripPreferences: Sendable {
    var walkingMeters = 800.0
    var transfers = 2
    var requestsPerBatch = 24
    var requiredRouteID: String? = nil
    /// Hora de salida para los horarios publicados (nil = ahora).
    var departure: Date? = nil
    /// Rutas del catálogo que no se usan (la opción alternativa descarta las del viaje recomendado).
    /// Se excluyen sobre la red ya preparada: filtrar la red antes obligaba a recalcular sus encuentros.
    var excludedRouteIDs: Set<String> = []
}

enum TripLeg: Codable, Sendable {
    case walk(from: GeoPoint, to: GeoPoint, route: WalkingRoute)
    case ride(service: TripService, stops: [TransitStop])
}

struct PlannedTrip: Codable, Sendable {
    let catalogVersion: String
    let legs: [TripLeg]
    let transfers: Int
    let walkingMeters: Double
    let exceedsPreferences: Bool
}

enum TripPlanningError: Error, Sendable {
    case invalidInput, tryAgainLater
    /// Apple Maps avisó que alcanzó el límite de consultas por minuto.
    case throttled
}

extension TripService {
    /// Nombre corto para chips: el código publicado («CAM»), o «R1» de «R1: Del Cedro-Centro»; si no, el nombre.
    var shortName: String {
        if let code, !code.isEmpty, code.count <= 10 { return code }
        let prefix = name.split(separator: ":", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? name
        return prefix.count <= 10 && prefix != name ? prefix : name
    }

    /// Hacia dónde va: el último tramo del sentido publicado («Centro → Aeropuerto → Módulos» → «Módulos»).
    var heading: String? {
        guard let direction else { return nil }
        let parts = direction.components(separatedBy: CharacterSet(charactersIn: "→>")).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.count > 1 ? parts.last : nil
    }

    /// Cómo reconocer el vehículo en la parada: grupo y color publicados («Calafias Rojas · blanco con rojo»).
    var vehicleHint: String? {
        let parts = [group, vehicle].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Pasaje general publicado: «Tarifa: $16.00 M.N» → 16. Ignora tarifas de estudiante, niños o adultos mayores.
enum Fare {
    static func parse(_ text: String) -> Double? {
        let lower = text.lowercased()
        guard !["estudiante", "niño", "nino", "inapam", "adulto mayor", "discapacidad", "preferencial"].contains(where: lower.contains) else { return nil }
        guard let range = lower.range(of: #"\$\s*\d+(?:[.,]\d{1,2})?"#, options: .regularExpression) else { return nil }
        let number = lower[range].dropFirst().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(number), value > 0, value < 500 else { return nil }
        return value
    }

    /// «$16» o «$12.50».
    static func text(_ value: Double) -> String {
        value.rounded() == value ? "$\(Int(value))" : String(format: "$%.2f", value)
    }
}

/// Horario de servicio publicado en formatos libres: «5am-10pm», «3:30 a.m. a 10:30 p.m.», «4:30a.m - 2:00a.m».
struct ServiceHours: Codable, Equatable, Sendable {
    let open: Int
    let close: Int

    static func parse(_ text: String) -> ServiceHours? {
        // Horarios por día («L-V 5am-10pm, Dom 7am-8pm») o con varios tramos: no se adivina cuál aplica.
        // Sin horario la ruta cuenta como abierta; con uno equivocado se descartaba una ruta que sí pasaba.
        let words = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        let days: Set<String> = ["lunes", "martes", "miercoles", "jueves", "viernes", "sabado", "sabados", "domingo", "domingos",
                                 "festivo", "festivos", "lun", "mar", "mie", "jue", "vie", "sab", "dom", "lv", "ls", "fin", "semana"]
        guard !words.contains(where: days.contains),
              text.lowercased().range(of: #"(^|[^a-z])[lmjvsd]\s*[-a]\s*[lmjvsd]([^a-z]|$)"#, options: .regularExpression) == nil
        else { return nil }
        let lower = text.lowercased().replacingOccurrences(of: ".", with: "").replacingOccurrences(of: " ", with: "")
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,2})(?::(\d{2}))?(am|pm|hrs|h)?"#) else { return nil }
        let matches = regex.matches(in: lower, range: NSRange(lower.startIndex..., in: lower))
        guard matches.count == 2 else { return nil }
        func minutes(_ match: NSTextCheckingResult) -> (Int, String?)? {
            func group(_ index: Int) -> String? {
                guard let range = Range(match.range(at: index), in: lower) else { return nil }
                return String(lower[range])
            }
            guard let hour = group(1).flatMap(Int.init), hour <= 24 else { return nil }
            let minute = group(2).flatMap(Int.init) ?? 0
            guard minute < 60 else { return nil }
            return (hour * 60 + minute, group(3))
        }
        guard case (var start, let startMarker)? = minutes(matches[0]), case (var end, var endMarker)? = minutes(matches[1]) else { return nil }
        func apply(_ value: inout Int, _ marker: String?) {
            if marker == "pm" && value < 12 * 60 { value += 12 * 60 }
            if marker == "am" && value >= 12 * 60 { value -= 12 * 60 }
        }
        apply(&start, startMarker)
        // Sin marca en el cierre («5:30am - 8:00»): si queda antes de la apertura, es por la tarde.
        if endMarker == nil && end < 12 * 60 && (end <= start || startMarker == "am") { endMarker = "pm" }
        apply(&end, endMarker)
        guard start != end else { return nil }
        return ServiceHours(open: start % 1440, close: end % 1440)
    }

    /// Si opera en ese minuto del día (el cierre puede pasar de medianoche).
    func contains(minute: Int) -> Bool {
        let value = ((minute % 1440) + 1440) % 1440
        return open < close ? (value >= open && value < close) : (value >= open || value < close)
    }

    static func minute(of date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// «5:00–22:00».
    var text: String {
        func format(_ value: Int) -> String { String(format: "%d:%02d", value / 60, value % 60) }
        return format(open) + "–" + format(close)
    }
}

/// Distancias de tramos a bordo ya medidas: las vistas las consultan en cada redibujo.
private final class RideDistanceCache: @unchecked Sendable {
    static let shared = RideDistanceCache()
    private let lock = NSLock()
    private var values: [String: Double?] = [:]

    func value(for key: String, compute: () -> Double?) -> Double? {
        lock.lock()
        if let value = values[key] { lock.unlock(); return value }
        lock.unlock()
        let value = compute()
        lock.lock()
        if values.count > 512 { values.removeAll() }
        values[key] = value
        lock.unlock()
        return value
    }
}

extension TripLeg {
    /// Distancia de la etapa en metros: el camino peatonal o el tramo del recorrido entre subida y bajada.
    var distance: Double? {
        switch self {
        case .walk(_, _, let route): return route.length
        case .ride(let service, let stops):
            let key = service.id + "|\(service.geometry.first?.count ?? 0)|" + stops.map(\.id).joined(separator: ",")
            return RideDistanceCache.shared.value(for: key) {
                guard let section = service.section(through: stops), section.count > 1 else { return nil }
                return RouteMeasure(section).length
            }
        }
    }

    /// Duración estimada de la etapa en segundos (sin horarios en tiempo real).
    /// Tiempo en movimiento: a pie, o a bordo sin contar la espera.
    var duration: TimeInterval? {
        switch self {
        case .walk(_, _, let route): return route.duration * RouteLearning.shared.walkingPace
        case .ride(let service, _):
            let route = service.catalogRouteID ?? service.id
            return distance.map { $0 / RouteLearning.shared.speed(for: route) }
        }
    }

    /// Espera estimada antes de la etapa (solo al subir): la aprendida de tus viajes en esa ruta, o la típica.
    var wait: TimeInterval {
        guard case .ride(let service, _) = self else { return 0 }
        return RouteLearning.shared.wait(for: service.catalogRouteID ?? service.id)
    }

    var isWalk: Bool { if case .walk = self { return true } else { return false } }
}

extension WalkingRoute {
    /// Ajusta una caminata de Apple Maps a los extremos pedidos: hasta 25 m de diferencia se acepta tal cual, hasta
    /// 250 m se completa con un tramo recto y más lejos se descarta (Apple la llevó a otra calle).
    func fitted(from: GeoPoint, to: GeoPoint) -> WalkingRoute? {
        guard points.count >= 2, length.isFinite, duration.isFinite, duration >= 0,
              points.allSatisfy({ $0.latitude.isFinite && $0.longitude.isFinite && abs($0.latitude) <= 90 && abs($0.longitude) <= 180 })
        else { return nil }
        let startGap = points.first!.distance(to: from), endGap = points.last!.distance(to: to)
        guard startGap <= 250, endGap <= 250 else { return nil }
        if startGap <= 25 && endGap <= 25 { return self }
        let lead = startGap > 25 ? startGap : 0, tail = endGap > 25 ? endGap : 0
        let joined = (lead > 0 ? [from] : []) + points + (tail > 0 ? [to] : [])
        var adjusted = steps.map { WalkingStep(instruction: $0.instruction, endDistance: $0.endDistance + lead) }
        if tail > 0, let last = adjusted.popLast() {
            adjusted.append(WalkingStep(instruction: last.instruction, endDistance: last.endDistance + tail))
        }
        return WalkingRoute(points: joined, steps: adjusted, duration: duration + (lead + tail) / TripCost.walkingSpeed)
    }
}

extension PlannedTrip {
    /// El mismo viaje con la caminata `index` medida de verdad (reemplaza una estimada).
    func replacingWalk(at index: Int, with route: WalkingRoute, walkingLimit: Double = TripPreferences().walkingMeters) -> PlannedTrip {
        guard legs.indices.contains(index), case .walk(let from, let to, let old) = legs[index] else { return self }
        var updated = legs
        updated[index] = .walk(from: from, to: to, route: route)
        return PlannedTrip(catalogVersion: catalogVersion, legs: updated, transfers: transfers,
                           walkingMeters: max(0, walkingMeters - old.length + route.length),
                           exceedsPreferences: exceedsPreferences || route.length > walkingLimit)
    }

    /// Alguna caminata es aproximada (sin confirmar con Apple Maps).
    var hasEstimatedWalks: Bool {
        legs.contains { if case .walk(_, _, let route) = $0 { return route.estimated } else { return false } }
    }

    /// Duración total estimada; nil si alguna etapa no tiene trazado medible.
    var duration: TimeInterval? {
        var seconds: TimeInterval = 0
        for leg in legs {
            guard let value = leg.duration else { return nil }
            seconds += value + leg.wait
        }
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    /// Resumen breve del itinerario sin cifras vacías como «0 transbordos · 0 m a pie»; con el pasaje si se conoce.
    var summary: String {
        let transferText = transfers == 0 ? "Sin transbordos" : "\(transfers) \(transfers == 1 ? "transbordo" : "transbordos")"
        let walkingText = walkingMeters < 1 ? "sin caminar" : WalkingFormat.distance(walkingMeters) + " a pie"
        return [transferText, walkingText, fare.map(Fare.text)].compactMap { $0 }.joined(separator: " · ")
    }

    private var rides: [TripService] {
        legs.compactMap { leg in if case .ride(let service, _) = leg { return service } else { return nil } }
    }

    /// Pasaje total (suma de cada subida), solo si todas las rutas publican tarifa.
    var fare: Double? {
        let values = rides.map(\.fare)
        guard !values.isEmpty, values.allSatisfy({ $0 != nil }) else { return nil }
        return values.compactMap { $0 }.reduce(0, +)
    }

    /// Aviso de horario: una ruta del viaje no opera ahora o deja de pasar pronto (según su horario publicado).
    func scheduleNotice(at date: Date = Date()) -> String? {
        let minute = ServiceHours.minute(of: date)
        for service in rides {
            guard let hours = service.hours else { continue }
            if !hours.contains(minute: minute) {
                return "La " + service.shortName + " opera de " + hours.text + ". Puede que no pase a esta hora."
            }
            if !hours.contains(minute: minute + 45) {
                return "La " + service.shortName + " deja de pasar a las " + String(format: "%d:%02d", hours.close / 60, hours.close % 60) + "."
            }
        }
        return nil
    }
}

enum TripSearchResult: Sendable {
    case found(PlannedTrip)
    case paused
    case unavailable
}

protocol TripWalkingProvider: AnyObject, Sendable {
    func route(from: GeoPoint, to: GeoPoint) async throws -> WalkingRoute?
    func cancel() async
}

extension TripWalkingProvider {
    func cancel() async {}
}

actor TripTransferCache {
    private struct Entry {
        let route: WalkingRoute
        let expires: ContinuousClock.Instant
    }

    private let clock = ContinuousClock()
    private var entries: [String: Entry] = [:]

    func route(for key: String) -> WalkingRoute? {
        guard let entry = entries[key] else { return nil }
        guard entry.expires > clock.now else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.route
    }

    func store(_ route: WalkingRoute, for key: String) {
        if entries[key] == nil, entries.count >= 128,
           let oldest = entries.min(by: { $0.value.expires < $1.value.expires }) {
            entries.removeValue(forKey: oldest.key)
        }
        entries[key] = Entry(route: route, expires: clock.now.advanced(by: .seconds(900)))
    }
}

private struct TripPointIndex {
    private struct Cell: Hashable { let x: Int; let y: Int }
    private let scale: Double
    private var cells: [Cell: [Int]] = [:]
    init(_ points: [GeoPoint]) {
        scale = max(1, cos((points.first?.latitude ?? 0) * .pi / 180) * 111195)
        for (index, point) in points.enumerated() { cells[cell(point), default: []].append(index) }
    }
    private func cell(_ point: GeoPoint) -> Cell {
        .init(x: Int(floor(point.longitude * scale / 250)), y: Int(floor(point.latitude * 111195 / 250)))
    }
    func nearby(_ point: GeoPoint, radius: Double) -> [Int] {
        let center = cell(point), span = Int(ceil(radius / 250)) + 1
        var result: [Int] = []
        for x in center.x-span...center.x+span {
            for y in center.y-span...center.y+span { result += cells[.init(x: x, y: y)] ?? [] }
        }
        return result
    }
}

actor TripPlanner {
    /// Camino recorrido como cadena enlazada: agregar un paso no copia nada (antes cada etiqueta copiaba
    /// todas sus etapas, con trazados completos, y su conjunto de paradas visitadas).
    private final class Trail {
        enum Step {
            case walk(from: Int, to: Int, route: WalkingRoute)
            case ride(service: Int, position: Int, next: Int, boarded: Bool)
        }
        let parent: Trail?
        let step: Step
        init(_ parent: Trail?, _ step: Step) { self.parent = parent; self.step = step }
    }

    private struct Label {
        var stop: Int
        /// Servicio a bordo, como índice en la red preparada.
        var service: Int?
        var trail: Trail?
        var boardings: Int
        var walking: Double
        var riding: Double
        /// Segundos a bordo con la velocidad aprendida de cada ruta (y su preferencia por familiaridad).
        var rideTime: Double
        /// Espera en paradas y penalización por rutas fuera de horario.
        var waitTime: Double
        var excessWalking: Double
        /// Ya usa la ruta pedida (o no se pidió ninguna).
        var required: Bool
        /// Orden de llegada a la cola: desempate determinista y barato.
        var tie: UInt64
        var pendingWalk: PendingWalk?
    }
    private struct PendingWalk {
        let from: Int
        let estimate: Double
        let source: WalkSource
    }
    private final class WalkSource {
        let label: Label
        var excluded: Set<Int> = []
        var excludedServices: Set<Int> = []
        var radius = 800.0
        /// Candidatos dentro del radio actual, ordenados por cercanía (se ordenan una vez por radio, no en cada paso).
        var queue: [(target: Int, chord: Double)] = []
        var cursor = 0
        var built = -1.0
        /// Descartados para siempre (sin salidas útiles, camino imposible…): no se vuelven a evaluar.
        var rejected: Set<Int> = []
        init(label: Label) { self.label = label; if let service = label.service { excludedServices.insert(service) } }
    }
    /// Prioridad de la cola: costo estimado total y desempates, sin reservar memoria por elemento.
    private struct Priority {
        var estimate: Double, remaining: Double, transfers: Double, walking: Double, riding: Double
        func precedes(_ other: Priority) -> Bool {
            if estimate != other.estimate { return estimate < other.estimate }
            if remaining != other.remaining { return remaining < other.remaining }
            if transfers != other.transfers { return transfers < other.transfers }
            if walking != other.walking { return walking < other.walking }
            return riding < other.riding
        }
        var cost: Double { estimate - remaining }
    }
    private typealias Entry = (label: Label, priority: Priority)
    /// Estado ya resuelto: parada, servicio a bordo, abordajes y si ya usa la ruta requerida.
    private struct StateKey: Hashable { let stop: Int; let service: Int?; let boardings: Int; let required: Bool }
    private struct RideKey: Hashable { let service: Int; let position: Int }

    private struct PreparedGraph {
        let stops: [TransitStop]
        let points: [GeoPoint]
        let pointIndex: TripPointIndex
        let unitVectors: [SIMD3<Double>]
        let distanceToDestination: [Double]
        let services: [TripService]
        /// Por parada: servicio (índice), posición en él y parada siguiente ya resuelta.
        let departures: [Int: [(service: Int, position: Int, next: Int?)]]
        /// Por servicio: segundos por metro a bordo (velocidad aprendida y descuento por familiaridad),
        /// espera aprendida y si opera a la hora de salida.
        let pace: [Double]
        let waits: [Double]
        let open: [Bool]
        /// Velocidad efectiva máxima: la estimación restante nunca supera el costo real.
        let fastest: Double
    }

    private struct SearchProgress {
        var frontier: [Entry]
        var best: [StateKey: Double]
        var sequence: UInt64
    }

    private enum CachedWalk { case route(WalkingRoute), unavailable }
    /// Clave de una caminata por sus coordenadas exactas (antes era texto armado en cada consulta).
    private struct WalkKey: Hashable {
        let a: UInt64, b: UInt64, c: UInt64, d: UInt64
        var text: String { "\(a):\(b)|\(c):\(d)" }
    }
    private struct NeighborKey: Hashable { let stop: Int; let radius: Double }
    private struct PointKey: Hashable {
        let latitude: UInt64, longitude: UInt64
        init(_ point: GeoPoint) { latitude = point.latitude.bitPattern; longitude = point.longitude.bitPattern }
    }
    private let network: TripNetwork
    private let provider: any TripWalkingProvider
    private let preferences: TripPreferences
    private let transferCache: TripTransferCache?
    private var walking: [WalkKey: CachedWalk] = [:]
    /// Hay alguna caminata imposible: solo entonces vale la pena consultarlas al elegir candidatos.
    private var unavailableWalks = false
    /// Paradas cercanas a cada parada, ordenadas por distancia, por radio. No dependen de la etiqueta:
    /// se ordenan una vez por consulta (antes, una vez por cada etiqueta que caminaba).
    private var neighbors: [NeighborKey: [(target: Int, chord: Double)]] = [:]
    /// Caminatas ya medidas por Apple Maps en esta consulta, por cada extremo. Sirven para estimar las vecinas:
    /// si llegar a una parada cuesta 469 m, a la de al lado (a 25 m) no cuesta 74 m como dice la línea recta.
    private var measured: [PointKey: [(point: GeoPoint, meters: Double)]] = [:]
    /// Caminatas reales de esta consulta por punto de partida y por punto de llegada: una caminata a un punto
    /// a pocos metros de otro ya medido (los puntos sugeridos van cada 25 m) se arma con la medida y un tramo recto.
    /// Antes cada vecino era otra consulta a Apple Maps; un viaje corto llegaba a 50 en 9 s y Apple las bloqueaba.
    private var routesFrom: [PointKey: [(point: GeoPoint, route: WalkingRoute)]] = [:]
    private var routesTo: [PointKey: [(point: GeoPoint, route: WalkingRoute)]] = [:]
    /// Suma de distancias en línea recta y reales de las caminatas medidas: el rodeo típico de esta consulta.
    private var detourStraight = 0.0
    private var detourReal = 0.0
    /// Cupo de consultas a Apple Maps por minuto, compartido por toda la app.
    private let ledger: WalkRequestLedger
    private var rideDistances: [RideKey: Double] = [:]
    private var generation = UUID()
    private var queryOrigin: GeoPoint?
    private var queryDestination: GeoPoint?
    private var preparedGraph: PreparedGraph?
    private var progress: SearchProgress?

    init(network: TripNetwork, provider: any TripWalkingProvider, preferences: TripPreferences = .init(),
         transferCache: TripTransferCache? = nil, ledger: WalkRequestLedger = .shared) {
        self.network = network
        self.provider = provider
        self.preferences = preferences
        self.transferCache = transferCache
        self.ledger = ledger
    }

    func cancel() async {
        generation = UUID()
        progress = nil
        await provider.cancel()
    }

    func searchContinuously(from origin: GeoPoint, to destination: GeoPoint,
                            timeout: Duration = .seconds(150)) async throws -> TripSearchResult {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var failures = 0
        while clock.now < deadline {
            try Task.checkCancellation()
            do {
                let result = try await search(from: origin, to: destination)
                if case .paused = result {
                    await Task.yield()
                    continue
                }
                return result
            } catch is CancellationError {
                throw CancellationError()
            } catch TripPlanningError.invalidInput {
                throw TripPlanningError.invalidInput
            } catch {
                let delays = [5, 12, 30, 60]
                guard failures < delays.count else { throw error }
                let resume = clock.now.advanced(by: .seconds(delays[failures]))
                guard resume < deadline else { throw error }
                failures += 1
                try await clock.sleep(until: resume)
            }
        }
        throw TripPlanningError.tryAgainLater
    }

    func search(from origin: GeoPoint, to destination: GeoPoint) async throws -> TripSearchResult {
        guard origin.latitude.isFinite, origin.longitude.isFinite, destination.latitude.isFinite, destination.longitude.isFinite,
              abs(origin.latitude) <= 90, abs(destination.latitude) <= 90, abs(origin.longitude) <= 180,
              abs(destination.longitude) <= 180, origin != destination, preferences.walkingMeters.isFinite, preferences.walkingMeters >= 0,
              preferences.transfers >= 0, preferences.requestsPerBatch > 0 else { throw TripPlanningError.invalidInput }
        if queryOrigin != origin || queryDestination != destination {
            walking.removeAll()
            unavailableWalks = false
            neighbors.removeAll()
            measured.removeAll()
            routesFrom.removeAll()
            routesTo.removeAll()
            detourStraight = 0
            detourReal = 0
            rideDistances.removeAll()
            queryOrigin = origin
            queryDestination = destination
            preparedGraph = nil
            progress = nil
        }
        let token = UUID()
        generation = token
        if preparedGraph == nil {
            let source = network.services
            let departure = preferences.departure ?? Date()
            let excluded = preferences.excludedRouteIDs
            let preparation = Task.detached(priority: .userInitiated) {
                let services = try RouteAccess.services(source, origin: origin, destination: destination)
                    .filter { !excluded.contains($0.catalogRouteID ?? $0.id) }
                return Self.prepareGraph(services, origin: origin, destination: destination, departure: departure)
            }
            let prepared = try await withTaskCancellationHandler(operation: { try await preparation.value }, onCancel: { preparation.cancel() })
            guard generation == token else { throw CancellationError() }
            preparedGraph = prepared
        }
        guard let graph = preparedGraph else { return .unavailable }
        let stops = graph.stops
        let points = graph.points
        let final = points.count - 1
        let pointIndex = graph.pointIndex
        let unitVectors = graph.unitVectors
        let distanceToDestination = graph.distanceToDestination
        let services = graph.services
        let departures = graph.departures
        let minimumWait = graph.waits.min() ?? 0
        func walkKey(_ from: GeoPoint, _ to: GeoPoint) -> WalkKey {
            WalkKey(a: from.latitude.bitPattern, b: from.longitude.bitPattern, c: to.latitude.bitPattern, d: to.longitude.bitPattern)
        }
        /// Apple ajusta los extremos a la calle más cercana; se unen a la parada o al punto exacto con un tramo recto
        /// (y su tiempo a pie). Si quedan a más de 250 m, el camino no sirve para esa conexión.
        func normalized(_ route: WalkingRoute, from: GeoPoint, to: GeoPoint) -> WalkingRoute? {
            route.fitted(from: from, to: to)
        }
        var requests = 0
        let previousProgress = progress
        progress = nil
        var best = previousProgress?.best ?? [:]
        let requiredID = preferences.requiredRouteID
        let initial = Label(stop: 0, service: nil, trail: nil, boardings: 0, walking: 0, riding: 0, rideTime: 0, waitTime: 0,
                            excessWalking: 0, required: requiredID == nil, tie: 0, pendingWalk: nil)
        var frontier = previousProgress?.frontier ?? []
        var sequence = previousProgress?.sequence ?? 0
        var finished = false
        defer {
            if generation == token && !finished && !Task.isCancelled {
                progress = SearchProgress(frontier: frontier, best: best, sequence: sequence)
            }
        }
        let clock = ContinuousClock()
        var deadline = clock.now.advanced(by: .seconds(1))
        // Costo en segundos, coherente con la duración que ve el usuario: caminar, ir a bordo y esperar en cada subida.
        // La heurística (distancia en línea recta a la velocidad del transporte) nunca sobrestima, así que A* sigue siendo óptimo.
        func score(_ label: Label) -> Priority {
            let transfers = max(0, label.boardings - (label.service != nil || label.stop == final ? 1 : 0))
            let gap = max(0, distanceToDestination[label.stop] - 50)
            var remaining = gap / graph.fastest
            // A pie fuera del destino: o caminas hasta él, o esperas al menos la espera más corta de la red para
            // subir a algo. Sigue sin sobrestimar (A* óptimo), pero descarta muchas más caminatas inútiles.
            if label.service == nil && label.stop != final && gap > 0 {
                let board = minimumWait + remaining
                remaining = label.boardings > 0 ? min(gap / TripCost.walkingSpeed, board) : board
            }
            let cost = label.walking / TripCost.walkingSpeed + label.rideTime
                + label.waitTime + Double(transfers) * TripCost.transferPenalty
                + label.excessWalking / TripCost.walkingSpeed + Double(max(0, transfers - preferences.transfers)) * TripCost.extraTransferPenalty
            return Priority(estimate: cost + remaining, remaining: remaining, transfers: Double(transfers),
                            walking: label.walking, riding: label.riding)
        }
        func precedes(_ a: Entry, _ b: Entry) -> Bool {
            if a.priority.precedes(b.priority) { return true }
            if b.priority.precedes(a.priority) { return false }
            return a.label.tie < b.label.tie
        }
        func push(_ label: Label) {
            var label = label
            sequence &+= 1
            label.tie = sequence
            frontier.append((label, score(label)))
            var child = frontier.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard precedes(frontier[child], frontier[parent]) else { break }
                frontier.swapAt(child, parent)
                child = parent
            }
        }
        func pop() -> Entry {
            frontier.swapAt(0, frontier.count - 1)
            let result = frontier.removeLast()
            var parent = 0
            while parent * 2 + 1 < frontier.count {
                let left = parent * 2 + 1
                let right = left + 1
                let child = right < frontier.count && precedes(frontier[right], frontier[left]) ? right : left
                guard precedes(frontier[child], frontier[parent]) else { break }
                frontier.swapAt(parent, child)
                parent = child
            }
            return result
        }
        func dominated(_ key: StateKey, _ cost: Double) -> Bool {
            for boardings in 0...key.boardings {
                for required in key.required ? [true] : [true, false] where boardings < key.boardings || required != key.required {
                    if let other = best[StateKey(stop: key.stop, service: key.service, boardings: boardings, required: required)],
                       other <= cost + 0.000001 { return true }
                }
            }
            return false
        }
        func remember(_ from: GeoPoint, _ to: GeoPoint, _ route: WalkingRoute) {
            measured[PointKey(from), default: []].append((to, route.length))
            measured[PointKey(to), default: []].append((from, route.length))
            routesFrom[PointKey(from), default: []].append((to, route))
            routesTo[PointKey(to), default: []].append((from, route))
            let straight = from.distance(to: to)
            if straight >= 50 { detourStraight += straight; detourReal += route.length }
        }
        /// Sin cupo en Apple Maps: línea recta por el rodeo típico ya medido en esta consulta (35 % si aún no hay
        /// medidas), nunca menos de lo que muestran las caminatas medidas cerca.
        func estimatedWalk(_ from: GeoPoint, _ to: GeoPoint) -> WalkingRoute {
            let factor = detourStraight >= 300 ? min(2, max(1.2, detourReal / detourStraight)) : 1.35
            return .estimate(from: from, to: to, meters: max(from.distance(to: to) * factor, walkEstimate(from, to) + 50))
        }
        /// Caminata ya medida con el mismo extremo y el otro a ≤ 40 m: se ajusta con un tramo recto al punto pedido.
        func nearbyMeasured(_ from: GeoPoint, _ to: GeoPoint) -> WalkingRoute? {
            let reach = 40.0
            let forward = (routesFrom[PointKey(from)] ?? []).filter { $0.point.distance(to: to) <= reach }
                .min { $0.point.distance(to: to) < $1.point.distance(to: to) }
            if let forward, let fitted = normalized(forward.route, from: from, to: to) { return fitted }
            let backward = (routesTo[PointKey(to)] ?? []).filter { $0.point.distance(to: from) <= reach }
                .min { $0.point.distance(to: from) < $1.point.distance(to: from) }
            if let backward, let fitted = normalized(backward.route, from: from, to: to) { return fitted }
            return nil
        }
        /// Línea recta, salvo que una caminata medida desde el mismo punto hacia una parada cercana (≤ 300 m)
        /// muestre que hay que rodear: entonces al menos lo medido menos la separación entre las paradas.
        func walkEstimate(_ from: GeoPoint, _ to: GeoPoint) -> Double {
            var value = max(0, from.distance(to: to) - 50)
            guard !measured.isEmpty else { return value }
            for known in measured[PointKey(from)] ?? [] {
                let gap = to.distance(to: known.point)
                if gap <= 300 { value = max(value, known.meters - gap - 50) }
            }
            for known in measured[PointKey(to)] ?? [] {
                let gap = from.distance(to: known.point)
                if gap <= 300 { value = max(value, known.meters - gap - 50) }
            }
            return value
        }
        func enqueueWalk(from source: WalkSource) {
            let current = source.label
            let startVector = unitVectors[current.stop]
            func chord(_ target: Int) -> Double {
                let delta = startVector - unitVectors[target]
                return delta.x * delta.x + delta.y * delta.y + delta.z * delta.z
            }
            func valid(_ target: Int, _ chordSquared: Double) -> Bool {
                guard target != 0, target != current.stop else { return false }
                if target == final { return current.boardings > 0 }
                guard (departures[target] ?? []).contains(where: { !source.excludedServices.contains($0.service) && $0.next != nil }) else { return false }
                if current.stop > 0, chordSquared <= 1e-12,
                   stops[current.stop - 1].suggested || stops[target - 1].suggested,
                   points[current.stop].distance(to: points[target]) <= 2 { return false }
                return true
            }
            var selected: Int?
            while selected == nil {
                if source.built != source.radius {
                    // Candidatos por anillos (800 m, 1,6 km, 3,2 km, 6,4 km y luego todos), cada uno ordenado por cercanía.
                    // Antes, al pasar de 1,6 km se ordenaban de golpe todas las paradas de la red (17 mil) por cada parada.
                    // Los anillos no dependen de la etiqueta: se guardan por parada para toda la consulta.
                    let key = NeighborKey(stop: current.stop, radius: source.radius)
                    if let cached = neighbors[key] {
                        source.queue = cached
                    } else {
                        // Límites del anillo como cuerda al cuadrado (la misma medida que el orden): sin trigonometría por candidato.
                        func limit(_ meters: Double) -> Double {
                            guard meters.isFinite else { return .infinity }
                            let chord = 2 * sin(max(0, meters) / (2 * 6_371_000))
                            return chord * chord
                        }
                        let lower = source.radius.isInfinite ? limit(6400) : source.radius <= 800 ? -1 : limit(source.radius / 2)
                        let upper = limit(source.radius)
                        let candidates = source.radius.isInfinite ? Array(points.indices) : pointIndex.nearby(points[current.stop], radius: source.radius)
                        let ring = candidates.compactMap { target -> (target: Int, chord: Double)? in
                            let squared = chord(target)
                            return squared > lower && squared <= upper ? (target, squared) : nil
                        }.sorted { $0.chord != $1.chord ? $0.chord < $1.chord : $0.target < $1.target }
                        neighbors[key] = ring
                        source.queue = ring
                    }
                    source.cursor = 0
                    source.built = source.radius
                }
                while source.cursor < source.queue.count {
                    let candidate = source.queue[source.cursor]
                    if source.excluded.contains(candidate.target) || source.rejected.contains(candidate.target) { source.cursor += 1; continue }
                    guard valid(candidate.target, candidate.chord) else { source.rejected.insert(candidate.target); source.cursor += 1; continue }
                    if unavailableWalks, case .unavailable = walking[walkKey(points[current.stop], points[candidate.target])] {
                        source.excluded.insert(candidate.target); source.cursor += 1; continue
                    }
                    selected = candidate.target
                    break
                }
                if selected == nil {
                    guard !source.radius.isInfinite else { return }
                    source.radius = source.radius >= 6400 ? .infinity : source.radius * 2
                }
            }
            guard let target = selected else { return }
            source.excluded.insert(target)
            for departure in departures[target] ?? [] { source.excludedServices.insert(departure.service) }
            let estimate = walkEstimate(points[current.stop], points[target])
            var next = current
            next.stop = target
            next.service = nil
            next.walking += estimate
            next.excessWalking += max(0, estimate - preferences.walkingMeters)
            next.pendingWalk = PendingWalk(from: current.stop, estimate: estimate, source: source)
            push(next)
        }
        if previousProgress == nil { push(initial) }
        while !frontier.isEmpty {
            if clock.now >= deadline { return .paused }
            try Task.checkCancellation()
            guard generation == token else { throw CancellationError() }
            let entry = pop()
            var current = entry.label
            if let pending = current.pendingWalk {
                enqueueWalk(from: pending.source)
                let key = walkKey(points[pending.from], points[current.stop])
                if pending.from > 0 && current.stop != final,
                   (stops[pending.from - 1].suggested || stops[current.stop - 1].suggested),
                   points[pending.from].distance(to: points[current.stop]) <= 2 { continue }
                if walking[key] == nil && (pending.from == 0 || current.stop == final)
                    && !(current.stop != final && stops[current.stop - 1].suggested)
                    && !(pending.from > 0 && stops[pending.from - 1].suggested)
                    && points[pending.from].distance(to: points[current.stop]) <= 1 {
                    walking[key] = .route(.init(points: [points[pending.from], points[current.stop]], steps: [], duration: 0))
                }
                let route: WalkingRoute
                let confirmed: Bool
                switch walking[key] {
                case .unavailable: continue
                case .route(let saved): route = saved; confirmed = true
                case nil:
                    route = .init(points: [points[pending.from], points[current.stop]], steps: [], duration: 0)
                    confirmed = false
                }
                current.pendingWalk = nil
                if confirmed {
                    current.walking += route.length - pending.estimate
                    current.excessWalking += max(0, route.length - preferences.walkingMeters)
                        - max(0, pending.estimate - preferences.walkingMeters)
                }
                if !confirmed || route.length > 1 {
                    current.trail = Trail(current.trail, .walk(from: pending.from, to: current.stop, route: route))
                }
                push(current)
                continue
            }
            let hasRequiredRoute = current.required
            let stateKey = StateKey(stop: current.stop, service: current.service, boardings: current.boardings, required: hasRequiredRoute)
            let cost = entry.priority.cost
            if let previous = best[stateKey], previous <= cost + 0.000001 { continue }
            // Dominancia: el mismo punto con menos abordajes (o ya con la ruta pedida) y costo menor o igual
            // siempre termina mejor, porque los transbordos solo suman. Antes se expandían como estados aparte.
            if dominated(stateKey, cost) { continue }
            best[stateKey] = cost
            if current.stop == final && current.boardings > 0 && hasRequiredRoute {
                var candidateResolved = false
                defer {
                    if !candidateResolved {
                        best.removeValue(forKey: stateKey)
                        push(current)
                    }
                }
                var legs: [(index: Int, leg: TripLeg)] = []
                var meters = 0.0
                var excess = 0.0
                var exceeded = max(0, current.boardings - 1) > preferences.transfers
                var unavailable = false
                let candidateLegs = Self.legs(of: current.trail, points: points, services: services)
                let validationOrder = Self.validationOrder(candidateLegs, origin: origin, destination: destination)
                // Las caminatas se piden de a una, de la más dudosa a la más segura: si una no existe se corta ahí.
                // (Pedirlas en paralelo hacía que MapKit devolviera respuestas vacías o de otro par de puntos.)
                for item in validationOrder {
                    let leg = candidateLegs[item.index]
                    guard case .walk(let from, let to, _) = leg else { legs.append((item.index, leg)); continue }
                    let key = walkKey(from, to)
                    if walking[key] == nil {
                        let reusable = from != origin && to != destination ? transferCache : nil
                        let cacheKey = network.version + "|" + key.text
                        let cached = await reusable?.route(for: cacheKey)
                        try Task.checkCancellation()
                        guard generation == token else { throw CancellationError() }
                        if let cached {
                            walking[key] = .route(cached)
                            remember(from, to, cached)
                        } else if let nearby = nearbyMeasured(from, to) {
                            walking[key] = .route(nearby)
                        } else if !ledger.available(reserve: 3) {
                            // Sin cupo (quedan 3 para el viaje y la opción a pie): se estima en vez de esperar a que Apple reinicie su ventana (hasta 1 min).
                            walking[key] = .route(estimatedWalk(from, to))
                        } else {
                            guard requests < preferences.requestsPerBatch, clock.now < deadline else { return .paused }
                            requests += 1
                            let started = clock.now
                            let response: WalkingRoute?
                            var throttled = false
                            do { response = try await provider.route(from: from, to: to) }
                            catch TripPlanningError.throttled { response = nil; throttled = true }
                            deadline = deadline.advanced(by: started.duration(to: clock.now))
                            try Task.checkCancellation()
                            guard generation == token else { throw CancellationError() }
                            if throttled {
                                walking[key] = .route(estimatedWalk(from, to))
                            } else if let response, let fitted = normalized(response, from: from, to: to) {
                                walking[key] = .route(fitted)
                                remember(from, to, fitted)
                                await reusable?.store(fitted, for: cacheKey)
                                try Task.checkCancellation()
                                guard generation == token else { throw CancellationError() }
                            } else {
                                walking[key] = .unavailable
                                unavailableWalks = true
                            }
                        }
                    }
                    guard case .route(let route) = walking[key] else { unavailable = true; break }
                    meters += route.length
                    excess += max(0, route.length - preferences.walkingMeters)
                    exceeded = exceeded || route.length > preferences.walkingMeters
                    if route.length > 1 { legs.append((item.index, .walk(from: from, to: to, route: route))) }
                }
                candidateResolved = true
                if unavailable {
                    best.removeAll()
                    frontier.removeAll()
                    push(initial)
                    continue
                }
                // Con las caminatas reales (rodear calles, puentes o bulevares) el viaje puede dejar de ser el mejor:
                // vuelve a la cola con su costo real y solo se entrega si sigue saliendo primero. Antes se entregaba
                // igual, aunque otra opción ya fuera más rápida y con menos caminata.
                let added = (meters - current.walking + excess - current.excessWalking) / TripCost.walkingSpeed
                if added > 1 {
                    current.walking = meters
                    current.excessWalking = excess
                    best.removeValue(forKey: stateKey)
                    push(current)
                    continue
                }
                finished = true
                return .found(PlannedTrip(catalogVersion: network.version, legs: legs.sorted { $0.index < $1.index }.map(\.leg),
                    transfers: max(0, current.boardings - 1), walkingMeters: meters, exceedsPreferences: exceeded))
            }
            for departure in departures[current.stop] ?? [] {
                guard let nextIndex = departure.next else { continue }
                let index = departure.service
                let position = departure.position
                let distanceKey = RideKey(service: index, position: position)
                if rideDistances[distanceKey] == nil {
                    let service = services[index]
                    let stop = service.stops[position]
                    let nextStop = service.stops[(position + 1) % service.stops.count]
                    if let start = service.accessPositions[stop.id], let end = service.accessPositions[nextStop.id], end > start {
                        rideDistances[distanceKey] = end - start
                    } else if let path = service.section(through: [stop, nextStop]) {
                        rideDistances[distanceKey] = zip(path, path.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
                    } else if service.geometry.isEmpty {
                        rideDistances[distanceKey] = stop.point.distance(to: nextStop.point)
                    } else {
                        rideDistances[distanceKey] = .infinity
                    }
                }
                guard let rideDistance = rideDistances[distanceKey], rideDistance.isFinite else { continue }
                let boarded = current.service != index
                // Tope de abordajes: mantiene finito el espacio de búsqueda (sin él, una ruta inexistente nunca termina).
                if boarded && current.boardings > preferences.transfers + 2 { continue }
                // Sin conjunto de visitadas: volver a una parada en el mismo estado siempre cuesta más y lo poda `best`.
                var next = current
                next.stop = nextIndex
                next.riding += rideDistance
                next.rideTime += rideDistance * graph.pace[index]
                if boarded {
                    next.boardings += 1
                    next.waitTime += graph.waits[index] + (graph.open[index] ? 0 : TripCost.closedPenalty)
                    if let requiredID, (services[index].catalogRouteID ?? services[index].id) == requiredID { next.required = true }
                }
                next.trail = Trail(current.trail, .ride(service: index, position: position, next: nextIndex, boarded: boarded))
                next.service = index
                push(next)
            }
            guard current.service != nil || current.stop == 0 else { continue }
            enqueueWalk(from: WalkSource(label: current))
        }
        finished = true
        return .unavailable
    }

    private static func validationOrder(_ legs: [TripLeg], origin: GeoPoint, destination: GeoPoint) -> [(index: Int, transferDistance: Double)] {
        var ranked: [(index: Int, transferDistance: Double)] = []
        for (index, leg) in legs.enumerated() {
            var distance = -1.0
            if case .walk(let from, let to, _) = leg, from != origin, to != destination {
                distance = from.distance(to: to)
            }
            ranked.append((index, distance))
        }
        return ranked.sorted {
            if $0.transferDistance == $1.transferDistance { return $0.index < $1.index }
            return $0.transferDistance > $1.transferDistance
        }
    }

    private static func prepareGraph(_ services: [TripService], origin: GeoPoint, destination: GeoPoint, departure: Date) -> PreparedGraph {
        let stops = services.flatMap(\.stops).reduce(into: [String: TransitStop]()) { $0[$1.id] = $1 }
            .values.sorted { $0.id < $1.id }
        let points = [origin] + stops.map(\.point) + [destination]
        let pointIndex = TripPointIndex(points)
        let unitVectors = points.map { point -> SIMD3<Double> in
            let latitude = point.latitude * .pi / 180
            let longitude = point.longitude * .pi / 180
            return SIMD3(cos(latitude) * cos(longitude), cos(latitude) * sin(longitude), sin(latitude))
        }
        let distanceToDestination = points.map { $0.distance(to: destination) }
        let indices = Dictionary(uniqueKeysWithValues: stops.enumerated().map { ($0.element.id, $0.offset + 1) })
        var departures: [Int: [(service: Int, position: Int, next: Int?)]] = [:]
        for (index, service) in services.enumerated() {
            for position in service.stops.indices {
                guard let stop = indices[service.stops[position].id] else { continue }
                let following = position + 1
                let next = following < service.stops.count || service.circular
                    ? indices[service.stops[following % service.stops.count].id] : nil
                departures[stop, default: []].append((index, position, next))
            }
        }
        // Lo aprendido de tus viajes y los datos publicados entran al costo de cada ruta.
        let learning = RouteLearning.shared
        let minute = ServiceHours.minute(of: departure)
        var pace: [Double] = [], waits: [Double] = [], open: [Bool] = []
        var fastest = TripCost.ridingSpeed
        for service in services {
            let route = service.catalogRouteID ?? service.id
            // Las rutas que más usas reciben hasta un 10 % de preferencia; nunca bajan de su velocidad real.
            let preference = 1 - 0.1 * min(1, learning.familiarity(for: route) / 5)
            let speed = learning.speed(for: route)
            pace.append(preference / speed)
            fastest = max(fastest, speed / preference)
            waits.append(learning.wait(for: route))
            open.append(service.hours?.contains(minute: minute) ?? true)
        }
        return PreparedGraph(stops: stops, points: points, pointIndex: pointIndex, unitVectors: unitVectors,
                             distanceToDestination: distanceToDestination, services: services, departures: departures,
                             pace: pace, waits: waits, open: open, fastest: fastest)
    }

    /// Reconstruye las etapas del camino (solo al validar un candidato), uniendo los saltos seguidos en el mismo servicio.
    private static func legs(of trail: Trail?, points: [GeoPoint], services: [TripService]) -> [TripLeg] {
        var steps: [Trail.Step] = []
        var node = trail
        while let current = node { steps.append(current.step); node = current.parent }
        var legs: [TripLeg] = []
        for step in steps.reversed() {
            switch step {
            case .walk(let from, let to, let route):
                legs.append(.walk(from: points[from], to: points[to], route: route))
            case .ride(let index, let position, _, let boarded):
                let service = services[index]
                let nextStop = service.stops[(position + 1) % service.stops.count]
                if !boarded, case .ride(let same, let stops)? = legs.last {
                    legs[legs.count - 1] = .ride(service: same, stops: stops + [nextStop])
                } else {
                    legs.append(.ride(service: service, stops: [service.stops[position], nextStop]))
                }
            }
        }
        return legs
    }
}

/// Aprendizaje en el dispositivo a partir de tus viajes (nada sale del teléfono). Medias móviles por ruta:
/// cuánto esperas a que pase, a qué velocidad va de verdad y cuántas veces la usas; y tu ritmo al caminar.
/// El planificador y los tiempos del viaje usan estos valores en lugar de constantes fijas.
final class RouteLearning: @unchecked Sendable {
    static let shared = RouteLearning(defaults: .standard)
    static let keys = ["route-waits", "route-speeds", "route-uses", "walk-pace"]
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var waits: [String: Double]
    private var speeds: [String: Double]
    private var uses: [String: Double]
    private var pace: Double

    init(defaults: UserDefaults) {
        self.defaults = defaults
        waits = defaults.dictionary(forKey: "route-waits") as? [String: Double] ?? [:]
        speeds = defaults.dictionary(forKey: "route-speeds") as? [String: Double] ?? [:]
        uses = defaults.dictionary(forKey: "route-uses") as? [String: Double] ?? [:]
        let stored = defaults.double(forKey: "walk-pace")
        pace = stored > 0 ? stored : 1
    }

    private func read<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// Espera media en la parada para esa ruta (la típica si aún no hay viajes).
    func wait(for route: String) -> TimeInterval { read { waits[route] ?? TripCost.boardingWait } }
    /// Velocidad a bordo medida en esa ruta, en m/s.
    func speed(for route: String) -> Double { read { speeds[route] ?? TripCost.ridingSpeed } }
    /// Viajes completados en esa ruta (con olvido gradual).
    func familiarity(for route: String) -> Double { read { uses[route] ?? 0 } }
    /// Factor de tu ritmo a pie: 1 = el de Apple; 0,8 = caminas un 20 % más rápido.
    var walkingPace: Double { read { pace } }
    /// La velocidad más alta conocida: mantiene la estimación del planificador por debajo del costo real.
    var fastestSpeed: Double { read { max(TripCost.ridingSpeed, speeds.values.max() ?? 0) } }

    /// Registra una espera medida. Descarta valores absurdos (subida inmediata o espera olvidada).
    func record(_ seconds: TimeInterval, for route: String) {
        guard seconds.isFinite, seconds >= 20, seconds <= 2400 else { return }
        update("route-waits") {
            let blended = waits[route].map { 0.5 * seconds + 0.5 * $0 } ?? (seconds + TripCost.boardingWait) / 2
            waits[route] = min(1200, max(60, blended))
            return waits
        }
    }

    /// Registra un tramo a bordo completo: velocidad media real y un uso más de la ruta.
    func recordRide(meters: Double, seconds: TimeInterval, route: String) {
        guard meters.isFinite, seconds.isFinite, meters >= 300, seconds >= 60 else { return }
        let measured = meters / seconds
        guard measured >= 1.5, measured <= 25 else { return }
        update("route-speeds") {
            let blended = speeds[route].map { 0.4 * measured + 0.6 * $0 } ?? (measured + TripCost.ridingSpeed) / 2
            speeds[route] = min(16, max(2.5, blended))
            return speeds
        }
        update("route-uses") {
            for key in uses.keys { uses[key]! *= 0.97 }
            uses[route, default: 0] += 1
            return uses
        }
    }

    /// Registra una caminata completa frente a lo que estimó Apple.
    func recordWalk(expected: TimeInterval, actual: TimeInterval) {
        guard expected >= 60, actual >= 30, expected.isFinite, actual.isFinite else { return }
        let ratio = min(1.6, max(0.6, actual / expected))
        lock.lock()
        pace = min(1.4, max(0.7, 0.3 * ratio + 0.7 * pace))
        let value = pace
        lock.unlock()
        defaults.set(value, forKey: "walk-pace")
    }

    private func update(_ key: String, _ body: () -> [String: Double]) {
        lock.lock()
        let snapshot = body()
        lock.unlock()
        defaults.set(snapshot, forKey: key)
    }
}

/// Viaje en curso guardado en disco: iOS puede cerrar la app en segundo plano y el viaje se retoma al abrirla.
struct TripSnapshot: Codable, Sendable {
    var trip: PlannedTrip
    var index: Int
    var aboard: Bool
    var destinationName: String
    var savedAt: Date
    /// `TransitStop` no guarda si la parada es sugerida; se conserva aparte para restaurarlo.
    var suggestedStops: [String] = []

    init(trip: PlannedTrip, index: Int, aboard: Bool, destinationName: String, savedAt: Date) {
        self.trip = trip
        self.index = index
        self.aboard = aboard
        self.destinationName = destinationName
        self.savedAt = savedAt
        suggestedStops = trip.legs.flatMap { leg -> [String] in
            guard case .ride(_, let stops) = leg else { return [] }
            return stops.filter(\.suggested).map(\.id)
        }
    }

    /// El viaje con las paradas sugeridas marcadas de nuevo.
    var restoredTrip: PlannedTrip {
        let suggested = Set(suggestedStops)
        let legs = trip.legs.map { leg -> TripLeg in
            guard case .ride(let service, let stops) = leg else { return leg }
            return .ride(service: service, stops: stops.map { stop in
                var copy = stop
                copy.suggested = suggested.contains(stop.id)
                return copy
            })
        }
        return PlannedTrip(catalogVersion: trip.catalogVersion, legs: legs, transfers: trip.transfers,
                           walkingMeters: trip.walkingMeters, exceedsPreferences: trip.exceedsPreferences)
    }

    static var url: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return folder.appendingPathComponent("active-trip.json")
    }

    /// Una sola cola en orden: un borrado nunca se adelanta a un guardado pendiente.
    private static let queue = DispatchQueue(label: "trip-snapshot", qos: .utility)

    static func save(_ snapshot: TripSnapshot, to url: URL = url) {
        queue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Espera a que terminen los guardados y borrados pendientes (para pruebas).
    static func flush() { queue.sync {} }

    /// El viaje guardado si es reciente (menos de 6 h); uno viejo se descarta.
    static func load(from url: URL = url, now: Date = Date()) -> TripSnapshot? {
        flush()
        guard let data = try? Data(contentsOf: url), let snapshot = try? JSONDecoder().decode(TripSnapshot.self, from: data),
              now.timeIntervalSince(snapshot.savedAt) < 6 * 3600, snapshot.trip.legs.indices.contains(snapshot.index) else {
            return nil
        }
        return snapshot
    }

    static func clear(at url: URL = url) {
        queue.async { try? FileManager.default.removeItem(at: url) }
    }
}
