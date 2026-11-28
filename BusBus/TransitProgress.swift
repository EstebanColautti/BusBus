import Foundation

struct TransitRideProgress {
    let remaining: Double
    let offRoute: Bool
    /// Aviso principal: faltan ~2 min (o 600 m) para bajar. Una sola vez.
    let notifyAlighting: Bool
    /// Segundo aviso: «tu parada es la siguiente» (~150 m). Una sola vez.
    let notifyNext: Bool
    let passedStop: Bool
    /// Segundos estimados hasta la bajada con la velocidad real medida (o la típica si aún no hay medida).
    let secondsRemaining: Double
    /// Velocidad suavizada en m/s, nil hasta tener dos posiciones sobre el trazado.
    let speed: Double?
}

/// Detecta que bajaste junto a la parada. Antes bastaba estar detenido 20 s cerca de ella, y un semáforo o el
/// tráfico frente a la parada pasaban el viaje a la caminata aunque siguieras a bordo. Ahora se exige caminar
/// (3 lecturas seguidas a paso de persona) o seguir detenido 90 s; si el vehículo vuelve a avanzar, se reinicia.
struct AlightingDetector {
    private var nearSince: Date?
    private var walkingFixes = 0

    /// `speed` en m/s (negativa = sin dato). Devuelve true cuando la bajada queda confirmada.
    mutating func update(nearStop: Bool, speed: Double, at now: Date) -> Bool {
        guard nearStop else { nearSince = nil; walkingFixes = 0; return false }
        guard speed >= 0 else { return false }
        if speed >= 2.5 { nearSince = nil; walkingFixes = 0; return false }
        if nearSince == nil { nearSince = now }
        if speed >= 0.6 { walkingFixes += 1 }
        return walkingFixes >= 3 || now.timeIntervalSince(nearSince ?? now) >= 90
    }
}

/// Sigue un tramo a bordo sobre su trazado: avance, distancia restante, avisos de bajada y desvíos.
struct TransitProgressEngine {
    let path: [GeoPoint]
    let destination: GeoPoint
    /// Distancia acumulada al inicio de cada vértice: permite buscar solo cerca de la posición actual.
    private let cumulative: [Double]
    private let total: Double
    private var traveled = 0.0
    private var previous: WalkingFix?
    private var speed: Double?
    private var nearSince: Date?
    private var nearCount = 0
    private var notified = false
    private var nextCount = 0
    private var notifiedNext = false
    private var offSince: Date?
    private var offCount = 0
    private var passCount = 0

    /// Velocidad esperada de la ruta (la aprendida o la típica): piso de la estimación cuando el vehículo se detiene.
    let expectedSpeed: Double

    init(path: [GeoPoint], destination: GeoPoint, expectedSpeed: Double = TripCost.ridingSpeed) {
        self.path = path
        self.destination = destination
        self.expectedSpeed = expectedSpeed
        var sums = [0.0]
        for (a, b) in zip(path, path.dropFirst()) { sums.append(sums[sums.count - 1] + a.distance(to: b)) }
        cumulative = sums
        total = sums.last ?? 0
    }

    /// Segundos a bordo para `meters`: la velocidad medida, sin bajar del 70 % de la esperada
    /// (un semáforo o la subida no disparan la ETA) ni pasar de 20 m/s.
    static func seconds(for meters: Double, speed: Double?, expected: Double = TripCost.ridingSpeed) -> Double {
        let measured = speed.map { min(20, max(expected * 0.7, $0)) } ?? expected
        return meters / measured
    }

    mutating func update(_ fix: WalkingFix, now: Date) -> TransitRideProgress? {
        guard fix.isReliable(at: now), path.count > 1 else {
            nearSince = nil
            nearCount = 0
            return nil
        }
        if let previous {
            let interval = fix.timestamp.timeIntervalSince(previous.timestamp)
            guard interval > 0, fix.point.distance(to: previous.point) <= interval * 55 + fix.accuracy + previous.accuracy else {
                nearSince = nil
                nearCount = 0
                return nil
            }
        }
        let advance = previous.map { max(100, fix.timestamp.timeIntervalSince($0.timestamp) * 55 + fix.accuracy) } ?? 500
        // Ventana de búsqueda: solo los segmentos cerca de lo ya recorrido (antes se revisaba todo el trazado).
        let lower = max(0, traveled - 500), upper = traveled + advance + 500
        var start = 0, end = max(0, cumulative.count - 2)
        while start < end {
            let middle = (start + end) / 2
            if cumulative[middle + 1] < lower { start = middle + 1 } else { end = middle }
        }
        let scale = cos(fix.point.latitude * .pi / 180)
        var nearest = Double.infinity
        var chosen: (distance: Double, along: Double)?
        var index = start
        while index < path.count - 1, cumulative[index] <= upper {
            let a = path[index], b = path[index + 1]
            let x = (b.longitude - a.longitude) * scale * 111195
            let y = (b.latitude - a.latitude) * 111195
            let px = (fix.point.longitude - a.longitude) * scale * 111195
            let py = (fix.point.latitude - a.latitude) * 111195
            let squared = x*x + y*y
            let t = squared > 0 ? min(1, max(0, (px*x + py*y) / squared)) : 0
            let length = cumulative[index + 1] - cumulative[index]
            let distance = hypot(px - t*x, py - t*y)
            let along = cumulative[index] + t*length
            nearest = min(nearest, distance)
            if along >= traveled - 30 && along <= traveled + advance && distance < (chosen?.distance ?? .infinity) {
                chosen = (distance, along)
            }
            index += 1
        }
        let previousFix = previous
        previous = fix
        // Lejos del destino tras recorrer casi todo: se confirma con varias lecturas antes de avisar.
        let beyondEnd = traveled >= total - 40 && fix.point.distance(to: destination) > 150
        passCount = beyondEnd ? passCount + 1 : 0
        let passed = passCount >= 3

        guard nearest <= max(60, fix.accuracy * 2), let chosen,
              chosen.distance <= max(60, nearest + 10) else {
            nearSince = nil
            nearCount = 0
            if offSince == nil { offSince = now }
            offCount += 1
            // Una lectura suelta fuera del trazado es común (edificios, calafias que rodean); se exigen 3 en 15 s.
            let off = offCount >= 3 && now.timeIntervalSince(offSince ?? now) >= 15
            let remaining = max(0, total - traveled)
            return .init(remaining: remaining, offRoute: off, notifyAlighting: false, notifyNext: false, passedStop: passed,
                         secondsRemaining: Self.seconds(for: remaining, speed: speed, expected: expectedSpeed), speed: speed)
        }
        offSince = nil
        offCount = 0
        let gained = max(0, chosen.along - traveled)
        traveled = max(traveled, chosen.along)
        if let previousFix {
            let interval = fix.timestamp.timeIntervalSince(previousFix.timestamp)
            if interval > 0 {
                let sample = gained / interval
                // La medición empieza cuando el vehículo ya avanza: los segundos parados al subir no cuentan.
                if speed != nil || sample > 1 { speed = speed.map { 0.3 * sample + 0.7 * $0 } ?? sample }
            }
        }
        let remaining = max(0, total - traveled)
        let seconds = Self.seconds(for: remaining, speed: speed, expected: expectedSpeed)
        var notify = false
        let endpointNear = path.last!.distance(to: destination) <= 25
        if endpointNear && (seconds <= 120 || remaining <= 600) {
            nearCount += 1
            if nearSince == nil { nearSince = fix.timestamp }
            if nearCount >= 3, fix.timestamp.timeIntervalSince(nearSince!) >= 5, !notified {
                notified = true
                notify = true
            }
        } else { nearSince = nil; nearCount = 0 }
        var next = false
        if endpointNear && remaining <= 150 {
            nextCount += 1
            if nextCount >= 2, !notifiedNext { notifiedNext = true; next = true }
        } else { nextCount = 0 }
        return .init(remaining: remaining, offRoute: false, notifyAlighting: notify, notifyNext: next, passedStop: passed,
                     secondsRemaining: seconds, speed: speed)
    }
}
