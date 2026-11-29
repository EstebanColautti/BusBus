import Foundation

func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
}

var favorites = FavoriteRoutes.toggle("ruta-1", in: Data())
check(FavoriteRoutes.decode(favorites) == ["ruta-1"], "Guardar favorito")
favorites = FavoriteRoutes.toggle("ruta-2", in: favorites)
favorites = FavoriteRoutes.toggle("ruta-1", in: favorites)
check(FavoriteRoutes.decode(favorites) == ["ruta-2"], "Quitar favorito sin afectar otros")
check(FavoriteRoutes.decode(Data([0xff])).isEmpty, "Recuperar favoritos inválidos")
print("Pruebas de favoritos correctas")

let route = TransitRoute.demonstration
check(Set(route.stops.map(\.id)).count == route.stops.count, "Identificadores duplicados")
check(route.journey(from: "demo-1", to: "demo-4")?.map(\.id) == ["demo-1", "demo-2", "demo-3", "demo-4"], "Orden del recorrido")
check(route.journey(from: "demo-5", to: "demo-2")?.map(\.id) == ["demo-5", "demo-6", "demo-1", "demo-2"], "Continuidad al cerrar el circuito")
check(route.journey(from: "demo-1", to: "demo-1") == nil, "Origen y destino iguales")
check(route.journey(from: "missing", to: "demo-2") == nil, "Parada inexistente")
let empty = TransitRoute(name: "Vacía", stops: [], coverageRadius: 2_000)
check(empty.journey(from: "a", to: "b") == nil, "Recorrido vacío")
check(empty.nearbyStops(to: route.stops[0].point).isEmpty, "Catálogo vacío")
let nearby = route.nearbyStops(to: route.stops[0].point)
check(nearby.count == 3 && nearby.first?.id == "demo-1", "Paradas cercanas")
check(zip(nearby, nearby.dropFirst()).allSatisfy { $0.0.distance <= $0.1.distance }, "Distancias ordenadas")
check(route.nearbyStops(to: GeoPoint(latitude: 0, longitude: 0)).isEmpty, "Punto fuera de cobertura")
let equator = GeoPoint(latitude: 0, longitude: 0)
let distance = equator.distance(to: GeoPoint(latitude: 0, longitude: 1))
check(abs(distance - 111_195) < 2, "Conversión de distancia a metros")
check(equator.distance(to: equator) == 0, "Distancia del mismo punto")
print("Pruebas de trayectos correctas")

func rejects(_ data: Data, allowPrivate: Bool = true) -> Bool {
    do { _ = try RouteCatalog.decode(data, allowPrivate: allowPrivate); return false }
    catch { return true }
}

let sampleData = try JSONEncoder().encode(RouteCatalog.sample)
let sample = try RouteCatalog.decode(sampleData, allowPrivate: false)
check(sample.features.count == 1, "Carga de catálogo")
check(sample.matching("recórrido EJEMPLO").count == 1, "Búsqueda sin distinción de acentos")
check(sample.matching("inexistente").isEmpty, "Búsqueda sin coincidencias")
check(sample.matching("", groupID: "missing").isEmpty, "Filtro de grupo")
var sampleObject = try JSONSerialization.jsonObject(with: sampleData) as! [String: Any]
sampleObject["publishable"] = false
sampleObject["licenseStatus"] = "pending_review"
let privateData = try JSONSerialization.data(withJSONObject: sampleObject)
check(rejects(privateData, allowPrivate: false), "El catálogo privado no se permite en distribución")
check(try RouteCatalog.decode(privateData, allowPrivate: true).features.count == 1, "Carga interna de catálogo privado")
sampleObject["publishable"] = true
check(rejects(try JSONSerialization.data(withJSONObject: sampleObject), allowPrivate: false), "La política de distribución comprueba ambos campos")
sampleObject["schemaVersion"] = 99
check(rejects(try JSONSerialization.data(withJSONObject: sampleObject)), "Versión no compatible")
sampleObject["schemaVersion"] = 1
var sampleFeatures = sampleObject["features"] as! [[String: Any]]
sampleObject["features"] = sampleFeatures + sampleFeatures
check(rejects(try JSONSerialization.data(withJSONObject: sampleObject)), "Identificadores duplicados")
sampleFeatures[0]["groupID"] = "missing"
sampleObject["features"] = sampleFeatures
check(rejects(try JSONSerialization.data(withJSONObject: sampleObject)), "Referencias de grupo inválidas")
sampleFeatures[0]["groupID"] = "sample"
sampleFeatures[0]["geometry"] = ["type": "LineString", "coordinates": [[32.5, -117.0], [32.6, -117.1]]]
sampleObject["features"] = sampleFeatures
check(rejects(try JSONSerialization.data(withJSONObject: sampleObject)), "Coordenadas invertidas fuera del intervalo de latitud")
sampleFeatures[0]["geometry"] = ["type": "LineString", "coordinates": [[-117, 32.5]]]
sampleObject["features"] = sampleFeatures
check(rejects(try JSONSerialization.data(withJSONObject: sampleObject)), "Línea con un solo vértice")
let line = CatalogFeature(id: "line", name: "Ejemplo", groupID: "sample", kind: .route,
                          color: "#2476E8", verified: false,
                          geometry: .line([CatalogPosition(longitude: 0, latitude: 0), CatalogPosition(longitude: 2, latitude: 0)]))
check(abs(line.distance(to: GeoPoint(latitude: 1, longitude: 1))! - 111_195) < 2, "Distancia al segmento y no solo a sus vértices")
check(line.distance(to: GeoPoint(latitude: 0, longitude: 1))! < 0.01, "Punto sobre un trazado")
check(abs(line.distance(to: GeoPoint(latitude: 0, longitude: 3))! - 111_195) < 2, "Extremo más próximo fuera del segmento")
let ring = [CatalogPosition(longitude: -117, latitude: 32.5), CatalogPosition(longitude: -117.01, latitude: 32.5),
            CatalogPosition(longitude: -117.01, latitude: 32.51), CatalogPosition(longitude: -117, latitude: 32.5)]
let area = CatalogFeature(id: "area", name: "Área", groupID: "sample", kind: .area, color: "#2476E8",
                          verified: false, geometry: .polygon([ring, ring]))
check(area.distance(to: GeoPoint(latitude: 32.5, longitude: -117)) == nil, "Las áreas no se ofrecen como recorridos cercanos")
let areaCatalog = RouteCatalog(schemaVersion: 1, version: "sample", publishable: true, licenseStatus: "verified",
                               groups: sample.groups, features: sample.features + [area])
let decodedArea = try RouteCatalog.decode(JSONEncoder().encode(areaCatalog), allowPrivate: false)
check(decodedArea.features[1].geometry.polygons[0].count == 2, "Conservación de los anillos interiores")
check(decodedArea.matching("").count == 1 && decodedArea.matching("", routesOnly: false).count == 2, "Separación de recorridos y áreas")
if let path = ProcessInfo.processInfo.environment["CATALOG_TEST_FILE"] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let local = try RouteCatalog.decode(data, allowPrivate: true)
    let original = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    let originals = original["features"] as! [[String: Any]]
    func vertexCount(_ value: Any) -> Int {
        guard let array = value as? [Any], !array.isEmpty else { return 0 }
        if array.first is NSNumber { return 1 }
        return array.reduce(0) { $0 + vertexCount($1) }
    }
    let originalVertices = originals.reduce(0) { sum, row in
        sum + vertexCount((row["geometry"] as! [String: Any])["coordinates"]!)
    }
    check(local.features.count == originals.count, "Recuento completo del catálogo local")
    check(local.features.reduce(0) { $0 + $1.geometry.positions.count } == originalVertices, "Conservación de los vértices del catálogo local")
    check(local.features.filter { $0.kind == .route }.count == originals.filter { $0["kind"] as? String == "route" }.count, "Recuento de recorridos del catálogo local")
}
print("Pruebas de catálogo correctas")

let scenario = JourneyScenario.sample
let linear = TransitRoute(name: route.name, stops: route.stops, coverageRadius: route.coverageRadius, isCircular: false)
check(linear.journey(from: "demo-1", to: "demo-3")?.map(\.id) == ["demo-1", "demo-2", "demo-3"], "Trayecto lineal")
check(linear.journey(from: "demo-3", to: "demo-1") == nil, "Trayecto lineal no cierra el circuito")
let scenarioData = try JSONEncoder().encode(scenario)
let decodedScenario = try JourneyScenario.decode(scenarioData, allowEvaluation: true)
check(decodedScenario.stops.count == 6, "Escenario de evaluación")
check(decodedScenario.matchingStops("PARADA 1").count == 1, "Búsqueda de paradas")
check(decodedScenario.matchingStops("inexistente").isEmpty, "Sin coincidencias")
do {
    _ = try JourneyScenario.decode(scenarioData, allowEvaluation: false)
    fatalError("Release debe rechazar escenarios de evaluación")
} catch ScenarioError.evaluationOnly { }
let malformedScenario = JourneyScenario(schemaVersion: 1, name: "Ejemplo", coverageRadius: 100,
    stops: scenario.stops, places: [JourneyPlace(id: "1", name: "Referencia", subtitle: "",
        category: "culture", stopID: "missing", keywords: [])])
do {
    _ = try JourneyScenario.decode(JSONEncoder().encode(malformedScenario), allowEvaluation: true)
    fatalError("Debe rechazar referencias sin parada")
} catch ScenarioError.invalid { }
let searchScenario = JourneyScenario(schemaVersion: 1, name: "Ejemplo", coverageRadius: 100,
    stops: scenario.stops, places: [JourneyPlace(id: "1", name: "Lugar de prueba", subtitle: "Cultura",
        category: "culture", stopID: scenario.stops[0].id, keywords: ["música"])])
check(searchScenario.matchingPlaces("MUSICA cultura").count == 1, "Búsqueda por palabras y acentos")
if let path = ProcessInfo.processInfo.environment["SCENARIO_TEST_FILE"] {
    let local = try JourneyScenario.decode(Data(contentsOf: URL(fileURLWithPath: path)), allowEvaluation: true)
    check(!local.stops.isEmpty && !local.places.isEmpty, "Escenario local")
}
print("Pruebas de escenarios correctas")

var enriched = RouteCatalog.sample
var enrichedFeature = enriched.features[0]
enrichedFeature.information = CatalogInformation(description: "Salida desde Lugar de ejemplo",
    fields: [.init(category: "fare", label: "Tarifa", value: "$9", evidence: "Tarifa: $9", inferred: false)])
let enrichedCatalog = RouteCatalog(schemaVersion: 1, version: "test", publishable: true,
    licenseStatus: "verified", groups: enriched.groups, features: [enrichedFeature])
let informationRoundTrip = try RouteCatalog.decode(JSONEncoder().encode(enrichedCatalog), allowPrivate: true)
check(informationRoundTrip.features[0].information == enrichedFeature.information, "Información completa de ida y vuelta")
check(informationRoundTrip.matching("lugar $9").count == 1, "Búsqueda en descripción y campos")

let geometryA = GeoPoint(latitude: 0, longitude: 0)
let geometryB = GeoPoint(latitude: 0.001, longitude: 0.001)
let geometryC = GeoPoint(latitude: 0.001, longitude: 0.002)
let straightTrace = [geometryA, geometryB, GeoPoint(latitude: 0.002, longitude: 0.002)]
    .map { CatalogPosition(longitude: $0.longitude, latitude: $0.latitude) }
let curvedTrace = [geometryA, geometryB, geometryC, geometryA]
    .map { CatalogPosition(longitude: $0.longitude, latitude: $0.latitude) }
check(CatalogGeometry.line(Array(straightTrace.prefix(2))).routeDisplayLines.isEmpty, "A two-point route is hidden from the map")
check(CatalogGeometry.multiLine([straightTrace, curvedTrace]).routeDisplayLines == [curvedTrace],
      "Only shaped route parts are drawn and a closed path remains visible")
let geometryStops = [geometryA, geometryB, geometryC].enumerated().map {
    TransitStop(id: String($0.offset), name: String($0.offset), point: $0.element)
}
var geometryScenario = JourneyScenario(schemaVersion: 1, name: "Synthetic", coverageRadius: 100,
    stops: geometryStops, places: [], circular: false, routeGeometry: [[geometryA, geometryB, geometryC]])
check(geometryScenario.mappedSection(for: geometryStops) == [geometryA, geometryB, geometryC], "Published section preserves the bend")
check(geometryScenario.mappedSection(for: Array(geometryStops.reversed())) == nil, "Reverse travel does not fabricate a segment")
geometryScenario.routeGeometry = [[geometryA, geometryB], [geometryC, geometryB]]
check(geometryScenario.mappedSection(for: geometryStops) == nil, "Disconnected parts do not create a link")
geometryScenario.circular = true
geometryScenario.routeGeometry = [[geometryA, geometryB, geometryC, geometryA]]
check(geometryScenario.mappedSection(for: [geometryStops[2], geometryStops[0], geometryStops[1]]) == [geometryC, geometryA, geometryB], "Circular section crosses its origin")

// Dobles de prueba: se usan desde una sola tarea a la vez, sin acceso concurrente.
final class MemoryCatalogCache: CatalogCache, @unchecked Sendable {
    var snapshot: CatalogSnapshot?
    var attempted: Date?
    var succeeded: Date?
    var failWrites = false
    func snapshots() throws -> [CatalogSnapshot] { snapshot.map { [$0] } ?? [] }
    func replace(_ snapshot: CatalogSnapshot) throws {
        if failWrites { throw CatalogSyncError.storage }
        self.snapshot = snapshot
    }
    func remove(versions: Set<String>) throws {
        if let snapshot, versions.contains(snapshot.version) { self.snapshot = nil }
    }
    func lastAttempt() throws -> Date? { attempted }
    func recordAttempt(_ date: Date) throws { attempted = date }
    func lastSuccess() throws -> Date? { succeeded }
    func recordSuccess(_ date: Date) throws { succeeded = date }
}
final class FixtureCatalogTransport: CatalogTransport, @unchecked Sendable {
    var values: [URL: Data] = [:]
    var calls = 0
    func fetch(_ url: URL, limit: Int) async throws -> Data {
        calls += 1
        guard let value = values[url] else { throw CatalogSyncError.response }
        return value
    }
}
let syncEndpoint = URL(string: "https://example.test/functions/v1/catalog")!
let snapshotURL = URL(string: "https://example.test/functions/v1/catalog?version=one")!
let publishedData = Data("""
{"schemaVersion":2,"version":"one","groups":[{"id":"g","name":"Ejemplo"}],"features":[{"id":"r","name":"Recorrido","groupID":"g","kind":"route","color":"#2476E8","geometry":{"type":"LineString","coordinates":[[-117,32.5],[-117.01,32.51]]},"information":{"description":"Texto público","fields":[]}}]}
""".utf8)
#if canImport(CryptoKit)
import CryptoKit
func fixtureDigest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined() }
#else
func fixtureDigest(_ data: Data) -> String { String(repeating: data == publishedData ? "a" : "b", count:64) }
#endif
let syncCache = MemoryCatalogCache()
let syncTransport = FixtureCatalogTransport()
let validManifest = CatalogManifest(version:"one",schemaVersion:2,bytes:publishedData.count,sha256:fixtureDigest(publishedData),downloadURL:snapshotURL)
syncTransport.values[syncEndpoint] = try JSONEncoder().encode(validManifest)
syncTransport.values[snapshotURL] = publishedData
let synchronizer = CatalogSynchronizer(transport:syncTransport,cache:syncCache,digest:{ @Sendable in fixtureDigest($0) },allowLoopbackHTTP:false)
let firstSync = try await synchronizer.update(from:syncEndpoint,force:false,now:Date(timeIntervalSince1970:1000))
check(firstSync?.features.count == 1, "Descarga del catálogo")
check(syncCache.snapshot?.data == publishedData, "Contenido conservado sin cambios")
_ = try await synchronizer.update(from:syncEndpoint,force:false,now:Date(timeIntervalSince1970:1100))
check(syncTransport.calls == 2, "Intervalo de actualización")
_ = try await synchronizer.update(from:syncEndpoint,force:true,now:Date(timeIntervalSince1970:1200))
check(syncTransport.calls == 3, "La misma versión no se vuelve a descargar")
syncCache.snapshot = .init(version: "one", sha256: fixtureDigest(publishedData), data: Data("broken".utf8))
_ = try await synchronizer.update(from:syncEndpoint,force:true,now:Date(timeIntervalSince1970:1300))
check(syncTransport.calls == 5 && syncCache.snapshot?.data == publishedData, "Same version repairs a corrupt cache")
let hostileManifest = CatalogManifest(version:"two",schemaVersion:2,bytes:publishedData.count,sha256:fixtureDigest(publishedData),downloadURL:URL(string:"https://other.test/catalog")!)
syncTransport.values[syncEndpoint] = try JSONEncoder().encode(hostileManifest)
do { _ = try await synchronizer.update(from:syncEndpoint,force:true); fatalError("Debe rechazar otro origen") } catch CatalogSyncError.address { }
check(syncCache.snapshot?.version == "one", "Conserva el catálogo ante un origen incorrecto")
let corruptManifest = CatalogManifest(version:"two",schemaVersion:2,bytes:publishedData.count,sha256:String(repeating:"0",count:64),downloadURL:snapshotURL)
syncTransport.values[syncEndpoint] = try JSONEncoder().encode(corruptManifest)
do { _ = try await synchronizer.update(from:syncEndpoint,force:true); fatalError("Debe rechazar contenido alterado") } catch CatalogSyncError.integrity { }
check(syncCache.snapshot?.version == "one", "Conserva el catálogo ante un fallo de integridad")
syncTransport.values.removeAll()
do { _ = try await synchronizer.update(from:syncEndpoint,force:true); fatalError("Debe informar la falta de conexión") } catch CatalogSyncError.response { }
check(syncCache.snapshot?.version == "one", "Conserva la copia sin conexión")
do { try CatalogSynchronizer.checkAddress(URL(string:"http://example.test/catalog")!,allowLoopbackHTTP:true); fatalError("No debe aceptar HTTP externo") } catch CatalogSyncError.address { }
try CatalogSynchronizer.checkAddress(URL(string:"http://127.0.0.1:54321/functions/v1/catalog")!,allowLoopbackHTTP:true)
let relativeCache = MemoryCatalogCache()
let relativeTransport = FixtureCatalogTransport()
relativeTransport.values[syncEndpoint] = try JSONEncoder().encode(CatalogManifest(version:"one",schemaVersion:2,bytes:publishedData.count,sha256:fixtureDigest(publishedData),downloadURL:URL(string:"?version=one")!))
relativeTransport.values[snapshotURL] = publishedData
let relativeSync = CatalogSynchronizer(transport:relativeTransport,cache:relativeCache,digest:{ @Sendable in fixtureDigest($0) },allowLoopbackHTTP:false)
check(try await relativeSync.update(from:syncEndpoint,force:true)?.features.count == 1, "Dirección de descarga relativa")
let tooBig = CatalogManifest(version:"two",schemaVersion:2,bytes:CatalogSynchronizer.maximumBytes+1,sha256:fixtureDigest(publishedData),downloadURL:snapshotURL)
relativeTransport.values[syncEndpoint] = try JSONEncoder().encode(tooBig)
do { _ = try await relativeSync.update(from:syncEndpoint,force:true); fatalError("Debe limitar el tamaño del manifiesto") } catch CatalogSyncError.format { }
check(relativeCache.snapshot?.version == "one", "Un archivo demasiado grande no sustituye la copia")
if let address = ProcessInfo.processInfo.environment["CATALOG_HTTP_TEST_URL"], let base = URL(string:address) {
    let transport = NetworkCatalogTransport()
    let bytes = try await transport.fetch(base.appendingPathComponent("ok"),limit:1024)
    check(String(data:bytes,encoding:.utf8) == "{}", "Descarga HTTP acotada")
    for path in ["large","stream","redirect","error"] {
        do { _ = try await transport.fetch(base.appendingPathComponent(path),limit:1024); fatalError("Debe rechazar \(path)") }
        catch { }
    }
}
#if canImport(SQLite3)
import SQLite3
let cacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let cacheURL = cacheDirectory.appendingPathComponent("catalog.sqlite")
let nativeCache = try SQLiteCatalogCache(url:cacheURL)
try nativeCache.replace(.init(version:"one",sha256:fixtureDigest(publishedData),data:publishedData))
let reopenedCache = try SQLiteCatalogCache(url:cacheURL)
check(try reopenedCache.current()?.data == publishedData, "SQLite conserva los datos al reabrir")
var database: OpaquePointer?
check(sqlite3_open(cacheURL.path,&database) == SQLITE_OK, "Abrir base de prueba")
check(sqlite3_exec(database,"CREATE TRIGGER reject_snapshot BEFORE INSERT ON snapshots WHEN NEW.version='broken' BEGIN SELECT RAISE(ABORT,'test'); END",nil,nil,nil) == SQLITE_OK, "Preparar fallo transaccional")
sqlite3_close(database)
do { try nativeCache.replace(.init(version:"broken",sha256:"broken",data:publishedData)); fatalError("Debe revertir la transacción") } catch CatalogSyncError.storage { }
check(try nativeCache.current()?.version == "one", "SQLite revierte el reemplazo fallido")
#endif
print("Pruebas de actualización correctas")

func testWalkingNavigation() {
    let origin = GeoPoint(latitude: 32.5, longitude: -117)
    func point(_ meters: Double, _ east: Double = 0) -> GeoPoint {
        GeoPoint(latitude: origin.latitude + meters / 111_195, longitude: origin.longitude + east / (111_195 * cos(origin.latitude * .pi / 180)))
    }
    let target = WalkingDestination(id: "synthetic-stop", name: "Parada", point: point(200))
    let route = WalkingRoute(points: [point(0), point(100), point(200)], steps: [WalkingStep(instruction: "Continúa", endDistance: 100), WalkingStep(instruction: "Gira", endDistance: 200)], duration: 150)
    let start = Date(timeIntervalSince1970: 1_000)
    func fix(_ meters: Double, _ seconds: Double, accuracy: Double = 5, east: Double = 0) -> WalkingFix {
        WalkingFix(point: point(meters, east), accuracy: accuracy, timestamp: start.addingTimeInterval(seconds))
    }
    var engine = WalkingProgressEngine(route: route, destination: target)
    assert(engine.update(fix(0, 0), now: start) != nil)
    assert(engine.update(fix(100, 1), now: start.addingTimeInterval(1)) == nil)
    assert(engine.progress.traveled < 1)
    assert(engine.update(fix(10, 2, accuracy: 100), now: start.addingTimeInterval(2)) == nil)
    assert(engine.update(fix(10, 3), now: start.addingTimeInterval(20)) == nil)
    for n in 1...40 {
        let time = Double(n * 3)
        _ = engine.update(fix(Double(n * 5), time), now: start.addingTimeInterval(time))
    }
    assert(engine.progress.stepIndex == 1)
    _ = engine.update(fix(200, 123), now: start.addingTimeInterval(123))
    _ = engine.update(fix(200, 126), now: start.addingTimeInterval(126))
    assert(engine.progress.arrived)
    var off = WalkingProgressEngine(route: route, destination: target)
    for n in 0...2 { _ = off.update(fix(0, Double(n * 4), east: 45), now: start.addingTimeInterval(Double(n * 4))) }
    assert(off.progress.offRoute)
    var mismatch = WalkingProgressEngine(route: route, destination: WalkingDestination(id: "different", name: "Otra", point: point(250)))
    for n in 0...45 { _ = mismatch.update(fix(min(200, Double(n * 5)), Double(n * 3)), now: start.addingTimeInterval(Double(n * 3))) }
    assert(!mismatch.progress.arrived)
    var noisy = WalkingProgressEngine(route: route, destination: target)
    for n in 0...2 { _ = noisy.update(fix(0, Double(n * 4), accuracy: 30, east: 45), now: start.addingTimeInterval(Double(n * 4))) }
    assert(!noisy.progress.offRoute)
    var imprecise = WalkingProgressEngine(route: route, destination: target)
    for n in 0...45 { _ = imprecise.update(fix(min(200, Double(n * 5)), Double(n * 3), accuracy: 25), now: start.addingTimeInterval(Double(n * 3))) }
    assert(!imprecise.progress.arrived)
    let loop = WalkingRoute(points: [point(0), point(200), point(200, 10), point(0, 10)], steps: [], duration: 300)
    var parallel = WalkingProgressEngine(route: loop, destination: target)
    _ = parallel.update(fix(0, 0, east: 10), now: start)
    assert(parallel.progress.traveled < 50)
    var resumed = WalkingProgressEngine(route: route, destination: target)
    _ = resumed.update(fix(0, 0), now: start)
    _ = resumed.update(fix(160, 80), now: start.addingTimeInterval(80))
    check(resumed.progress.traveled > 150, "Recovery after a long GPS pause advances along the path")
    check(!resumed.progress.offRoute, "A pause on the path does not create a deviation")
    print("Pruebas de navegación correctas")
}
testWalkingNavigation()

func testWalkingPresentation() {
    let now = Date(timeIntervalSince1970: 1000)
    let p = GeoPoint(latitude: 32, longitude: -117)
    let fresh = WalkingFix(point: p, accuracy: 5, timestamp: now)
    let jump = WalkingFix(point: GeoPoint(latitude: 33, longitude: -117), accuracy: 5, timestamp: now.addingTimeInterval(1))
    check(!jump.isPlausible(after: fresh), "Descartar un salto de GPS antes de mostrarlo")
    check(!fresh.isPlausible(after: fresh), "Descartar una posición repetida")
    check(WalkingSessionStatus.startDecision(fix: nil, origin: p, now: now) == .locate, "Inicio sin ubicación")
    check(WalkingSessionStatus.startDecision(fix: fresh, origin: p, now: now.addingTimeInterval(10)) == .locate, "Ubicación antigua")
    check(WalkingSessionStatus.startDecision(fix: fresh, origin: p, now: now) == .start, "Inicio con ubicación fiable")
    check(WalkingSessionStatus.startDecision(fix: fresh, origin: GeoPoint(latitude: 32.001, longitude: -117), now: now) == .recalculate, "Origen desplazado")
    var status = WalkingSessionStatus()
    status.connected = false; status.error = .unavailable; status.endpointGap = 60
    check(status.messages(hasRoute: true).count == 4, "Avisos simultáneos")
    status.location = .ready
    check(status.messages(hasRoute: true).count == 3, "Una posición nueva conserva los otros avisos")
    status.connected = true
    check(status.messages(hasRoute: true).count == 2, "Recuperar conexión conserva error y separación")
    check(status.offersRetry(phase: .preview), "Reintento ante error")
    status.calculating = true
    check(!status.offersRetry(phase: .preview), "Sin reintento duplicado")
    status.calculating = false; status.error = nil
    check(!status.offersRetry(phase: .navigating), "Sin reintento durante guía correcta")
    status.error = .network
    status.connected = false
    check(!status.messages(hasRoute: true).contains("No se pudo conectar. Vuelve a intentarlo."), "Sin duplicar el aviso de conexión")
    status.connected = true
    check(status.offersRetry(phase: .preview), "Recuperar conexión conserva el reintento de una consulta fallida")
    for phase: WalkingPhase in [.locating, .calculating, .preview, .navigating, .paused, .arrived, .ended] {
        for error: WalkingCalculationError? in [nil, .network, .unavailable, .timeout] {
            var actions = WalkingSessionStatus()
            actions.error = error
            check(!(actions.offersStart(phase: phase) && actions.offersRetry(phase: phase)), "Una acción principal por estado")
        }
    }
    status.terminal = "Llegaste"
    check(status.messages(hasRoute: true) == ["Llegaste"], "Fin de sesión")
    check(WalkingFormat.distance(1500) == "1,5 km", "Formato kilómetros")
    check(WalkingFormat.distance(-3) == "0 m", "Distancia no negativa")
    check(WalkingFormat.duration(30) == "Menos de 1 min", "Trayecto corto")
    check(WalkingFormat.duration(0, arrived: true) == "Llegaste", "Duración al llegar")
    let stop = CatalogFeature(id: "synthetic-stop", name: "Parada", groupID: "sample", kind: .stop, color: "#2476E8", verified: false, geometry: .point(CatalogPosition(longitude: -117, latitude: 32)))
    let mixed = RouteCatalog(schemaVersion: 1, version: "sample", publishable: false, licenseStatus: "private", groups: sample.groups, features: sample.features + [area, stop])
    check(mixed.matching("", filter: .stops).map(\.id) == [stop.id], "Filtro de paradas")
    check(stop.distance(to: p) == 0, "Cercanía a una parada puntual")
    check(area.distance(to: p) == nil, "Las áreas no se convierten en paradas cercanas")
    check(mixed.matching("", filter: .areas).map(\.id) == [area.id], "Filtro de áreas")
    check(mixed.matching("", filter: .all).count == mixed.matching("", routesOnly: false).count, "Compatibilidad de filtros")
    check(!CatalogFilter.areas.supportsProximity && CatalogFilter.stops.supportsProximity, "Cercanía solo en geometrías de transporte")
    print("Pruebas de presentación correctas")
}
testWalkingPresentation()


func testWalkingTurns() {
    let origin = GeoPoint(latitude: 32.5, longitude: -117)
    func point(_ north: Double, _ east: Double) -> GeoPoint {
        GeoPoint(latitude: origin.latitude + north / 111_195, longitude: origin.longitude + east / (111_195 * cos(origin.latitude * .pi / 180)))
    }
    let route = WalkingRoute(points: [point(0, 0), point(100, 0), point(100, 100)], steps: [WalkingStep(instruction: "Gira", endDistance: 100), WalkingStep(instruction: "Continúa", endDistance: 200)], duration: 180)
    let destination = WalkingDestination(id: "turn-stop", name: "Parada", point: point(100, 100))
    var engine = WalkingProgressEngine(route: route, destination: destination)
    let start = Date(timeIntervalSince1970: 1000)
    for n in 0...40 {
        let meters = Double(n * 5)
        let fix = WalkingFix(point: meters <= 100 ? point(meters, 0) : point(100, meters - 100), accuracy: 5, timestamp: start.addingTimeInterval(Double(n * 3)))
        _ = engine.update(fix, now: fix.timestamp)
        if n < 20 { check(engine.progress.stepIndex == 0, "No anticipar el siguiente tramo") }
    }
    check(engine.progress.stepIndex == 1, "Avance tras un giro")
    check(engine.progress.remaining < 1, "Distancia sobre dos segmentos")
    print("Pruebas de giros correctas")
}
testWalkingTurns()


var civilScenario = JourneyScenario.sample
civilScenario.routeID = "published"
civilScenario.updatedAt = "2026-02-30"
check(civilScenario.updateDate == nil, "Invalid published date is unavailable")
civilScenario.updatedAt = "2026-11-06"
check(civilScenario.updateDate == "06/11/2026", "Published date is localized")
civilScenario.routeID = nil
civilScenario.updatedAt = "example"
check(civilScenario.updateDate == "example", "Evaluation preserves its presence rule")


@MainActor
final class SyntheticTripWalkingProvider: TripWalkingProvider {
    var calls = 0
    var failOnCall: Int?
    let maximumDistance: Double
    init(maximumDistance: Double = 30) { self.maximumDistance = maximumDistance }
    func route(from: GeoPoint, to: GeoPoint) async throws -> WalkingRoute? {
        calls += 1
        if calls == failOnCall { throw TripPlanningError.tryAgainLater }
        guard from.distance(to: to) < maximumDistance else { return nil }
        return WalkingRoute(points: [from, to], steps: [], duration: 0)
    }
}

/// Como MapKit: el camino empieza y termina en la calle más cercana, a ~100 m del punto pedido.
@MainActor
final class SnappingTripWalkingProvider: TripWalkingProvider {
    func route(from: GeoPoint, to: GeoPoint) async throws -> WalkingRoute? {
        guard from.distance(to: to) < 1_500 else { return nil }
        let start = GeoPoint(latitude: from.latitude + 0.0009, longitude: from.longitude)
        let end = GeoPoint(latitude: to.latitude + 0.0009, longitude: to.longitude)
        return WalkingRoute(points: [start, end], steps: [WalkingStep(instruction: "Sigue", endDistance: start.distance(to: end))], duration: 60)
    }
}

@MainActor
func testSnappedWalkingRoutes() async throws {
    let stops = (0..<2).map { TransitStop(id: "snap-\($0)", name: "Snap \($0)",
        point: GeoPoint(latitude: 32 + Double($0) * 0.02, longitude: -117)) }
    let network = TripNetwork(version: "snap", services: [
        TripService(id: "line", name: "Line", direction: nil, stops: stops, circular: false)])
    let origin = GeoPoint(latitude: 32, longitude: -117.004), destination = GeoPoint(latitude: 32.02, longitude: -116.996)
    let planner = TripPlanner(network: network, provider: SnappingTripWalkingProvider())
    var result = try await planner.search(from: origin, to: destination)
    var batches = 0
    while case .paused = result {
        batches += 1
        check(batches < 30, "Snapped search completes")
        result = try await planner.search(from: origin, to: destination)
    }
    guard case .found(let trip) = result, case .walk(_, _, let first)? = trip.legs.first else {
        fatalError("Un camino ajustado a la calle no debe impedir el viaje")
    }
    check(first.points.first == origin, "El camino a pie empieza en el punto exacto")
    check(first.duration > 60, "El tramo añadido suma tiempo a pie")
    print("Pruebas de caminos ajustados correctas")
}

@MainActor
func testTripPlanning() async throws {
    let stops = (0..<3).map { TransitStop(id: "trip-\($0)", name: "Stop \($0)",
        point: GeoPoint(latitude: 32 + Double($0) * 0.01, longitude: -117)) }
    let network = TripNetwork(version: "synthetic", services: [
        TripService(id: "one", name: "One", direction: nil, stops: Array(stops[0...1]), circular: false),
        TripService(id: "two", name: "Two", direction: nil, stops: Array(stops[1...2]), circular: false),
    ])
    let provider = SyntheticTripWalkingProvider()
    let planner = TripPlanner(network: network, provider: provider,
                              preferences: .init(walkingMeters: 800, transfers: 0, requestsPerBatch: 1))
    var result = try await planner.search(from: stops[0].point, to: stops[2].point)
    var batches = 1
    while case .paused = result {
        batches += 1
        check(batches < 30, "Walking cache makes each resumed batch advance")
        result = try await planner.search(from: stops[0].point, to: stops[2].point)
    }
    guard case .found(let trip) = result else { fatalError("A transfer must connect the two services") }
    check(trip.transfers == 1 && trip.exceedsPreferences, "Transfer preferences are soft")
    check(trip.catalogVersion == "synthetic", "Trip captures its catalog version")
    result = try await planner.search(from: stops[2].point, to: stops[0].point)
    batches = 0
    while case .paused = result {
        batches += 1
        check(batches < 30, "Reverse search completes its batches")
        result = try await planner.search(from: stops[2].point, to: stops[0].point)
    }
    guard case .unavailable = result else {
        fatalError("A linear service must not run in reverse")
    }
    let direct = TripService(id: "direct", name: "Direct", direction: nil, stops: [stops[0], stops[2]], circular: false)
    let directPlanner = TripPlanner(network: .init(version: "synthetic", services: network.services + [direct]),
                                    provider: SyntheticTripWalkingProvider())
    guard case .found(let directTrip) = try await directPlanner.search(from: stops[0].point, to: stops[2].point) else {
        fatalError("Direct service must be available")
    }
    check(directTrip.transfers == 0, "A direct service wins over a transfer")
    let selectedPlanner = TripPlanner(network: .init(version: "synthetic", services: network.services + [direct]),
                                      provider: SyntheticTripWalkingProvider(), preferences: .init(requiredRouteID: "two"))
    guard case .found(let selectedTrip) = try await selectedPlanner.search(from: stops[0].point, to: stops[2].point) else {
        fatalError("The selected route must be reachable through a transfer")
    }
    check(selectedTrip.legs.contains {
        if case .ride(let service, _) = $0 { return service.id == "two" }
        return false
    }, "A faster trip cannot bypass the selected route")
    let missingPlanner = TripPlanner(network: network, provider: SyntheticTripWalkingProvider(),
                                     preferences: .init(requiredRouteID: "missing"))
    guard case .unavailable = try await missingPlanner.search(from: stops[0].point, to: stops[2].point) else {
        fatalError("No trip should be returned for a missing selected route")
    }
    let farOrigin = GeoPoint(latitude: stops[0].point.latitude - 0.009, longitude: -117)
    let expanded = TripPlanner(network: .init(version: "synthetic", services: [direct]),
                               provider: SyntheticTripWalkingProvider(maximumDistance: 1500))
    guard case .found(let expandedTrip) = try await expanded.search(from: farOrigin, to: stops[2].point) else {
        fatalError("Walking preferences must not block the only connection")
    }
    check(expandedTrip.walkingMeters > 800 && expandedTrip.exceedsPreferences, "Walking preference expands automatically")
    do {
        _ = try await directPlanner.search(from: .init(latitude: .nan, longitude: 0), to: stops[2].point)
        fatalError("Invalid coordinates must be rejected")
    } catch TripPlanningError.invalidInput { }
    print("Pruebas de planificación correctas")
}
try await testTripPlanning()

@MainActor
func testExcludedRoutes() async throws {
    let stops = (0..<3).map { TransitStop(id: "excl-\($0)", name: "Stop \($0)",
        point: GeoPoint(latitude: 32 + Double($0) * 0.01, longitude: -117)) }
    let services = [
        TripService(id: "one", name: "One", direction: nil, stops: Array(stops[0...1]), circular: false),
        TripService(id: "two", name: "Two", direction: nil, stops: Array(stops[1...2]), circular: false),
        TripService(id: "direct", name: "Direct", direction: nil, stops: [stops[0], stops[2]], circular: false),
    ]
    func plan(_ excluded: Set<String>) async throws -> TripSearchResult {
        let planner = TripPlanner(network: .init(version: "synthetic", services: services), provider: SyntheticTripWalkingProvider(),
                                  preferences: .init(excludedRouteIDs: excluded))
        var result = try await planner.search(from: stops[0].point, to: stops[2].point)
        while case .paused = result { result = try await planner.search(from: stops[0].point, to: stops[2].point) }
        return result
    }
    guard case .found(let alternative) = try await plan(["direct"]) else { fatalError("Sin la directa queda el transbordo") }
    let used = alternative.legs.compactMap { leg -> String? in if case .ride(let service, _) = leg { return service.id } else { return nil } }
    check(used == ["one", "two"], "La alternativa no usa las rutas excluidas")
    guard case .unavailable = try await plan(["direct", "two"]) else { fatalError("Sin rutas útiles no hay viaje") }

    // Turno de caminatas: de a una, en orden, y una espera cancelada no ocupa el turno.
    let gate = WalkingRequestGate()
    var order: [Int] = []
    var running = 0, peak = 0
    let tasks = (0..<3).map { index in
        Task { @MainActor in
            try await gate.acquire()
            defer { gate.release() }
            running += 1; peak = max(peak, running)
            try await Task.sleep(nanoseconds: 20_000_000)
            order.append(index)
            running -= 1
        }
    }
    let cancelled = Task { @MainActor in try await gate.acquire(); gate.release(); order.append(99) }
    await Task.yield()
    cancelled.cancel()
    for task in tasks { try await task.value }
    check((try? await cancelled.value) == nil, "La espera cancelada termina con error")
    check(peak == 1 && order == [0, 1, 2], "Las caminatas se piden de a una y en orden")
    try await gate.acquire()
    gate.release()
    print("Pruebas de rutas excluidas y turno de caminatas correctas")
}
try await testExcludedRoutes()

@MainActor
func testTripSearchSession() async throws {
    let stops = (0..<3).map { TransitStop(id: "sess-\($0)", name: "Stop \($0)",
        point: GeoPoint(latitude: 32 + Double($0) * 0.01, longitude: -117)) }
    let network = TripNetwork(version: "session", services: [
        // Con trazado, para que cada opción tenga duración medible.
        TripService(id: "one", name: "R1: Uno", direction: nil, stops: Array(stops[0...1]), circular: false,
                    geometry: [stops[0...1].map(\.point)]),
        TripService(id: "two", name: "R2: Dos", direction: nil, stops: Array(stops[1...2]), circular: false,
                    geometry: [stops[1...2].map(\.point)]),
        TripService(id: "direct", name: "R3: Directa", direction: nil, stops: [stops[0], stops[2]], circular: false,
                    geometry: [[stops[0].point, stops[2].point]]),
    ])
    let session = TripSearchSession(walkOnlyEnabled: false) { SyntheticTripWalkingProvider() }
    var framed: PlannedTrip?
    session.calculate(network: network, origin: stops[0].point, destination: stops[2].point, requiredRouteID: nil, departure: nil, onFound: { framed = $0 })
    check(session.working, "La búsqueda queda en curso")
    for _ in 0..<400 where session.working || session.searchingAlternative { try await Task.sleep(nanoseconds: 10_000_000) }
    check(!session.working && session.trip != nil && framed != nil, "Encuentra el viaje y avisa para encuadrar el mapa")
    check(TripSearchSession.routeLabel(session.trip!) == "R3", "Recomienda la ruta directa")
    check(session.recommended != nil && session.alternative.map(TripSearchSession.routeLabel) == "R1 + R2",
          "La otra opción usa rutas distintas")
    // Una alternativa al menos 5 min más rápida sin caminar más pasa a recomendada.
    func walkTrip(_ seconds: Double, _ meters: Double) -> PlannedTrip {
        let a = GeoPoint(latitude: 32, longitude: -117), b = GeoPoint(latitude: 32, longitude: -117 + meters / 94_400)
        let route = WalkingRoute(points: [a, b], steps: [], duration: seconds)
        return PlannedTrip(catalogVersion: "session", legs: [.walk(from: a, to: b, route: route)], transfers: 0,
                           walkingMeters: route.length, exceedsPreferences: false)
    }
    check(TripSearchSession.isClearlyFaster(walkTrip(600, 500), than: walkTrip(1200, 500)), "La más rápida se recomienda")
    check(!TripSearchSession.isClearlyFaster(walkTrip(1000, 500), than: walkTrip(1200, 500)), "2 min no cambian la recomendada")
    check(!TripSearchSession.isClearlyFaster(walkTrip(600, 900), than: walkTrip(1200, 500)), "Si camina más no se cambia")
    session.invalidate()
    check(session.trip == nil && session.alternative == nil && session.recommended == nil && session.message.isEmpty, "Invalidar limpia todo")
    session.calculate(network: network, origin: stops[0].point, destination: stops[0].point, requiredRouteID: nil, departure: nil)
    check(session.message == "Elige un destino distinto del origen." && !session.working, "Origen y destino iguales")
    print("Pruebas de la búsqueda de Inicio correctas")
}
try await testTripSearchSession()

/// Rodea un 30 %: un punto intermedio desplazado. Puede simular el límite de Apple Maps.
@MainActor final class DetourCountingProvider: TripWalkingProvider {
    var calls = 0
    var throttles = false
    func route(from: GeoPoint, to: GeoPoint) async throws -> WalkingRoute? {
        calls += 1
        if throttles { throw TripPlanningError.throttled }
        let middle = GeoPoint(latitude: (from.latitude + to.latitude) / 2,
                              longitude: (from.longitude + to.longitude) / 2 + from.distance(to: to) * 0.42 / 94000)
        return WalkingRoute(points: [from, middle, to], steps: [], duration: 0)
    }
}

@MainActor func testThrottledWalks() async throws {
    // Cupo: 3 por minuto; sin cupo hasta que sale la más antigua de la ventana o pasa el bloqueo de Apple.
    let base = Date(timeIntervalSince1970: 10_000)
    let ledger = WalkRequestLedger(limit: 3)
    for second in 0..<3 { ledger.record(at: base.addingTimeInterval(Double(second))) }
    check(!ledger.available(at: base.addingTimeInterval(5)), "Sin cupo tras el límite")
    check(ledger.nextAvailable(at: base.addingTimeInterval(5)) == base.addingTimeInterval(60), "El cupo vuelve al salir la primera")
    check(ledger.available(at: base.addingTimeInterval(60)) && !ledger.available(2, at: base.addingTimeInterval(60)),
          "Vuelve de a una consulta")
    check(!WalkRequestLedger(limit: 5).available(reserve: 5), "La reserva queda libre para otros usos")
    let blocked = WalkRequestLedger(limit: 45)
    blocked.exhaust(for: 30, at: base)
    check(!blocked.available(at: base.addingTimeInterval(29)) && blocked.available(at: base.addingTimeInterval(30)),
          "Apple limitó: se espera lo que indicó")

    // Viajes guardados antes del campo `estimated` se siguen leyendo; el campo se conserva al guardar.
    let old = #"{"points":[{"latitude":32,"longitude":-117},{"latitude":32.001,"longitude":-117}],"steps":[],"duration":60}"#
    let decoded = try JSONDecoder().decode(WalkingRoute.self, from: Data(old.utf8))
    check(!decoded.estimated && decoded.length > 100, "Caminata guardada sin «estimated»")
    let estimate = WalkingRoute.estimate(from: .init(latitude: 32, longitude: -117), to: .init(latitude: 32.001, longitude: -117), meters: 150)
    let again = try JSONDecoder().decode(WalkingRoute.self, from: JSONEncoder().encode(estimate))
    check(again.estimated && abs(again.length - 150) < 1, "La estimación conserva su largo y su marca")

    let a = TransitStop(id: "thr-a", name: "A", point: .init(latitude: 32, longitude: -117))
    let b = TransitStop(id: "thr-b", name: "B", point: .init(latitude: 32.02, longitude: -117))
    let network = TripNetwork(version: "throttle", services: [
        TripService(id: "thr", name: "R9: Larga", direction: nil, stops: [a, b], circular: false, geometry: [[a.point, b.point]]),
    ])
    let origin = GeoPoint(latitude: 31.9982, longitude: -117), destination = GeoPoint(latitude: 32.0218, longitude: -117)
    func walks(_ trip: PlannedTrip) -> [WalkingRoute] {
        trip.legs.compactMap { if case .walk(_, _, let route) = $0 { return route } else { return nil } }
    }

    // Sin cupo: el viaje sale igual, sin consultar, con caminatas estimadas más largas que la línea recta.
    let exhausted = WalkRequestLedger(limit: 45)
    exhausted.exhaust(for: 60)
    let provider = DetourCountingProvider()
    let planner = TripPlanner(network: network, provider: provider, ledger: exhausted)
    guard case .found(let estimated) = try await planner.searchContinuously(from: origin, to: destination) else {
        check(false, "Sin cupo encuentra el viaje"); return
    }
    check(provider.calls == 0 && estimated.hasEstimatedWalks, "Sin cupo estima sin llamar a Apple Maps")
    check(walks(estimated).allSatisfy { $0.estimated && $0.length > ($0.points.first!.distance(to: $0.points.last!)) * 1.3 },
          "La estimación suma el rodeo típico")

    // Apple limita en medio de la búsqueda: estima en vez de fallar o esperar.
    let throttling = DetourCountingProvider()
    throttling.throttles = true
    let limited = TripPlanner(network: network, provider: throttling, ledger: WalkRequestLedger(limit: 45))
    guard case .found(let fallback) = try await limited.searchContinuously(from: origin, to: destination) else {
        check(false, "Con límite de Apple encuentra el viaje"); return
    }
    check(throttling.calls > 0 && fallback.hasEstimatedWalks, "El límite de Apple deja caminatas estimadas")

    // Reemplazar una caminata ajusta los metros a pie.
    if let index = estimated.legs.firstIndex(where: { if case .walk = $0 { return true } else { return false } }),
       case .walk(let from, let to, let route) = estimated.legs[index] {
        let real = WalkingRoute(points: [from, to], steps: [], duration: 100)
        let replaced = estimated.replacingWalk(at: index, with: real)
        check(abs(replaced.walkingMeters - (estimated.walkingMeters - route.length + real.length)) < 0.01, "Metros a pie al confirmar")
    }

    // La búsqueda de Inicio confirma las estimadas apenas vuelve el cupo.
    let shortBlock = WalkRequestLedger(limit: 45)
    shortBlock.exhaust(for: 1)
    let confirming = DetourCountingProvider()
    let session = TripSearchSession(walkOnlyEnabled: false, ledger: shortBlock) { confirming }
    session.calculate(network: network, origin: origin, destination: destination, requiredRouteID: nil, departure: nil)
    for _ in 0..<200 where session.working { try await Task.sleep(nanoseconds: 10_000_000) }
    check(session.trip?.hasEstimatedWalks == true && session.confirmingWalks, "Primero muestra el viaje estimado")
    for _ in 0..<400 where session.confirmingWalks { try await Task.sleep(nanoseconds: 10_000_000) }
    check(session.trip.map { !$0.hasEstimatedWalks } == true && confirming.calls >= 2, "Luego lo confirma con caminatas reales")
    check(session.trip.map { walks($0).allSatisfy { $0.points.count == 3 } } == true, "Usa los caminos medidos")
    session.invalidate()
    print("Pruebas de caminatas estimadas sin cupo correctas")
}
try await testThrottledWalks()
try await testSnappedWalkingRoutes()


func testTransitProgress() {
    let base = Date(timeIntervalSince1970: 5000)
    func point(_ meters: Double) -> GeoPoint { .init(latitude: 32 + meters / 111195, longitude: -117) }
    var engine = TransitProgressEngine(path: [point(0), point(1000)], destination: point(1000))
    var notifications = 0
    for index in 0...20 {
        let time = base.addingTimeInterval(Double(index * 3))
        let value = engine.update(.init(point: point(Double(index * 50)), accuracy: 5, timestamp: time), now: time)
        if value?.notifyAlighting == true { notifications += 1 }
    }
    check(notifications == 1, "Alighting notification is emitted once")
    var passed: TransitRideProgress?
    for step in 0..<3 {
        let later = base.addingTimeInterval(70 + Double(step * 3))
        passed = engine.update(.init(point: point(1200 + Double(step * 10)), accuracy: 5, timestamp: later), now: later)
        if step == 0 { check(passed?.passedStop == false, "Una sola lectura no basta para avisar que pasaste la parada") }
    }
    check(passed?.passedStop == true, "Passing the end of the path offers replanning")
    let later = base.addingTimeInterval(80)
    let stale = engine.update(.init(point: point(1000), accuracy: 100, timestamp: later), now: later)
    check(stale == nil, "Imprecise GPS cannot advance a ride")

    // Aviso por tiempo: en un tramo largo a ~8 m/s avisa a unos 2 min, antes de los 600 m, y una vez «la siguiente».
    let long = (0...40).map { point(Double($0) * 100) }
    var ride = TransitProgressEngine(path: long, destination: point(4000))
    var firstAlert: Double?
    var nextAlerts = 0
    var lastSpeed: Double?
    for index in 0...500 {
        let meters = min(4000, Double(index) * 8 * 3)
        let time = base.addingTimeInterval(Double(index * 3))
        guard let value = ride.update(.init(point: point(meters), accuracy: 5, timestamp: time), now: time) else { continue }
        if value.notifyAlighting, firstAlert == nil { firstAlert = value.remaining }
        if value.notifyNext { nextAlerts += 1 }
        lastSpeed = value.speed
        if meters >= 4000 { break }
    }
    check((firstAlert ?? 0) > 600 && (firstAlert ?? 0) <= 1100, "El aviso llega ~2 min antes, no a 350 m")
    check(nextAlerts == 1, "«Tu parada es la siguiente» se avisa una vez")
    check(abs((lastSpeed ?? 0) - 8) < 1, "La velocidad medida sigue a la real")
    check(abs(TransitProgressEngine.seconds(for: 1000, speed: 10) - 100) < 0.01, "ETA con la velocidad medida")
    check(TransitProgressEngine.seconds(for: 1000, speed: 0) == 1000 / (TripCost.ridingSpeed * 0.7), "Detenido no dispara la ETA")
    // Parado al subir: la ETA sigue siendo la esperada, no se duplica.
    var standing = TransitProgressEngine(path: long, destination: point(4000))
    var still: TransitRideProgress?
    for second in stride(from: 0, through: 30, by: 3) {
        let time = base.addingTimeInterval(Double(second))
        still = standing.update(.init(point: point(0), accuracy: 5, timestamp: time), now: time)
    }
    check(still.map { abs($0.secondsRemaining - $0.remaining / TripCost.ridingSpeed) < 0.5 } == true,
          "Detenido al subir no cambia la ETA esperada")

    // Desvío: una lectura suelta fuera del trazado no basta; tres en 15 s sí.
    var detour = TransitProgressEngine(path: long, destination: point(4000))
    _ = detour.update(.init(point: point(0), accuracy: 5, timestamp: base), now: base)
    func away(_ seconds: Double) -> TransitRideProgress? {
        let time = base.addingTimeInterval(seconds)
        return detour.update(.init(point: .init(latitude: 32 + 100 / 111195, longitude: -117 + 0.001), accuracy: 5, timestamp: time), now: time)
    }
    check(away(5)?.offRoute == false, "Una lectura fuera del trazado no es desvío")
    _ = away(12)
    check(away(22)?.offRoute == true, "Tres lecturas fuera en 15 s sí son desvío")
    print("Pruebas de seguimiento de transporte correctas")
}
testTransitProgress()


@MainActor final class DeferredTripWalkingProvider: TripWalkingProvider {
    private var pending: CheckedContinuation<WalkingRoute?, Error>?
    private var waiter: CheckedContinuation<Void, Never>?
    private var endpoints: (GeoPoint, GeoPoint)?

    func route(from: GeoPoint, to: GeoPoint) async throws -> WalkingRoute? {
        endpoints = (from, to)
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            waiter?.resume()
            waiter = nil
        }
    }
    func waitForRequest() async {
        if pending != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func complete() {
        guard let endpoints else { return }
        pending?.resume(returning: .init(points: [endpoints.0, endpoints.1], steps: [], duration: 60))
        pending = nil
    }
}

@MainActor func testTripCancellationAndExpansion() async throws {
    let stops = (0..<5).map { TransitStop(id: "chain-\($0)", name: "Stop \($0)",
        point: GeoPoint(latitude: 32 + Double($0) * 0.01, longitude: -117)) }
    let services = (0..<4).map { TripService(id: "service-\($0)", name: "Service \($0)", direction: nil,
        stops: [stops[$0], stops[$0 + 1]], circular: false) }
    let network = TripNetwork(version: "chain", services: services)
    let planner = TripPlanner(network: network, provider: SyntheticTripWalkingProvider())
    guard case .found(let trip) = try await planner.search(from: stops[0].point, to: stops[4].point) else {
        fatalError("Three transfers must remain possible")
    }
    check(trip.transfers == 3 && trip.exceedsPreferences, "Two transfers is a preference, not a hard cap")
    let provider = DeferredTripWalkingProvider()
    let cancellable = TripPlanner(network: network, provider: provider)
    let request = Task {
        try await cancellable.search(from: GeoPoint(latitude: 31.999, longitude: -117), to: stops[4].point)
    }
    await provider.waitForRequest()
    await cancellable.cancel()
    provider.complete()
    do {
        _ = try await request.value
        fatalError("A cancelled search must ignore its late route")
    } catch is CancellationError { }
    let geometryServices = TripNetwork(catalog: .sample).services
    check(!geometryServices.isEmpty && geometryServices.allSatisfy { $0.stops.isEmpty }, "Geometry services keep calculated access separate from confirmed stops")
    print("Pruebas de cancelación y ampliación correctas")
}
try await testTripCancellationAndExpansion()


@MainActor func testTripSearchWork() async throws {
    let services = (0..<100).map { service in
        TripService(id: "grid-\(service)", name: "Synthetic", direction: nil,
            stops: (0..<10).map { stop in
                TransitStop(id: "grid-\(service)-\(stop)", name: "Synthetic",
                    point: .init(latitude: 32 + Double(stop) * 0.001, longitude: -117 + Double(service) * 0.01))
            }, circular: false)
    }
    let provider = SyntheticTripWalkingProvider()
    let planner = TripPlanner(network: .init(version: "large", services: services), provider: provider)
    let result = try await planner.search(from: services[0].stops.first!.point, to: services[0].stops.last!.point)
    guard case .found(let trip) = result else { fatalError("Large catalogs must retain a direct connection") }
    check(provider.calls == 0 && trip.transfers == 0, "Lazy walking search does not request every possible stop pair")
    print("Pruebas de búsqueda progresiva correctas")
}
try await testTripSearchWork()

@MainActor func testCalculatedAccess() async throws {
    let a = GeoPoint(latitude: 32, longitude: -117)
    let b = GeoPoint(latitude: 32.02, longitude: -117)
    let service = TripService(id: "line", name: "Example", direction: nil, stops: [], circular: false, geometry: [[a,b]])
    let services = try RouteAccess.services([service], origin: a, destination: b)
    check(services.count == 1 && services[0].stops.count > 2, "Calculated access generated per query")
    check(services[0].stops.allSatisfy(\.suggested), "Calculated access is always suggested")
    let encoded = try JSONEncoder().encode(services[0].stops[0])
    check(!(try JSONDecoder().decode(TransitStop.self, from: encoded)).suggested, "Suggested access cannot enter the permanent stop schema")
    let path = services[0].section(through: [services[0].stops[1], services[0].stops[services[0].stops.count-2]])
    check(path != nil && path!.first != a && path!.last != b, "Ride geometry clips at measured access positions")
    check(services[0].section(through: [services[0].stops.last!,services[0].stops.first!]) == nil, "Linear geometry is not reversed")
    let split = TripService(id: "split", name: "Example", direction: nil, stops: [], circular: false, geometry: [[a,b],[.init(latitude:33,longitude:-117),.init(latitude:33.01,longitude:-117)]])
    let parts = try RouteAccess.services([split], origin:a,destination:b)
    check(parts.count == 2 && parts.allSatisfy { $0.geometry.count == 1 }, "Disconnected geometry remains disconnected")
    let planner = TripPlanner(network:.init(version:"access",services:[service]),provider:SyntheticTripWalkingProvider())
    var result = try await planner.search(from:a,to:b)
    for _ in 0..<20 {
        if case .paused = result { result = try await planner.search(from:a,to:b) } else { break }
    }
    guard case .found(let trip) = result else { fatalError("Geometry-only route must support a journey") }
    check(trip.legs.contains { if case .ride(_,let stops) = $0 { return stops.first!.suggested && stops.last!.suggested }; return false }, "Single journey flow includes suggested boarding and alighting")
    print("Pruebas de accesos calculados correctas")
}
try await testCalculatedAccess()

/// Caminatas que rodean (más largas que la recta) y registro de cada par pedido.
final class RecordingDetourProvider: TripWalkingProvider, @unchecked Sendable {
    var requests: [(from: GeoPoint, to: GeoPoint)] = []
    func route(from: GeoPoint, to: GeoPoint) async throws -> WalkingRoute? {
        requests.append((from, to))
        let middle = GeoPoint(latitude: (from.latitude + to.latitude) / 2, longitude: (from.longitude + to.longitude) / 2 + 0.002)
        return WalkingRoute(points: [from, middle, to], steps: [], duration: 600)
    }
}

@MainActor func testNearbyWalksReuseMeasurement() async throws {
    // Una ruta sin paradas: los puntos sugeridos salen cada 25 m alrededor del origen y del destino.
    let a = GeoPoint(latitude: 32.50, longitude: -117.02), b = GeoPoint(latitude: 32.53, longitude: -117.02)
    let service = TripService(id: "line", name: "Line", direction: nil, stops: [], circular: false, geometry: [[a, b]])
    let origin = GeoPoint(latitude: 32.501, longitude: -117.024), destination = GeoPoint(latitude: 32.529, longitude: -117.024)
    let provider = RecordingDetourProvider()
    let planner = TripPlanner(network: .init(version: "nearby", services: [service]), provider: provider)
    var result = try await planner.search(from: origin, to: destination)
    for _ in 0..<40 { if case .paused = result { result = try await planner.search(from: origin, to: destination) } else { break } }
    guard case .found = result else { fatalError("La ruta debe servir para el viaje") }
    let repeated = provider.requests.enumerated().contains { index, request in
        provider.requests[..<index].contains { earlier in
            (earlier.from == request.from && earlier.to.distance(to: request.to) <= 40)
                || (earlier.to == request.to && earlier.from.distance(to: request.from) <= 40)
        }
    }
    check(!repeated, "No se pide otra caminata a un punto a pocos metros de uno ya medido")
    // La red preparada en caché cambia si se mueven puntos aunque la ruta conserve su nombre y sus vértices.
    let moved = TripService(id: "line", name: "Line", direction: nil, stops: [], circular: false,
                            geometry: [[GeoPoint(latitude: 32.60, longitude: -117.10), GeoPoint(latitude: 32.63, longitude: -117.10)]])
    let before = try RouteAccess.services([service], origin: origin, destination: destination)
    let after = try RouteAccess.services([moved], origin: origin, destination: destination)
    check(before[0].geometry != after[0].geometry && after[0].geometry == moved.geometry, "Una ruta movida no reutiliza el trazado anterior")
    print("Pruebas de caminatas vecinas correctas")
}
try await testNearbyWalksReuseMeasurement()

let packageImage = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEYGh0dHx8fExciJCIeJBweHx7/2wBDAQUFBQcGBw4ICA4eFBEUHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh7/wAARCAAYABgDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAf/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAAAAb/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCOgL5GAAAAAAP/2Q==")!
var imageDocument = try JSONSerialization.jsonObject(with: publishedData) as! [String: Any]
imageDocument["version"] = "images"
var imageFeatures = imageDocument["features"] as! [[String: Any]]
let imageKey = String(repeating: "b", count: 64)
imageFeatures[0]["media"] = [imageKey]
imageDocument["features"] = imageFeatures
let imageCatalog = try JSONSerialization.data(withJSONObject: imageDocument, options: [.sortedKeys])
func imageDigest(_ data: Data) -> String { String(repeating: data == imageCatalog ? "a" : data == packageImage ? "b" : "c", count: 64) }
let imageDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let mediaCache = try FileCatalogMediaCache(directory: imageDirectory)
let asset = CatalogAsset(id: imageKey, bytes: packageImage.count, sha256: imageKey, mimeType: "image/jpeg", downloadURL: URL(string: "?asset=example")!, width: 24, height: 24)
let imageManifest = CatalogManifest(version: "images", schemaVersion: 2, bytes: imageCatalog.count, sha256: imageDigest(imageCatalog), downloadURL: snapshotURL, assets: [asset])
let imageTransport = FixtureCatalogTransport()
let imageCache = MemoryCatalogCache()
imageTransport.values[syncEndpoint] = try JSONEncoder().encode(imageManifest)
imageTransport.values[snapshotURL] = imageCatalog
let imageURL = URL(string: "?asset=example", relativeTo: syncEndpoint)!.absoluteURL
imageTransport.values[imageURL] = packageImage
let imageSync = CatalogSynchronizer(transport: imageTransport, cache: imageCache, digest: { @Sendable in imageDigest($0) }, allowLoopbackHTTP: false, mediaCache: mediaCache)
_ = try await imageSync.update(from: syncEndpoint, force: true)
check(try mediaCache.contains(asset, digest: imageDigest), "Images are checked and stored before catalog replacement")
try FileManager.default.removeItem(at: mediaCache.url(for: imageKey)!)
let previousCalls = imageTransport.calls
_ = try await imageSync.update(from: syncEndpoint, force: true)
check(imageTransport.calls == previousCalls + 2, "Same-version refresh repairs missing images without downloading the catalog")
try Data("corrupt".utf8).write(to: mediaCache.url(for: imageKey)!)
imageTransport.values[imageURL] = Data("corrupt".utf8)
do { _ = try await imageSync.update(from: syncEndpoint, force: true); fatalError("Corrupt image must fail") } catch CatalogSyncError.integrity { }
check(imageCache.snapshot?.version == "images", "Image failure preserves the saved catalog")
try mediaCache.collect(keeping: [])
check(!FileManager.default.fileExists(atPath: mediaCache.url(for: imageKey)!.path), "Unreferenced image files are collected")
try FileManager.default.removeItem(at: imageDirectory)
print("Pruebas de imágenes correctas")

@MainActor func testCalculatedTransfers() async throws {
    let origin=GeoPoint(latitude:32,longitude:-117)
    let middle=GeoPoint(latitude:32.01,longitude:-117)
    let destination=GeoPoint(latitude:32.01,longitude:-116.99)
    let services=[TripService(id:"north",name:"North",direction:nil,stops:[],circular:false,geometry:[[origin,middle]]),TripService(id:"east",name:"East",direction:nil,stops:[],circular:false,geometry:[[middle,destination]])]
    let provider=SyntheticTripWalkingProvider(maximumDistance:100)
    let planner=TripPlanner(network:.init(version:"transfer",services:services),provider:provider,preferences:.init(walkingMeters:800,transfers:2,requestsPerBatch:100))
    var result=try await planner.search(from:origin,to:destination)
    for _ in 0..<10 { if case .paused = result {result=try await planner.search(from:origin,to:destination)} else {break} }
    guard case .found(let trip)=result else {fatalError("Calculated transfer must remain usable with a pedestrian route")}
    check(trip.transfers==1,"Calculated junction supports a transfer")
    check(trip.legs.contains { if case .walk(_,_,let route)=$0 {return route.length>2};return false },"Crossing needs an actual pedestrian connection")
    let cache = TripTransferCache()
    let fixture = TripNetwork(version: "transfer", services: services)
    let coldProvider = SyntheticTripWalkingProvider(maximumDistance: 100)
    let cold = TripPlanner(network: fixture, provider: coldProvider, transferCache: cache)
    guard case .found = try await cold.search(from: origin, to: destination) else {
        fatalError("Initial transfer search must succeed")
    }
    let warmProvider = SyntheticTripWalkingProvider(maximumDistance: 100)
    let warm = TripPlanner(network: fixture, provider: warmProvider, transferCache: cache)
    guard case .found(let repeated) = try await warm.search(from: origin, to: destination) else {
        fatalError("Repeated transfer search must succeed")
    }
    check(repeated.transfers == 1 && warmProvider.calls > 0 && warmProvider.calls < coldProvider.calls,
          "Reuse confirmed transfer walks across planners while checking access and egress again")
    let recoveringProvider = SyntheticTripWalkingProvider(maximumDistance: 100)
    recoveringProvider.failOnCall = 2
    let recovering = TripPlanner(network: fixture, provider: recoveringProvider,
                                 preferences: .init(requestsPerBatch: 1))
    guard case .paused = try await recovering.search(from: origin, to: destination) else {
        fatalError("A single-call batch must pause")
    }
    do {
        _ = try await recovering.search(from: origin, to: destination)
        fatalError("The temporary provider error must reach the caller")
    } catch TripPlanningError.tryAgainLater {}
    var resumed = try await recovering.search(from: origin, to: destination)
    for _ in 0..<20 {
        guard case .paused = resumed else { break }
        resumed = try await recovering.search(from: origin, to: destination)
    }
    guard case .found(let recovered) = resumed else { fatalError("The query must resume after a temporary error") }
    check(recovered.transfers == trip.transfers && abs(recovered.walkingMeters - trip.walkingMeters) < 0.01,
          "Resuming must preserve the itinerary")
    check(recoveringProvider.calls == coldProvider.calls + 1, "Only the failed request should be repeated")
    let automaticProvider = SyntheticTripWalkingProvider(maximumDistance: 100)
    automaticProvider.failOnCall = 2
    let automatic = TripPlanner(network: fixture, provider: automaticProvider,
                                preferences: .init(requestsPerBatch: 1))
    guard case .found(let automaticTrip) = try await automatic.searchContinuously(
        from: origin, to: destination, timeout: .seconds(30)
    ) else { fatalError("The planner must resume batches and retry a temporary provider failure") }
    check(automaticTrip.transfers == trip.transfers, "Automatic resumption preserves the itinerary")
    let updated=try await planner.search(from:.init(latitude:32.001,longitude:-117),to:destination)
    if case .found(let changed)=updated {check(changed.catalogVersion=="transfer","Changing the origin rebuilds measured edges")}
    let loop=TripService(id:"loop",name:"Loop",direction:nil,stops:[],circular:true,geometry:[[origin,middle,destination,origin]])
    let prepared=try RouteAccess.services([loop],origin:middle,destination:origin)[0]
    check(prepared.circular,"Only declared closed geometry wraps")
    let end=prepared.stops.last!, start=prepared.stops[1]
    check(prepared.section(through:[end,start]) != nil,"Circular clip follows the declared seam")
    let seam = prepared.stops.first!
    let approach = prepared.section(through: [end, seam])
    check(approach?.last == seam.point && approach?.count ?? 0 > 1, "Circular clip may end exactly at its seam")
    var disconnected = prepared
    disconnected.geometry[0].removeLast()
    check(disconnected.section(through: [end, start]) == nil, "Open geometry never jumps across a seam")
    let open=TripService(id:"open",name:"Open",direction:nil,stops:[],circular:true,geometry:[[origin,middle]])
    check(!(try RouteAccess.services([open],origin:origin,destination:middle))[0].circular,"Circular declaration never invents missing geometry")
    print("Pruebas de conexiones sugeridas correctas")
}
try await testCalculatedTransfers()

/// Como Apple Maps cuando hay que rodear un bulevar: la caminata real es mucho más larga que la línea recta.
final class DetourTripWalkingProvider: TripWalkingProvider, @unchecked Sendable {
    let from: GeoPoint, to: GeoPoint
    init(from: GeoPoint, to: GeoPoint) { self.from = from; self.to = to }
    func route(from start: GeoPoint, to end: GeoPoint) async throws -> WalkingRoute? {
        if start == from && end == to {
            let detour = GeoPoint(latitude: start.latitude, longitude: start.longitude + 0.01)
            return WalkingRoute(points: [start, detour, end], steps: [], duration: 1500)
        }
        return WalkingRoute(points: [start, end], steps: [], duration: start.distance(to: end) / TripCost.walkingSpeed)
    }
    func cancel() async {}
}

@MainActor func testRealWalksReorderOptions() async throws {
    let origin = GeoPoint(latitude: 32, longitude: -117)
    let destination = GeoPoint(latitude: 32.05, longitude: -117)
    func stop(_ id: String, _ latitude: Double) -> TransitStop {
        TransitStop(id: id, name: id, point: GeoPoint(latitude: latitude, longitude: -117))
    }
    // «fast» parece mejor en línea recta (paradas más cerca), pero llegar a su parada obliga a rodear ~1,9 km.
    let fastStart = stop("fast-start", 32.001), slowStart = stop("slow-start", 32.002)
    let services = [
        TripService(id: "fast", name: "Fast", direction: nil, stops: [fastStart, stop("fast-end", 32.049)], circular: false),
        TripService(id: "slow", name: "Slow", direction: nil, stops: [slowStart, stop("slow-end", 32.048)], circular: false),
    ]
    let planner = TripPlanner(network: .init(version: "detour", services: services),
                              provider: DetourTripWalkingProvider(from: origin, to: fastStart.point))
    guard case .found(let trip) = try await planner.searchContinuously(from: origin, to: destination, timeout: .seconds(30)) else {
        fatalError("Both routes reach the destination")
    }
    let used = trip.legs.compactMap { leg -> String? in if case .ride(let service, _) = leg { return service.id }; return nil }
    check(used == ["slow"], "A real walking detour must hand the trip to the option that is now better")
    check(trip.walkingMeters < 1000, "The chosen option avoids the detour")
    print("Pruebas de caminatas reales y orden de opciones correctas")
}
try await testRealWalksReorderOptions()

func testPresentationRules() {
    check(WalkingFormat.turnSymbol("Gira a la izquierda en Calle 2") == "arrow.turn.up.left", "Giro a la izquierda en español")
    check(WalkingFormat.turnSymbol("Take a right onto Calle Emiliano Zapata") == "arrow.turn.up.right", "Giro a la derecha en inglés")
    check(WalkingFormat.turnSymbol("Da vuelta a la DERECHA por Calle Plaza México") == "arrow.turn.up.right", "Giro sin distinguir mayúsculas")
    check(WalkingFormat.turnSymbol("Llegaste al destino") == "mappin.and.ellipse", "Llegada")
    check(WalkingFormat.turnSymbol("Arrive at the destination") == "mappin.and.ellipse", "Llegada en inglés")
    check(WalkingFormat.turnSymbol("Continúa por Calle Las Plazas") == "arrow.up", "Seguir de frente")
    check(WalkingFormat.turnSymbol("") == "arrow.up", "Indicación vacía")

    check(WalkingFormat.sameText("5 y 10-10 de Mayo (Blanco/Dorado)", "5 y 10 → 10 de Mayo (Blanco/Dorado)"), "Sentido repetido con flecha")
    check(WalkingFormat.sameText("5 y 10-CETYS-Jardín Dorado", "5 y 10 → CETYS → Jardin dorado"), "Repetición sin acentos ni mayúsculas")
    check(WalkingFormat.sameText("5 y 10-Homex blanco y naranja", "5 y 10 → Homex (blanco/naranja)") == false, "Un texto con palabras distintas se conserva")
    check(!WalkingFormat.sameText("Recorrido de ejemplo", "Sentido de ejemplo"), "Textos distintos se conservan")
    check(!WalkingFormat.sameText("Centro", "Centro Murúa"), "Un prefijo no es una repetición")

    check(WalkingFormat.distance(0) == "0 m", "Distancia cero")
    check(WalkingFormat.distance(215.4) == "215 m", "Metros redondeados")
    check(WalkingFormat.distance(-5) == "0 m", "Distancia negativa")
    check(WalkingFormat.distance(2_400) == "2,4 km", "Kilómetros con coma decimal")
    check(WalkingFormat.distance(.infinity) == "—", "Distancia no finita")

    func trip(transfers: Int, walking: Double) -> PlannedTrip {
        PlannedTrip(catalogVersion: "v", legs: [], transfers: transfers, walkingMeters: walking, exceedsPreferences: false)
    }
    check(trip(transfers: 0, walking: 0).summary == "Sin transbordos · sin caminar", "Resumen sin cifras vacías")
    check(trip(transfers: 0, walking: 0.4).summary == "Sin transbordos · sin caminar", "Caminata menor a un metro")
    check(trip(transfers: 1, walking: 215).summary == "1 transbordo · 215 m a pie", "Singular de transbordo")
    check(trip(transfers: 2, walking: 2_400).summary == "2 transbordos · 2,4 km a pie", "Plural y kilómetros")
    print("Pruebas de reglas de presentación correctas")
}
testPresentationRules()

func testTripPresentation() {
    check(WalkingFormat.spanish("Take a right onto Calle Cañón Zacatecas") == "Gira a la derecha en Calle Cañón Zacatecas", "Traduce giro a la derecha")
    check(WalkingFormat.spanish("Turn left onto Avenida González Bocanegra") == "Gira a la izquierda en Avenida González Bocanegra", "Traduce giro a la izquierda")
    check(WalkingFormat.spanish("Continue onto Calle Las Plazas") == "Continúa por Calle Las Plazas", "Traduce continuar")
    check(WalkingFormat.spanish("Head north on Avenida Revolución") == "Camina hacia el norte por Avenida Revolución", "Traduce rumbo")
    check(WalkingFormat.spanish("Arrive at the destination") == "Llegaste al destino", "Traduce llegada")
    check(WalkingFormat.spanish("The destination is on your left") == "El destino está a tu izquierda", "Traduce lado del destino")
    check(WalkingFormat.spanish("Da vuelta a la derecha por Calle Plaza México") == "Da vuelta a la derecha por Calle Plaza México", "Conserva el español")
    check(WalkingFormat.spanish("Take the stairs") == "Take the stairs", "Conserva frases desconocidas")

    check(WalkingFormat.minutes(30) == "1 min", "Mínimo un minuto")
    check(WalkingFormat.minutes(240) == "4 min", "Minutos")
    check(WalkingFormat.minutes(3_900) == "1 h 5 min", "Horas y minutos")
    check(WalkingFormat.minutes(3_600) == "1 h", "Hora exacta")
    let noon = Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: .current, year: 2026, month: 11, day: 27, hour: 9, minute: 41))!
    check(WalkingFormat.arrival(after: 1_620, from: noon) == "10:08", "Hora de llegada")

    let a = GeoPoint(latitude: 32.50, longitude: -117.0), b = GeoPoint(latitude: 32.51, longitude: -117.0)
    let named = TripService(id: "r1", name: "R1: Del Cedro-Centro", direction: nil, stops: [], circular: false)
    let plain = TripService(id: "x", name: "Ruta Violeta #1", direction: nil, stops: [], circular: false)
    check(named.shortName == "R1", "Nombre corto con prefijo")
    check(plain.shortName == "Ruta Violeta #1", "Nombre sin prefijo")
    let walk = TripLeg.walk(from: a, to: b, route: WalkingRoute(points: [a, b], steps: [], duration: 600))
    check(walk.isWalk && walk.duration == 600, "Duración de caminata")
    check(abs((walk.distance ?? 0) - a.distance(to: b)) < 1, "Distancia de caminata")
    let trip = PlannedTrip(catalogVersion: "v", legs: [walk, walk], transfers: 0, walkingMeters: 0, exceedsPreferences: false)
    check(trip.duration == 1_200, "Duración total")
    let ride = TripLeg.ride(service: TripService(id: "r", name: "R", direction: nil, stops: [], circular: false),
                            stops: [TransitStop(id: "s1", name: "A", point: a, suggested: false),
                                    TransitStop(id: "s2", name: "B", point: b, suggested: false)])
    if let rideTime = ride.duration {
        let mixed = PlannedTrip(catalogVersion: "v", legs: [walk, ride], transfers: 0, walkingMeters: 0, exceedsPreferences: false)
        check(mixed.duration == 600 + rideTime + TripCost.boardingWait, "La espera en la parada cuenta en la duración")
        check(walk.wait == 0 && ride.wait == TripCost.boardingWait, "Solo se espera al subir")
    }
    check(PlannedTrip(catalogVersion: "v", legs: [], transfers: 0, walkingMeters: 0, exceedsPreferences: false).duration == nil, "Sin etapas no hay duración")
    // Datos publicados que usa el viaje: pasaje, horario, sentido, código y vehículo.
    check(Fare.parse("Tarifa: $16.00 M.N") == 16 && Fare.parse("Estudiantes: $8.00 M.N") == nil && Fare.parse("Pendiente") == nil, "Pasaje general")
    check(Fare.text(16) == "$16" && Fare.text(12.5) == "$12.50", "Formato del pasaje")
    check(ServiceHours.parse("5am-10pm") == ServiceHours(open: 300, close: 1320), "Horario simple")
    check(ServiceHours.parse("3:30 a.m. a 10:30 p.m.") == ServiceHours(open: 210, close: 1350), "Horario con puntos y «a»")
    check(ServiceHours.parse("5:30a.m - 8:00") == ServiceHours(open: 330, close: 1200), "Cierre sin marca es por la tarde")
    let overnight = ServiceHours.parse("4:30a.m - 2:00a.m")
    check(overnight == ServiceHours(open: 270, close: 120) && overnight!.contains(minute: 60) && !overnight!.contains(minute: 200), "Horario que cruza medianoche")
    check(ServiceHours.parse("Pendiente") == nil, "Horario sin datos")
    check(ServiceHours.parse("Lunes a sábado 5am-10pm, domingo 7am-8pm") == nil, "Horario por días no se adivina")
    check(ServiceHours.parse("L-V 5am-10pm") == nil, "Abreviatura de días")
    check(ServiceHours.parse("5am-1pm y 4pm-10pm") == nil, "Varios tramos no se adivinan")

    // Bajada: un alto junto a la parada no basta; caminar sí, o seguir detenido 90 s.
    let t0 = Date(timeIntervalSince1970: 0)
    var light = AlightingDetector()
    check(!light.update(nearStop: true, speed: 0, at: t0) && !light.update(nearStop: true, speed: 0.1, at: t0 + 30),
          "Detenido 30 s junto a la parada sigue a bordo")
    check(!light.update(nearStop: true, speed: 6, at: t0 + 35) && !light.update(nearStop: true, speed: 0, at: t0 + 80),
          "Si el vehículo arranca, la espera vuelve a contar desde cero")
    var walked = AlightingDetector()
    _ = walked.update(nearStop: true, speed: 0, at: t0)
    check(!walked.update(nearStop: true, speed: 1.2, at: t0 + 5) && !walked.update(nearStop: true, speed: 1.3, at: t0 + 12),
          "Dos lecturas caminando aún no confirman")
    check(walked.update(nearStop: true, speed: 1.1, at: t0 + 20), "Caminando junto a la parada: bajaste")
    var waited = AlightingDetector()
    _ = waited.update(nearStop: true, speed: 0, at: t0)
    check(!waited.update(nearStop: true, speed: -1, at: t0 + 100), "Sin velocidad válida no se decide")
    check(waited.update(nearStop: true, speed: 0, at: t0 + 91), "Detenido 90 s junto a la parada: bajaste")
    var far = AlightingDetector()
    check(!far.update(nearStop: false, speed: 1.2, at: t0) && !far.update(nearStop: false, speed: 1.2, at: t0 + 200), "Lejos de la parada no hay bajada")
    var coded = TripService(id: "c", name: "Centro - Aeropuerto", direction: "Centro → Aeropuerto → Módulos", stops: [], circular: false)
    coded.code = "CAM"; coded.group = "Calafias Rojas"; coded.vehicle = "blanco con rojo"; coded.fare = 16
    coded.hours = ServiceHours(open: 300, close: 1320)
    check(coded.shortName == "CAM" && coded.heading == "Módulos" && coded.vehicleHint == "Calafias Rojas · blanco con rojo", "Código, sentido y vehículo")
    let paid = PlannedTrip(catalogVersion: "v", legs: [.ride(service: coded, stops: [TransitStop(id: "p1", name: "A", point: a),
        TransitStop(id: "p2", name: "B", point: b)])], transfers: 0, walkingMeters: 0, exceedsPreferences: false)
    check(paid.fare == 16 && paid.summary == "Sin transbordos · sin caminar · $16", "Pasaje total en el resumen")
    let calendar = Calendar.current
    let night = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: Date())!
    let late = calendar.date(bySettingHour: 21, minute: 40, second: 0, of: Date())!
    let noonTime = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    check(paid.scheduleNotice(at: night)?.contains("opera de 5:00–22:00") == true, "Aviso fuera de horario")
    check(paid.scheduleNotice(at: late)?.contains("deja de pasar a las 22:00") == true, "Aviso de cierre próximo")
    check(paid.scheduleNotice(at: noonTime) == nil, "Sin aviso en horario")

    // Aprendizaje: velocidad real por ruta, familiaridad y ritmo a pie, acotados.
    let learned = RouteLearning(defaults: UserDefaults(suiteName: "learn-\(UUID().uuidString)")!)
    learned.recordRide(meters: 6000, seconds: 600, route: "r9")
    check(learned.speed(for: "r9") == (10 + TripCost.ridingSpeed) / 2 && learned.familiarity(for: "r9") == 1, "Velocidad y uso aprendidos")
    learned.recordRide(meters: 100, seconds: 10, route: "r9")
    check(learned.familiarity(for: "r9") == 1, "Tramos demasiado cortos no cuentan")
    check(learned.fastestSpeed >= learned.speed(for: "r9"), "La estimación usa la velocidad más alta")
    learned.recordWalk(expected: 600, actual: 480)
    check(learned.walkingPace < 1 && learned.walkingPace > 0.9, "Ritmo a pie aprendido poco a poco")

    // Esperas aprendidas: se mezclan con la típica, se acotan y se ignoran valores absurdos.
    let defaults = UserDefaults(suiteName: "waits-\(UUID().uuidString)")!
    let waits = RouteLearning(defaults: defaults)
    check(waits.wait(for: "r1") == TripCost.boardingWait, "Sin historial se usa la espera típica")
    waits.record(600, for: "r1")
    check(waits.wait(for: "r1") == (600 + TripCost.boardingWait) / 2, "La primera espera se mezcla con la típica")
    waits.record(5, for: "r1")
    waits.record(9_000, for: "r1")
    check(waits.wait(for: "r1") == (600 + TripCost.boardingWait) / 2, "Esperas absurdas no cuentan")
    check(RouteLearning(defaults: defaults).wait(for: "r1") == waits.wait(for: "r1"), "El historial persiste")

    // Viaje guardado: ida y vuelta completa, paradas sugeridas incluidas, y caduca a las 6 h.
    let suggestedStop = TransitStop(id: "s-sug", name: "Sugerida", point: b, suggested: true)
    let saved = PlannedTrip(catalogVersion: "v", legs: [walk, .ride(service: TripService(id: "r", name: "R1: Centro", direction: nil,
        stops: [], circular: false), stops: [TransitStop(id: "s1", name: "A", point: a), suggestedStop])],
        transfers: 0, walkingMeters: 100, exceedsPreferences: false)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("trip-\(UUID().uuidString).json")
    let now = Date()
    TripSnapshot.save(.init(trip: saved, index: 1, aboard: true, destinationName: "Centro", savedAt: now), to: file)
    let loaded = TripSnapshot.load(from: file, now: now.addingTimeInterval(60))
    check(loaded?.index == 1 && loaded?.aboard == true && loaded?.destinationName == "Centro", "El viaje se retoma en la misma etapa")
    if case .ride(_, let stops)? = loaded?.restoredTrip.legs.last {
        check(stops.last?.suggested == true && stops.first?.suggested == false, "Las paradas sugeridas se conservan")
    } else { check(false, "El tramo a bordo se restaura") }
    if case .walk(_, _, let route)? = loaded?.restoredTrip.legs.first {
        check(route.duration == 600 && abs(route.length - a.distance(to: b)) < 1, "La caminata se restaura completa")
    } else { check(false, "La caminata se restaura") }
    check(TripSnapshot.load(from: file, now: now.addingTimeInterval(7 * 3600)) == nil, "Un viaje de hace horas no se retoma")
    TripSnapshot.clear(at: file)
    check(TripSnapshot.load(from: file, now: now) == nil, "Al terminar el viaje se borra")
    print("Pruebas de presentación del trayecto correctas")
}
testTripPresentation()
