import Foundation

struct WalkingDestination: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let point: GeoPoint
    var purpose: Purpose = .stop
    enum Purpose: Sendable { case stop, suggestedAccess, destination }
    var title: String { purpose == .stop ? "Ir a la parada" : purpose == .suggestedAccess ? "Ir al punto sugerido" : "Ir al destino" }
    var endpointDescription: String { purpose == .stop ? "de la parada" : purpose == .suggestedAccess ? "del punto sugerido" : "del destino" }
    var arrival: String { purpose == .stop ? "Llegaste a la parada" : purpose == .suggestedAccess ? "Llegaste al punto sugerido" : "Llegaste al destino" }
}

struct WalkingStep: Codable, Sendable {
    let instruction: String
    let endDistance: Double
}

struct WalkingRoute: Codable, Sendable {
    let points: [GeoPoint]
    let steps: [WalkingStep]
    let duration: TimeInterval
    /// Se mide una sola vez: el planificador y las vistas la consultan muchas veces.
    let length: Double
    /// Caminata aproximada (línea recta con el rodeo típico medido), sin consultar a Apple Maps: el límite de
    /// consultas por minuto se había agotado. Se confirma después, antes de guiarte por ella.
    let estimated: Bool

    init(points: [GeoPoint], steps: [WalkingStep], duration: TimeInterval) {
        self.points = points
        self.steps = steps
        self.duration = duration
        length = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        estimated = false
    }

    /// Caminata aproximada de `meters` entre dos puntos, al ritmo típico a pie.
    static func estimate(from: GeoPoint, to: GeoPoint, meters: Double) -> WalkingRoute {
        WalkingRoute(points: [from, to], meters: meters)
    }

    private init(points: [GeoPoint], meters: Double) {
        self.points = points
        steps = []
        length = meters
        duration = meters / 1.3
        estimated = true
    }

    private enum CodingKeys: String, CodingKey { case points, steps, duration, length, estimated }

    /// Los viajes guardados antes de existir `estimated` se siguen pudiendo retomar.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        points = try values.decode([GeoPoint].self, forKey: .points)
        steps = try values.decode([WalkingStep].self, forKey: .steps)
        duration = try values.decode(TimeInterval.self, forKey: .duration)
        length = try values.decodeIfPresent(Double.self, forKey: .length)
            ?? zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        estimated = try values.decodeIfPresent(Bool.self, forKey: .estimated) ?? false
    }
}

/// Consultas reales de caminatas a Apple Maps en el último minuto, en toda la app. Apple corta en 50 por minuto
/// y luego hace esperar hasta que se reinicia la ventana: un viaje largo que pedía 70 quedaba detenido 2 min.
/// El planificador consulta el cupo antes de pedir; sin cupo, estima la caminata y la confirma después.
final class WalkRequestLedger: @unchecked Sendable {
    static let shared = WalkRequestLedger(limit: 45)
    private let lock = NSLock()
    private let limit: Int
    private let window: TimeInterval
    private var stamps: [Date] = []
    private var blockedUntil = Date.distantPast

    init(limit: Int, window: TimeInterval = 60) {
        self.limit = limit
        self.window = window
    }

    private func prune(_ now: Date) { stamps.removeAll { now.timeIntervalSince($0) >= window } }

    /// Una consulta real enviada.
    func record(at now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        prune(now)
        stamps.append(now)
    }

    /// Apple avisó que está limitando: no se pide nada más hasta que pase la ventana.
    func exhaust(for seconds: TimeInterval = 60, at now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        blockedUntil = max(blockedUntil, now.addingTimeInterval(seconds))
    }

    /// Si queda cupo para `count` consultas más (dejando `reserve` libres para otros usos).
    func available(_ count: Int = 1, reserve: Int = 0, at now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        prune(now)
        return now >= blockedUntil && stamps.count + count + reserve <= limit
    }

    /// Cuándo vuelve a haber cupo para `count` consultas.
    func nextAvailable(_ count: Int = 1, at now: Date = Date()) -> Date {
        lock.lock(); defer { lock.unlock() }
        prune(now)
        var date = max(now, blockedUntil)
        let excess = stamps.count + count - limit
        if excess > 0 { date = max(date, stamps.sorted()[excess - 1].addingTimeInterval(window)) }
        return date
    }
}

struct WalkingFix {
    let point: GeoPoint
    let accuracy: Double
    let timestamp: Date
    var course: Double = -1
    var speed: Double = -1
    func isPlausible(after previous: WalkingFix?) -> Bool {
        guard let previous else { return true }
        let interval = timestamp.timeIntervalSince(previous.timestamp)
        return interval > 0 && point.distance(to: previous.point) <= max(25, interval * 4 + accuracy + previous.accuracy)
    }
    func isReliable(at now: Date) -> Bool {
        accuracy.isFinite && accuracy >= 0 && accuracy <= 50 &&
        timestamp.timeIntervalSince(now) <= 2 && now.timeIntervalSince(timestamp) < 10 &&
        point.latitude.isFinite && point.longitude.isFinite &&
        abs(point.latitude) <= 90 && abs(point.longitude) <= 180
    }
}

enum WalkingPolicy {
    static let maneuverDistance = 30.0
    static let idleTimeout: TimeInterval = 900
    static let sessionTimeout: TimeInterval = 7200
    static let retryDelays: [TimeInterval] = [30, 60, 120]
}

struct WalkingProgress {
    var traveled = 0.0
    var remaining = 0.0
    var stepIndex = 0
    var stepRemaining = 0.0
    var offRoute = false
    var arrived = false
}

struct WalkingProgressEngine {
    let route: WalkingRoute
    let destination: WalkingDestination
    private(set) var progress = WalkingProgress()
    private var previous: WalkingFix?
    private var offSince: Date?
    private var offCount = 0
    private var arrivalSince: Date?
    private var arrivalCount = 0
    private var pendingStep: Int?
    private var stepCount = 0

    init(route: WalkingRoute, destination: WalkingDestination) {
        self.route = route
        self.destination = destination
        progress.remaining = route.length
        progress.stepRemaining = route.steps.first?.endDistance ?? route.length
    }

    mutating func update(_ fix: WalkingFix, now: Date) -> WalkingProgress? {
        guard fix.isReliable(at: now), route.points.count >= 2 else {
            offSince = nil; offCount = 0; arrivalSince = nil; arrivalCount = 0
            pendingStep = nil; stepCount = 0
            return nil
        }
        if let previous {
            let dt = fix.timestamp.timeIntervalSince(previous.timestamp)
            guard dt > 0 else { return nil }
            guard fix.point.distance(to: previous.point) <= max(25, dt * 4 + fix.accuracy + previous.accuracy) else { return nil }
        }
        let maxAdvance = previous.map { max(15, fix.timestamp.timeIntervalSince($0.timestamp) * 4 + fix.accuracy) } ?? 50
        let projection = project(fix.point, advance: maxAdvance)
        let corridor = max(35, 2 * fix.accuracy)
        if projection.distance > corridor {
            if offSince == nil { offSince = now }
            offCount += 1
        } else {
            offSince = nil; offCount = 0
            if projection.along <= progress.traveled + maxAdvance {
                progress.traveled = max(progress.traveled, projection.along)
            }
        }
        previous = fix
        progress.remaining = max(0, route.length - progress.traveled)
        progress.offRoute = offCount >= 3 && now.timeIntervalSince(offSince ?? now) >= 8
        let next = route.steps.firstIndex { $0.endDistance > progress.traveled + 5 } ?? max(0, route.steps.count - 1)
        if next > progress.stepIndex {
            if pendingStep == next { stepCount += 1 } else { pendingStep = next; stepCount = 1 }
            if stepCount >= 3 { progress.stepIndex = min(progress.stepIndex + 1, next); pendingStep = nil; stepCount = 0 }
        } else { pendingStep = nil; stepCount = 0 }
        progress.stepRemaining = max(0, (route.steps.indices.contains(progress.stepIndex) ? route.steps[progress.stepIndex].endDistance : route.length) - progress.traveled)
        let endpointNear = route.points.last.map { $0.distance(to: destination.point) <= 25 } ?? false
        if endpointNear && !progress.offRoute && fix.accuracy <= 20 && fix.point.distance(to: destination.point) <= 25 && progress.remaining <= 40 {
            if arrivalSince == nil { arrivalSince = now }
            arrivalCount += 1
        } else { arrivalSince = nil; arrivalCount = 0 }
        progress.arrived = arrivalCount >= 3 && now.timeIntervalSince(arrivalSince ?? now) >= 5
        return progress
    }

    private func project(_ point: GeoPoint, advance: Double) -> (distance: Double, along: Double) {
        let scale = cos(point.latitude * .pi / 180)
        var cumulative = 0.0
        var candidates: [(distance: Double, along: Double)] = []
        for (a, b) in zip(route.points, route.points.dropFirst()) {
            let x = (b.longitude - a.longitude) * scale * 111_195
            let y = (b.latitude - a.latitude) * 111_195
            let px = (point.longitude - a.longitude) * scale * 111_195
            let py = (point.latitude - a.latitude) * 111_195
            let square = x*x + y*y
            let t = square > 0 ? min(1, max(0, (px*x + py*y) / square)) : 0
            let length = a.distance(to: b)
            candidates.append((hypot(px-t*x, py-t*y), cumulative + t*length))
            cumulative += length
        }
        let local = candidates.filter { $0.along >= progress.traveled - 30 && $0.along <= progress.traveled + max(80, advance) }
        guard let nearest = candidates.min(by: { $0.distance < $1.distance }) else { return (.infinity, progress.traveled) }
        guard let continuous = local.min(by: { $0.distance < $1.distance }),
              continuous.distance <= max(35, nearest.distance + 10) else {
            return (nearest.distance, progress.traveled)
        }
        return (nearest.distance, continuous.along)
    }
}

@MainActor protocol WalkingRouteProvider: AnyObject {
    func route(from: GeoPoint, to: WalkingDestination) async throws -> WalkingRoute
    func cancel()
}

/// Turno único para las caminatas de Apple Maps en toda la app: el viaje recomendado, la opción alternativa,
/// «ir a pie» y la guía a pie piden de a una, en orden de llegada. Con solicitudes simultáneas MapKit devolvía
/// rutas vacías o de otro par de puntos y acercaba la app a su límite de consultas.
@MainActor final class WalkingRequestGate {
    static let shared = WalkingRequestGate()
    private var busy = false
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    /// Espera el turno; si la tarea se cancela mientras espera, sale de la fila sin ocupar el turno.
    func acquire() async throws {
        try Task.checkCancellation()
        guard busy else { busy = true; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { waiting.append((id, continuation)) }
            }
        } onCancel: {
            Task { @MainActor in self.leave(id) }
        }
    }

    /// Cede el turno al siguiente de la fila.
    func release() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().continuation.resume() }
    }

    private func leave(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}


enum WalkingPhase { case locating, calculating, preview, navigating, paused, arrived, ended }
enum WalkingLocationState { case acquiring, imprecise, ready }
enum WalkingCalculationError { case network, unavailable, timeout }
enum WalkingStartDecision: Equatable { case locate, recalculate, start }

struct WalkingSessionStatus {
    var location = WalkingLocationState.acquiring
    var connected = true
    var calculating = false
    var error: WalkingCalculationError?
    var endpointGap = 0.0
    var terminal: String?
    var waitingToStart = false

    func messages(hasRoute: Bool, endpoint: String = "de la parada") -> [String] {
        if let terminal { return [terminal] }
        var result: [String] = []
        if location == .acquiring { result.append("Actualizando ubicación…") }
        if location == .imprecise { result.append("Ubicación imprecisa · Espera una señal más precisa") }
        if !connected { result.append(hasRoute ? "Sin conexión · No se puede recalcular" : "Sin conexión · Conéctate para calcular el camino") }
        if let error, connected || error != .network {
            switch error {
            case .network: result.append("No se pudo conectar. Vuelve a intentarlo.")
            case .unavailable: result.append("No se pudo obtener un camino a pie. Vuelve a intentarlo.")
            case .timeout: result.append("La consulta tardó demasiado. Vuelve a intentarlo.")
            }
        }
        if calculating { result.append(hasRoute ? "Recalculando…" : "Calculando camino…") }
        else if waitingToStart { result.append("Actualizando el punto de inicio…") }
        if endpointGap > 25 { result.append("El camino termina a \(WalkingFormat.distance(endpointGap)) \(endpoint).") }
        return result
    }
    func offersStart(phase: WalkingPhase) -> Bool { phase == .preview && error == nil }
    func offersRetry(phase: WalkingPhase) -> Bool {
        phase != .ended && phase != .arrived && phase != .paused && !waitingToStart && !calculating && error != nil
    }
    static func startDecision(fix: WalkingFix?, origin: GeoPoint?, now: Date) -> WalkingStartDecision {
        guard let fix, fix.isReliable(at: now) else { return .locate }
        guard let origin, fix.point.distance(to: origin) <= 25 else { return .recalculate }
        return .start
    }
}

enum WalkingFormat {
    /// Símbolo de giro para una indicación peatonal, en español o inglés según devuelva MapKit.
    static func turnSymbol(_ instruction: String) -> String {
        let text = instruction.lowercased()
        if text.contains("izquierda") || text.contains("left") { return "arrow.turn.up.left" }
        if text.contains("derecha") || text.contains("right") { return "arrow.turn.up.right" }
        if text.contains("llega") || text.contains("destino") || text.contains("arrive") { return "mappin.and.ellipse" }
        return "arrow.up"
    }

    /// Texto que se repite con otro aunque cambien acentos, mayúsculas, guiones o flechas.
    static func sameText(_ first: String, _ second: String) -> Bool {
        func plain(_ value: String) -> String {
            value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es_MX"))
                .filter { $0.isLetter || $0.isNumber }
        }
        return plain(first) == plain(second)
    }

    static func distance(_ meters: Double) -> String {
        guard meters.isFinite else { return "—" }
        let value = max(0, meters)
        if value < 1000 { return "\(Int(value.rounded())) m" }
        return String(format: "%.1f km", value / 1000).replacingOccurrences(of: ".", with: ",")
    }
    /// Minutos para métricas y chips: «4 min», «1 h 5 min»; «1 min» como mínimo.
    static func minutes(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "—" }
        let total = max(1, Int(ceil(seconds / 60)))
        return total < 60 ? "\(total) min" : "\(total / 60) h" + (total % 60 == 0 ? "" : " \(total % 60) min")
    }

    /// Hora de llegada estimada, «10:08».
    static func arrival(after seconds: Double, from now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_MX")
        formatter.dateFormat = "H:mm"
        return formatter.string(from: now.addingTimeInterval(seconds))
    }

    /// Traduce al español las indicaciones peatonales que MapKit entrega en el idioma del teléfono.
    static func spanish(_ instruction: String) -> String {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let rules: [(String, String)] = [
            (#"^(?:Turn|Take a) (?:slight )?right (?:onto|on) (.+)$"#, "Gira a la derecha en $1"),
            (#"^(?:Turn|Take a) (?:slight )?left (?:onto|on) (.+)$"#, "Gira a la izquierda en $1"),
            (#"^Slight right (?:onto|on) (.+)$"#, "Gira ligeramente a la derecha en $1"),
            (#"^Slight left (?:onto|on) (.+)$"#, "Gira ligeramente a la izquierda en $1"),
            (#"^(?:Turn|Take a) right$"#, "Gira a la derecha"),
            (#"^(?:Turn|Take a) left$"#, "Gira a la izquierda"),
            (#"^Continue (?:onto|on) (.+)$"#, "Continúa por $1"),
            (#"^Continue straight$"#, "Sigue derecho"),
            (#"^Head (north|south|east|west|northeast|northwest|southeast|southwest) (?:on|toward) (.+)$"#, "Camina hacia el $1 por $2"),
            (#"^Make a U-turn$"#, "Da la vuelta"),
            (#"^The destination is on your right$"#, "El destino está a tu derecha"),
            (#"^The destination is on your left$"#, "El destino está a tu izquierda"),
            (#"^Arrive at (?:the )?destination$"#, "Llegaste al destino"),
            (#"^Arrive at (.+)$"#, "Llegaste a $1"),
        ]
        let compass = ["north": "norte", "south": "sur", "east": "este", "west": "oeste", "northeast": "noreste",
                       "northwest": "noroeste", "southeast": "sureste", "southwest": "suroeste"]
        for (pattern, template) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            var result = template
            for group in stride(from: match.numberOfRanges - 1, through: 1, by: -1) {
                guard let range = Range(match.range(at: group), in: text) else { continue }
                let value = String(text[range])
                result = result.replacingOccurrences(of: "$\(group)", with: compass[value.lowercased()] ?? value)
            }
            return result
        }
        return text
    }

    static func duration(_ seconds: Double, arrived: Bool = false) -> String {
        if arrived { return "Llegaste" }
        guard seconds.isFinite else { return "—" }
        if seconds < 60 { return "Menos de 1 min" }
        return "\(Int(ceil(seconds / 60))) min aprox."
    }
}
