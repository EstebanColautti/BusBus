import SwiftUI
import MapKit
import CoreLocation
import UserNotifications
import Combine
import Accessibility

@MainActor final class TripTravelController: ObservableObject {
    /// Cambia solo al confirmar con Apple Maps una caminata que se había estimado.
    @Published private(set) var trip: PlannedTrip
    @Published private(set) var index = 0
    @Published private(set) var aboard = false
    @Published private(set) var message = ""
    /// Metros que faltan a bordo (con seguimiento).
    @Published private(set) var remaining: Double?
    /// Segundos que faltan a bordo con la velocidad real medida.
    @Published private(set) var rideSeconds: Double?
    /// Metros que faltan de la caminata actual (con seguimiento).
    @Published private(set) var walkRemaining: Double?
    @Published private(set) var paused = false
    @Published private(set) var point: GeoPoint?
    @Published private(set) var locationCurrent = false
    @Published private(set) var missedStop = false
    /// Permiso que falta para que el viaje funcione completo (avisos, actividad en vivo, ubicación precisa).
    @Published private(set) var permissionNotice: String?
    let destinationName: String
    private var locations: any NavigationLocationProvider
    private let fixture: Bool
    private let activity = NavigationActivityController()
    private var timer: Task<Void, Never>?
    /// Pide la caminata real de un tramo que se estimó por falta de cupo en Apple Maps.
    private var walkRequest: Task<Void, Never>?
    private var path: [GeoPoint] = []
    private var engine: TransitProgressEngine?
    private var walkEngine: WalkingProgressEngine?
    private var previous: WalkingFix?
    private var started = Date()
    private var movement = Date()
    private var movementPoint: GeoPoint?
    /// Cuándo empezó la espera en la parada: para aprender cuánto tarda en pasar cada ruta.
    private var waitStarted: Date?
    /// Para aprender: cuándo subiste (velocidad real de la ruta) y cuándo empezó la caminata (tu ritmo).
    private var boardedAt: Date?
    private var walkStarted: Date?
    /// Lecturas seguidas a velocidad de vehículo sobre el trazado (detección de subida).
    private var movingCount = 0
    /// Detección de bajada junto a la parada.
    private var alighting = AlightingDetector()
    private let session = UUID().uuidString
    private var active = true
    private var requestedNotifications = false
    private var resumeAboard = false
    /// Para pedir la ubicación al empezar el viaje si aún no se decidió. Con «Al usar la app» basta: la sesión de
    /// actividad en segundo plano (`CLBackgroundActivitySession`) sigue el viaje con la pantalla bloqueada.
    private let authorization = CLLocationManager()

    init(trip: PlannedTrip, destinationName: String = "", resume: TripSnapshot? = nil) {
        self.trip = trip
        self.destinationName = destinationName.isEmpty ? "Tu destino" : destinationName
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        fixture = arguments.contains("--capture-catalog")
        if fixture {
            locations = FixtureNavigationLocationProvider(destination: .init(id: "fixture", name: "Parada de ejemplo",
                point: .init(latitude: 32.51, longitude: -117)))
        } else {
            let native = AppleNavigationLocationProvider()
            native.transportMode()
            locations = native
        }
        #else
        fixture = false
        let native = AppleNavigationLocationProvider()
        native.transportMode()
        locations = native
        #endif
        if let resume, trip.legs.indices.contains(resume.index) {
            index = resume.index
            resumeAboard = resume.aboard
        }
        connectLocations()
        #if DEBUG
        writeDemoPath()
        #endif
    }

    #if DEBUG
    /// Capturas de demostración: deja los tramos del viaje en un archivo para que el GPS simulado los recorra.
    private func writeDemoPath() {
        guard ProcessInfo.processInfo.arguments.contains("--demo-trip"),
              let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                .appendingPathComponent("demo-trip.json") else { return }
        let legs: [[String: Any]] = trip.legs.map { leg in
            switch leg {
            case .walk(_, _, let route):
                return ["kind": "walk", "points": route.points.map { [$0.latitude, $0.longitude] }]
            case .ride(let service, let stops):
                let points = service.section(through: stops) ?? stops.map(\.point)
                return ["kind": "ride", "points": points.map { [$0.latitude, $0.longitude] }]
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: legs) { try? data.write(to: output) }
    }
    #endif

    private static let locationErrorMessage = "No se pudo actualizar tu ubicación."

    private func connectLocations() {
        locations.onFix = { [weak self] fix in self?.receive(fix) }
        locations.onDenied = { [weak self] in
            self?.pause("La ubicación está desactivada. Puedes confirmar cada etapa manualmente.")
        }
        locations.onError = { [weak self] _ in self?.message = Self.locationErrorMessage }
    }
    var leg: TripLeg? { trip.legs.indices.contains(index) ? trip.legs[index] : nil }
    var finished: Bool { index >= trip.legs.count }
    var locationIsCurrent: Bool { locationCurrent && previous?.isReliable(at: Date()) == true }

    func previousLeg(from expected: Int) {
        guard active, expected == index, index > 0 else { return }
        stopTracking()
        index -= 1
        resetStage()
        enterStage()
    }

    func advance(from expected: Int) {
        guard active, expected == index, index < trip.legs.count else { return }
        if aboard, !paused, case .ride(let service, _)? = leg, let boardedAt, let meters = leg?.distance {
            RouteLearning.shared.recordRide(meters: meters, seconds: Date().timeIntervalSince(boardedAt),
                                            route: service.catalogRouteID ?? service.id)
        }
        stopTracking()
        index += 1
        resetStage()
        enterStage()
    }

    private func resetStage() {
        message = ""
        remaining = nil
        rideSeconds = nil
        walkRemaining = nil
        paused = false
        engine = nil
        walkEngine = nil
        missedStop = false
        movingCount = 0
        alighting = AlightingDetector()
        waitStarted = nil
        boardedAt = nil
        walkStarted = nil
    }

    /// Cada etapa arranca su propio seguimiento: caminata hacia la parada, espera (para detectar la subida) o viaje a bordo.
    private func enterStage() {
        defer { publish(); save() }
        guard active, !finished, let leg else { return }
        switch leg {
        case .walk(_, _, let route):
            guard !fixture, route.points.count > 1 else { return }
            let last = route.points.last!
            let toStop = index + 1 < trip.legs.count
            walkEngine = WalkingProgressEngine(route: route, destination: .init(id: "leg-\(index)", name: toStop ? "Parada" : destinationName,
                                                                                 point: last, purpose: toStop ? .stop : .destination))
            walkRemaining = route.length
            walkStarted = Date()
            (locations as? AppleNavigationLocationProvider)?.walkingMode()
            startTracking(limit: max(1800, route.duration * 3))
            if route.estimated { confirmWalk(at: index) }
        case .ride(let service, let stops):
            waitStarted = Date()
            path = service.section(through: stops) ?? []
            if path.count > 1, let end = stops.last?.point {
                engine = TransitProgressEngine(path: path, destination: end,
                                               expectedSpeed: RouteLearning.shared.speed(for: service.catalogRouteID ?? service.id))
            }
            guard !fixture, engine != nil else { return }
            // En la parada: se escucha la ubicación para notar cuando el vehículo arranca contigo a bordo.
            (locations as? AppleNavigationLocationProvider)?.transportMode()
            startTracking(limit: 3600)
        }
    }

    /// Mientras llega, se sigue la línea recta estimada; con la caminata real se rehace el seguimiento de la etapa.
    private func confirmWalk(at stage: Int) {
        walkRequest?.cancel()
        guard case .walk(let from, let to, _)? = leg else { return }
        let provider = AppleWalkingRouteProvider()
        walkRequest = Task { [weak self] in
            for attempt in 0..<4 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 15_000_000_000) }
                let wait = WalkRequestLedger.shared.nextAvailable().timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                guard !Task.isCancelled, let self, self.active, self.index == stage else { return }
                guard let measured = try? await provider.route(from: from, to: .init(id: "leg-\(stage)", name: "Parada", point: to)),
                      let fitted = measured.fitted(from: from, to: to) else { continue }
                guard !Task.isCancelled, self.active, self.index == stage, case .walk? = self.leg else { return }
                self.trip = self.trip.replacingWalk(at: stage, with: fitted)
                let toStop = stage + 1 < self.trip.legs.count
                self.walkEngine = WalkingProgressEngine(route: fitted, destination: .init(id: "leg-\(stage)", name: toStop ? "Parada" : self.destinationName,
                                                                                            point: fitted.points.last!, purpose: toStop ? .stop : .destination))
                if let previous = self.previous, let progress = self.walkEngine?.update(previous, now: Date()) {
                    self.walkRemaining = progress.remaining
                } else {
                    self.walkRemaining = fitted.length
                }
                self.publish(); self.save()
                return
            }
        }
    }

    /// `detected`: la subida la notó el seguimiento (se conserva el avance ya medido).
    func board(from expected: Int, detected: Bool = false) {
        guard active, expected == index, (!aboard || paused), case .ride(let service, let stops)? = leg else { return }
        let resuming = aboard
        if !resuming, let waitStarted {
            RouteLearning.shared.record(Date().timeIntervalSince(waitStarted), for: service.catalogRouteID ?? service.id)
        }
        waitStarted = nil
        if !resuming { boardedAt = Date() }
        aboard = true
        paused = false
        started = Date()
        movement = Date()
        alighting = AlightingDetector()
        if !resuming && !detected {
            previous = nil
            engine = nil
        }
        path = service.section(through: stops) ?? []
        defer { publish(); save() }
        guard path.count > 1 else {
            message = "Confirma tu bajada en la parada indicada. No hay un trazado continuo para seguir este tramo."
            return
        }
        if engine == nil, let destination = stops.last?.point {
            engine = TransitProgressEngine(path: path, destination: destination,
                                           expectedSpeed: RouteLearning.shared.speed(for: service.catalogRouteID ?? service.id))
        }
        #if DEBUG
        if fixture, let boarding = stops.first?.point {
            locations.stop()
            locations = FixtureNavigationLocationProvider(destination: .init(id: "ride", name: "Parada de ejemplo",
                point: .init(latitude: boarding.latitude + 0.001, longitude: boarding.longitude)))
            connectLocations()
        }
        #endif
        (locations as? AppleNavigationLocationProvider)?.transportMode()
        if detected { message = "Detectamos que ya vas a bordo." }
        // Pausa inteligente: según lo que dura el viaje, no un tope fijo de 15 min (un embotellamiento lo cortaba).
        startTracking(limit: max(7200, (trip.duration ?? 0) * 3))
    }

    private func startTracking(limit: TimeInterval) {
        locations.start()
        locations.enableBackground()
        timer?.cancel()
        let begin = Date()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                if Date().timeIntervalSince(begin) >= limit || (aboard && Date().timeIntervalSince(movement) >= 1500) {
                    pause("Seguimiento pausado para cuidar la batería. Confirma que quieres continuar.")
                    return
                }
                if aboard, previous.map({ !$0.isReliable(at: Date()) }) ?? true {
                    locationCurrent = false
                    message = "Ubicación sin actualizar. Puedes confirmar tu bajada manualmente."
                    publish(locationCurrent: false)
                }
            }
        }
    }

    /// Al empezar el viaje: pide permisos, publica la actividad en vivo y arranca el seguimiento de la etapa.
    func start() {
        guard active else { return }
        if resumeAboard {
            resumeAboard = false
            enterStage()
            board(from: index)
        } else if timer == nil && engine == nil && walkEngine == nil {
            enterStage()
        }
        guard !fixture, !requestedNotifications else { return }
        requestedNotifications = true
        switch authorization.authorizationStatus {
        case .notDetermined: authorization.requestWhenInUseAuthorization()
        default: break
        }
        Task { [weak self] in
            let center = UNUserNotificationCenter.current()
            if await center.authorizationStatus() == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            await self?.checkPermissions()
        }
    }

    /// Avisa, sin bloquear el viaje, qué permiso conviene activar en Ajustes.
    func checkPermissions() async {
        guard !fixture else { return }
        let notifications = await UNUserNotificationCenter.current().authorizationStatus()
        let location = CLLocationManager()
        let missing = [
            location.authorizationStatus == .denied || location.authorizationStatus == .restricted ? "la ubicación" : nil,
            location.accuracyAuthorization == .reducedAccuracy ? "la ubicación precisa" : nil,
            notifications == .denied ? "las notificaciones" : nil,
            NavigationActivityController.enabled ? nil : "las actividades en vivo",
        ].compactMap { $0 }
        permissionNotice = missing.isEmpty ? nil
            : "Activa " + ListFormatter.localizedString(byJoining: missing) + " en Ajustes para que te avisemos de tu parada."
    }

    // MARK: Tiempos y actividad en vivo

    /// Segundos que faltan para llegar: la etapa actual (o lo que queda a bordo), la espera si aún no sube y las etapas siguientes.
    func remainingSeconds(stageSeconds: Double, waiting: Bool) -> Double {
        let later = trip.legs.indices.filter { $0 > index }.map { trip.legs[$0] }
        return stageSeconds + (waiting ? (leg?.wait ?? TripCost.boardingWait) : 0) + later.reduce(0.0) { $0 + ($1.duration ?? 0) + $1.wait }
    }

    /// Lo que falta de la caminata actual, en segundos (proporcional al trazado si hay seguimiento).
    func walkSeconds(_ route: WalkingRoute) -> Double {
        let total = route.duration * RouteLearning.shared.walkingPace
        guard let walkRemaining, route.length > 0 else { return total }
        return total * min(1, walkRemaining / route.length)
    }

    private func stopLabel(_ stop: TransitStop?) -> String {
        guard let stop else { return "la parada" }
        return stop.suggested ? "la parada sugerida" : stop.name
    }

    private func publish(locationCurrent: Bool = true) {
        guard active else { return }
        let stages = trip.legs.count
        let state: NavigationAttributes.ContentState
        if finished {
            state = .init(kind: .arrived, title: "Llegaste a tu destino", detail: destinationName,
                          stage: stages, stages: stages, arrival: nil, meters: 0)
        } else if paused {
            state = .init(kind: .paused, title: "Seguimiento pausado", detail: "Abre BusBus para continuar",
                          stage: index, stages: stages, arrival: nil, meters: Int(remaining ?? walkRemaining ?? 0))
        } else {
            switch leg {
            case .walk(_, _, let route)?:
                let next = index + 1 < stages ? "Camina a la parada" : "Camina a tu destino"
                let first = route.steps.first.map { WalkingFormat.spanish($0.instruction) }
                let meters = walkRemaining ?? route.length
                state = .init(kind: .walk, title: first ?? next, detail: "Caminata · faltan " + WalkingFormat.distance(meters),
                              stage: index, stages: stages,
                              arrival: Date().addingTimeInterval(remainingSeconds(stageSeconds: walkSeconds(route), waiting: false)),
                              meters: Int(meters))
            case .ride(let service, let stops)?:
                let meters = aboard ? (remaining ?? leg?.distance ?? 0) : (leg?.distance ?? 0)
                let seconds = aboard ? (rideSeconds ?? meters / TripCost.ridingSpeed) : meters / TripCost.ridingSpeed
                state = .init(kind: aboard ? .ride : .wait,
                              title: aboard ? "Baja en " + stopLabel(stops.last) : "Sube en " + stopLabel(stops.first),
                              detail: service.shortName + (aboard ? " · faltan " + WalkingFormat.distance(meters) : " · Por subir"),
                              stage: index, stages: stages,
                              arrival: Date().addingTimeInterval(remainingSeconds(stageSeconds: seconds, waiting: !aboard)),
                              meters: Int(meters))
            case nil:
                return
            }
        }
        activity.show(destination: destinationName, state: state, locationCurrent: locationCurrent)
    }

    // MARK: Viaje guardado

    /// Guarda la etapa actual: si iOS cierra la app en segundo plano, el viaje se retoma al volver a abrirla.
    private func save() {
        guard active, !fixture else { return }
        #if DEBUG
        // Las pruebas de interfaz no dejan viajes guardados que aparezcan al abrir la app.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing") && !arguments.contains("--restore-trip") { return }
        #endif
        if finished { TripSnapshot.clear(); return }
        TripSnapshot.save(.init(trip: trip, index: index, aboard: aboard, destinationName: destinationName, savedAt: Date()))
    }

    func resume() {
        guard aboard && paused else { return }
        board(from: index)
    }
    func finish() {
        if finished {
            let stages = trip.legs.count
            activity.end(message: "Viaje finalizado", final: .init(kind: .arrived, title: "Llegaste a tu destino",
                detail: destinationName, stage: stages, stages: stages, arrival: nil, meters: 0))
        } else {
            activity.end(message: "Viaje finalizado")
        }
        active = false
        stopTracking()
        if !fixture { TripSnapshot.clear() }
        let identifiers = trip.legs.indices.flatMap { [session + "-\($0)", session + "-\($0)-next", session + "-\($0)-walk"] }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }
    private func pause(_ text: String) {
        locations.stop()
        timer?.cancel()
        timer = nil
        paused = true
        locationCurrent = false
        message = text
        publish(locationCurrent: false)
    }
    private func stopTracking() {
        walkRequest?.cancel()
        walkRequest = nil
        locations.stop()
        timer?.cancel()
        timer = nil
        aboard = false
        locationCurrent = false
        previous = nil
    }

    private func notify(_ suffix: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(.init(identifier: session + "-\(index)" + suffix, content: content, trigger: nil)) { @Sendable _ in }
    }

    private func receive(_ fix: WalkingFix) {
        guard active, !paused, let leg else { return }
        if message == Self.locationErrorMessage { message = "" }
        switch leg {
        case .walk:
            receiveWalking(fix)
        case .ride(let service, let stops):
            if aboard { receiveRide(fix, stops: stops) } else { receiveWaiting(fix, service: service) }
        }
    }

    /// Caminata: avance hacia la parada y llegada detectada (pasa sola a la espera del transporte).
    private func receiveWalking(_ fix: WalkingFix) {
        guard var walkEngine, let progress = walkEngine.update(fix, now: Date()) else { return }
        self.walkEngine = walkEngine
        previous = fix
        point = fix.point
        locationCurrent = true
        walkRemaining = progress.remaining
        publish()
        guard progress.arrived else { return }
        if case .walk(_, _, let route)? = leg, let walkStarted {
            RouteLearning.shared.recordWalk(expected: route.duration, actual: Date().timeIntervalSince(walkStarted))
        }
        let stage = index
        if index + 1 < trip.legs.count, case .ride(let service, _) = trip.legs[index + 1] {
            notify("-walk", title: "Llegaste a la parada", body: "Espera la " + service.shortName + ". Te avisamos cuando debas bajar.")
            advance(from: stage)
            message = "Llegaste a la parada. Espera la " + service.shortName + "."
        } else {
            advance(from: stage)
        }
    }

    /// En la parada: si avanzas sobre el recorrido a velocidad de vehículo (3 lecturas), ya subiste.
    private func receiveWaiting(_ fix: WalkingFix, service: TripService) {
        guard var probe = engine, let progress = probe.update(fix, now: Date()) else { return }
        engine = probe
        previous = fix
        point = fix.point
        locationCurrent = true
        let fast = max(fix.speed, progress.speed ?? 0) >= 4
        let alongRoute = !progress.offRoute && RouteMeasure(path).length - progress.remaining >= 80
        movingCount = fast && alongRoute ? movingCount + 1 : 0
        if movingCount >= 3 { board(from: index, detected: true) }
    }

    private func receiveRide(_ fix: WalkingFix, stops: [TransitStop]) {
        guard let stop = stops.last else { return }
        guard let progress = engine?.update(fix, now: Date()) else {
            locationCurrent = false
            message = "Ubicación sin actualizar. Puedes confirmar tu bajada manualmente."
            publish(locationCurrent: false)
            return
        }
        previous = fix
        point = fix.point
        locationCurrent = true
        if movementPoint == nil || movementPoint!.distance(to: fix.point) >= max(10, fix.accuracy) {
            movementPoint = fix.point
            movement = Date()
        }
        remaining = progress.remaining
        rideSeconds = progress.secondsRemaining
        missedStop = progress.passedStop
        defer { publish() }
        if progress.passedStop {
            message = stop.suggested ? "Parece que pasaste el punto de bajada sugerido. Puedes volver a planear desde tu ubicación." : "Parece que pasaste tu parada. Puedes volver a planear desde tu ubicación."
            return
        }
        guard !progress.offRoute else {
            message = stop.suggested ? "Tu ubicación no coincide con el recorrido. Revisa el punto de bajada sugerido." : "Tu ubicación no coincide con el recorrido. Revisa la parada de bajada."
            return
        }
        let soon = progress.secondsRemaining <= 120 || progress.remaining <= 600
        message = stop.suggested
            ? (soon ? "Se acerca el punto de bajada sugerido. Confirma con el conductor." : "Continúa hasta el punto de bajada sugerido.")
            : (soon ? "Se acerca tu parada. Baja en " : "Baja en ") + stop.name
        if progress.notifyAlighting {
            notify("", title: stop.suggested ? "Se acerca tu bajada" : "Se acerca tu parada",
                   body: "Faltan unos " + WalkingFormat.minutes(progress.secondsRemaining) + ". Avisa al conductor que bajas.")
        }
        if progress.notifyNext {
            notify("-next", title: "Tu parada es la siguiente", body: stop.suggested ? "Pide la bajada en el punto sugerido." : "Pide la bajada en " + stop.name + ".")
        }
        // Bajada detectada: junto a la parada y caminando (o detenido mucho rato), no solo detenido un momento.
        let nearStop = progress.remaining <= 80 && fix.point.distance(to: stop.point) <= 80
        if alighting.update(nearStop: nearStop, speed: fix.speed, at: Date()) {
            let stage = index
            advance(from: stage)
            message = "Bajaste en " + stopLabel(stop) + "."
        }
    }
}

struct TripTravelView: View {
    private let onReplan: ((GeoPoint) -> Void)?
    private let destinationName: String
    private let inlineFinish: () -> Void
    private let onStageChange: ((Int) -> Void)?
    @StateObject private var model: TripTravelController
    @Environment(\.appTabs) private var appTabs
    @State private var confirmFinish = false
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stopNames: [String: String] = [:]
    @State private var showingSteps = false
    @AccessibilityFocusState private var stageFocused: Bool
    init(trip: PlannedTrip, destinationName: String = "Destino", resume: TripSnapshot? = nil, onReplan: ((GeoPoint) -> Void)? = nil,
         inlineFinish: @escaping () -> Void, onStageChange: ((Int) -> Void)? = nil) {
        self.inlineFinish = inlineFinish
        self.onStageChange = onStageChange
        self.onReplan = onReplan
        self.destinationName = destinationName
        _model = StateObject(wrappedValue: TripTravelController(trip: trip, destinationName: destinationName, resume: resume))
    }

    private var currentStatus: String {
        if model.finished { return "Viaje finalizado" }
        switch model.leg {
        case .walk: return "Caminata"
        case .ride: return model.paused ? "Seguimiento pausado" : (model.aboard ? "En transporte" : "Por subir")
        case nil: return "Trayecto en curso"
        }
    }

    // MARK: Presentación por etapas

    /// «Sube en Parada X» o, si la parada es sugerida, «Sube cerca de Calle Y».
    private func stopPhrase(_ verb: String, _ stop: TransitStop?) -> String {
        guard let stop else { return verb + " en la parada" }
        if !stop.suggested { return verb + " en " + stop.name }
        return stopNames[stop.id].map { verb + " cerca de " + $0 } ?? verb + " en la parada sugerida"
    }

    private func resolveStopNames() async {
        guard case .ride(_, let stops)? = model.leg else { return }
        for stop in [stops.first, stops.last].compactMap({ $0 }) where stop.suggested && stopNames[stop.id] == nil {
            let place = await CLGeocoder().placeNames(at: CLLocation(latitude: stop.point.latitude, longitude: stop.point.longitude))
            if let street = place?.thoroughfare ?? place?.subLocality { stopNames[stop.id] = street }
        }
    }

    /// Tira de etapas: lila las hechas, el color de su tipo la actual y gris las pendientes.
    private var stageStrip: some View {
        HStack(spacing: 4) {
            ForEach(Array(model.trip.legs.enumerated()), id: \.offset) { item in
                let done = model.finished || item.offset < model.index
                let current = !model.finished && item.offset == model.index
                Capsule()
                    .fill(done ? AppDesign.accent : current ? (item.element.isWalk ? AppNoticeTone.caution.accent : AppDesign.primary)
                                                         : Color(uiColor: .tertiarySystemFill))
                    .frame(height: 5)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : AppDesign.navigationMotion, value: model.index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progreso por etapas del viaje")
        .accessibilityValue(model.finished ? "Completado" : "Etapa \(model.index + 1) de \(model.trip.legs.count)")
        .accessibilityIdentifier("trip-stage-strip")
    }

    private var shareText: String {
        if model.finished { return "Llegué a " + destinationName + " (BusBus)." }
        let seconds: Double? = {
            guard let leg = model.leg else { return nil }
            switch leg {
            case .walk(_, _, let route): return model.remainingSeconds(stageSeconds: model.walkSeconds(route), waiting: false)
            case .ride:
                let meters = model.remaining ?? leg.distance ?? 0
                return model.remainingSeconds(stageSeconds: model.rideSeconds ?? meters / TripCost.ridingSpeed, waiting: !model.aboard)
            }
        }()
        let arrival = seconds.map { ", llego a las " + WalkingFormat.arrival(after: $0) } ?? ""
        return "Voy en camino a " + destinationName + arrival + " (BusBus)."
    }

    /// Todas las indicaciones de la caminata, al tocar la indicación actual.
    private func stepsSheet(_ steps: [String]) -> some View {
        NavigationStack {
            List {
                ForEach(Array(steps.enumerated()), id: \.offset) { step in
                    Label {
                        Text(step.element).font(AppDesign.body)
                    } icon: {
                        Image(systemName: WalkingFormat.turnSymbol(step.element)).foregroundStyle(AppDesign.primaryInk)
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Indicaciones")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { showingSteps = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var header: some View {
        HStack(spacing: 12) {
            stageStrip
            // Compartir la llegada: «Voy a Plaza Río con BusBus, llego a las 15:18».
            ShareLink(item: shareText) {
                Image(systemName: "square.and.arrow.up")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .foregroundStyle(AppDesign.secondaryInk)
            .accessibilityLabel("Compartir llegada")
            .accessibilityIdentifier("trip-share")
            Button("Finalizar viaje", systemImage: "xmark") { confirmFinish = true }
                .buttonStyle(AppIconButtonStyle())
                .foregroundStyle(AppDesign.secondaryInk)
                .accessibilityIdentifier("trip-finish")
                // Alerta en lugar de ventana flotante: la flotante a veces se cerraba sin terminar al primer toque.
                .alert("¿Finalizar el viaje?", isPresented: $confirmFinish) {
                    Button("Finalizar", role: .destructive) { closeTrip() }
                    Button("Cancelar", role: .cancel) {}
                } message: {
                    Text("Se detiene el seguimiento y la actividad en vivo.")
                }
        }
    }

    private var nextLegIsRide: Bool {
        model.trip.legs.indices.contains(model.index + 1) && !model.trip.legs[model.index + 1].isWalk
    }

    /// Como en Apple Maps: una indicación grande con su icono y, debajo, tres cifras.
    @ViewBuilder private func stageContent(_ leg: TripLeg) -> some View {
        switch leg {
        case .walk(_, _, let route):
            let steps = route.steps.map { WalkingFormat.spanish($0.instruction) }
            instruction(symbol: steps.first.map(WalkingFormat.turnSymbol) ?? "figure.walk",
                        fill: AppNoticeTone.caution.accent, ink: AppDesign.header,
                        title: steps.first ?? (nextLegIsRide ? "Camina a la parada" : "Camina a tu destino"),
                        detail: nextLegIsRide ? "a la parada" : nil)
                .contentShape(Rectangle())
                .onTapGesture { if steps.count > 1 { showingSteps = true } }
                .accessibilityAction(named: "Ver todas las indicaciones") { showingSteps = true }
                .sheet(isPresented: $showingSteps) { stepsSheet(steps) }
            figures(seconds: model.walkSeconds(route), meters: model.walkRemaining ?? route.length, waiting: false)
            if steps.count > 1 {
                HStack(spacing: 10) {
                    Image(systemName: WalkingFormat.turnSymbol(steps[1]))
                        .font(.body.weight(.semibold)).foregroundStyle(AppDesign.primaryInk)
                        .frame(width: 32, height: 32)
                        .background(AppDesign.selectionFill, in: Circle())
                    Text(steps[1]).font(AppDesign.body).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .appCard()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Después: " + steps[1])
            }
        case .ride(let service, let stops):
            let approximate = (model.aboard ? stops.last : stops.first)?.suggested == true
            instruction(symbol: "bus.fill", fill: AppDesign.primary, ink: .white,
                        title: model.aboard ? stopPhrase("Baja", stops.last) : stopPhrase("Sube", stops.first),
                        detail: service.shortName + (model.aboard ? "" : service.heading.map { " hacia " + $0 } ?? "")
                            + (approximate ? " · parada aprox." : ""))
            if model.aboard {
                let meters = model.remaining ?? leg.distance
                figures(seconds: model.rideSeconds ?? meters.map { $0 / TripCost.ridingSpeed }, meters: meters, waiting: false)
            } else {
                figures(seconds: leg.duration, meters: leg.distance, waiting: true)
                // Cómo reconocer el vehículo y cuánto cuesta, de los datos publicados de la ruta.
                if service.vehicleHint != nil || service.fare != nil {
                    HStack(spacing: 10) {
                        Image(systemName: "bus.doubledecker").font(.body.weight(.semibold)).foregroundStyle(AppDesign.primaryInk)
                            .frame(width: 32, height: 32).background(AppDesign.selectionFill, in: Circle())
                        Text(service.vehicleHint ?? "Pasaje").font(AppDesign.body).lineLimit(2)
                        Spacer(minLength: 0)
                        if let fare = service.fare { Text(Fare.text(fare)).font(AppDesign.subtitle).monospacedDigit() }
                    }
                    .padding(10)
                    .appCard()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("trip-vehicle")
                }
            }
        }
    }

    /// Icono de la etapa en un cuadro de color, indicación en grande y el estado en una línea.
    private func instruction(symbol: String, fill: Color, ink: Color, title: String, detail: String?) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: 52, height: 52)
                .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(AppDesign.type(21, relativeTo: .title2, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                HStack(spacing: 4) {
                    Text(currentStatus).contentTransition(reduceMotion ? .identity : .opacity)
                    if let detail { Text("· " + detail) }
                }
                .font(AppDesign.subtitle)
                .foregroundStyle(AppDesign.secondaryInk)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($stageFocused)
            Spacer(minLength: 0)
        }
        .padding(14)
        .appCard()
    }

    /// Como en Apple Maps, lo que falta de todo el viaje: hora de llegada, minutos y distancia.
    /// Suma la etapa actual, las siguientes y las esperas en parada; la hora se renueva cada minuto.
    private func figures(seconds: Double?, meters: Double?, waiting: Bool) -> some View {
        let later = model.trip.legs.indices.filter { $0 > model.index }.map { model.trip.legs[$0] }
        let laterMeters = later.reduce(0.0) { $0 + ($1.distance ?? 0) }
        let total = seconds.map { model.remainingSeconds(stageSeconds: $0, waiting: waiting) }
        return HStack(spacing: 0) {
            if let total {
                TimelineView(.everyMinute) { context in
                    figure(WalkingFormat.arrival(after: total, from: context.date), "llegada")
                }
                figure(split(WalkingFormat.minutes(total)))
            }
            if let meters { figure(split(WalkingFormat.distance(meters + laterMeters))) }
        }
        .padding(.vertical, 12)
        .appCard()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip-facts")
    }

    private func split(_ text: String) -> (String, String) {
        guard let space = text.lastIndex(of: " ") else { return (text, "") }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }

    private func figure(_ pair: (String, String)) -> some View { figure(pair.0, pair.1) }

    private func figure(_ value: String, _ unit: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(AppDesign.type(22, relativeTo: .title2, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(unit).font(AppDesign.note).foregroundStyle(AppDesign.secondaryInk)
        }
        .frame(maxWidth: .infinity)
    }

    @AppStorage("favorite-routes") private var favoriteData = Data()

    private var finishedContent: some View {
        let rides = model.trip.legs.compactMap { leg -> TripService? in
            if case .ride(let service, _) = leg { return service } else { return nil }
        }
        let walked = model.trip.legs.filter(\.isWalk).compactMap(\.distance).reduce(0, +)
        let route = rides.first?.catalogRouteID
        let saved = route.map { FavoriteRoutes.decode(favoriteData).contains($0) } ?? true
        return VStack(alignment: .leading, spacing: 14) {
            instruction(symbol: "checkmark", fill: AppDesign.accent, ink: AppDesign.header,
                        title: "Llegaste al destino", detail: destinationName.isEmpty ? nil : destinationName)
            HStack(spacing: 0) {
                if let seconds = model.trip.duration { figure(split(WalkingFormat.minutes(seconds))).accessibilityLabel(WalkingFormat.minutes(seconds) + " de viaje") }
                if walked >= 1 { figure(WalkingFormat.distance(walked), "a pie").accessibilityLabel(WalkingFormat.distance(walked) + " a pie") }
            }
            .padding(.vertical, 12)
            .appCard()
            if let route, !saved {
                Button("Guardar ruta en favoritos", systemImage: "star") {
                    favoriteData = FavoriteRoutes.toggle(route, in: favoriteData)
                }
                .font(AppDesign.subtitle)
                .frame(minHeight: 44)
                .accessibilityIdentifier("trip-save-favorite")
            }
        }
    }

    @ViewBuilder private func stageAction(stage: Int) -> some View {
        Group {
            if model.finished {
                TripActionButton("Terminar", fullWidth: true) { closeTrip() }
                    .accessibilityIdentifier("trip-close")
            } else if let leg = model.leg {
                switch leg {
                case .walk:
                    TripActionButton(nextLegIsRide ? "Ya llegué a la parada" : "Ya llegué", fullWidth: true) { model.advance(from: stage) }
                        .accessibilityIdentifier("trip-walk-arrived")
                case .ride:
                    if model.aboard && model.paused {
                        TripActionButton("Continuar seguimiento", fullWidth: true) { model.resume() }
                    } else if model.aboard {
                        TripActionButton("Ya bajé", fullWidth: true) { model.advance(from: stage) }
                            .accessibilityIdentifier("trip-alight")
                    } else {
                        TripActionButton("Ya subí", fullWidth: true) { model.board(from: stage) }
                            .accessibilityIdentifier("trip-board")
                    }
                }
            }
        }
        .buttonStyle(AppActionStyle())
        .frame(maxWidth: .infinity)
    }

    private func closeTrip() {
        model.finish()
        inlineFinish()
    }

    /// Avisos que requieren atención; el avance normal ya lo cuentan el título y las métricas.
    private var attentionMessage: String? {
        guard !model.message.isEmpty else { return nil }
        if model.paused || model.missedStop || model.message.hasPrefix("Se acerca") || model.message.hasPrefix("No ")
            || model.message.contains("ubicación") || model.message.hasPrefix("Confirma") { return model.message }
        return nil
    }

    private func travelPanel(stage: Int) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if model.finished {
                        finishedContent
                    } else if let leg = model.leg {
                        stageContent(leg)
                    }
                    if let notice = model.permissionNotice {
                        VStack(alignment: .leading, spacing: 8) {
                            AppNotice(text: notice, tone: .information)
                            Button("Abrir Ajustes", systemImage: "gear") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }
                            .font(AppDesign.subtitle)
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("trip-permissions")
                    }
                    if let attention = attentionMessage {
                        AppNotice(text: attention, tone: .caution).accessibilityIdentifier("trip-travel-status")
                    }
                    if model.missedStop, model.point != nil, let onReplan {
                        TripActionButton("Recalcular desde aquí") {
                            guard model.missedStop, model.locationIsCurrent, let point = model.point else { return }
                            model.finish()
                            onReplan(point)
                        }.frame(minHeight: 44).disabled(!model.locationIsCurrent)
                    }
                    if !model.finished, model.index > 0 {
                        Button("Volver a la etapa anterior", systemImage: "arrow.uturn.backward") { model.previousLeg(from: stage) }
                            .font(AppDesign.subtitle).foregroundStyle(AppDesign.secondaryInk)
                            .frame(minHeight: 44)
                    }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(model.index)
            .transition(reduceMotion ? .identity : .opacity)
            .clipped()
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 18)
                }
            }
            stageAction(stage: stage)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        .task(id: model.index) { await resolveStopNames() }
    }

    var body: some View {
        let stage = model.index
        return travelPanel(stage: stage)
            .animation(reduceMotion ? nil : AppDesign.navigationMotion, value: model.index)
            .animation(reduceMotion ? nil : AppDesign.selectionMotion, value: currentStatus)
            .onChange(of: model.index, initial: true) { _, index in onStageChange?(index) }
            .onAppear { model.start() }
            // Al volver de Ajustes se revisa de nuevo qué permisos faltan.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Task { await model.checkPermissions() }
            }
            .onDisappear {
                if appTabs?.tripActive != true { model.finish() }
            }
        .tint(AppDesign.primaryInk)
        .onChange(of: model.message) { _, text in
            if !text.isEmpty { AccessibilityNotification.Announcement(text).post() }
        }
        .onChange(of: model.index) { _, _ in stageFocused = true }
        // Cada etapa completada y la llegada se sienten con una vibración de éxito.
        .sensoryFeedback(.success, trigger: model.index)
        .sensoryFeedback(.success, trigger: favoriteData)
        .interactiveDismissDisabled()
    }
}

extension UNUserNotificationCenter {
    /// `UNNotificationSettings` no es `Sendable` en el SDK de iOS 18: solo sale el estado del permiso.
    func authorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            getNotificationSettings { @Sendable settings in continuation.resume(returning: settings.authorizationStatus) }
        }
    }
}
