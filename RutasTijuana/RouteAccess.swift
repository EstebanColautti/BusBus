import Foundation

struct RouteMeasure: Sendable {
    let points: [GeoPoint]
    let cumulative: [Double]
    var length: Double { cumulative.last ?? 0 }
    init(_ points: [GeoPoint]) {
        self.points = points
        var values = [0.0]
        for (a, b) in zip(points, points.dropFirst()) { values.append(values.last! + a.distance(to: b)) }
        cumulative = values
    }
    func point(at distance: Double) -> GeoPoint {
        guard points.count > 1 else { return points[0] }
        let distance = min(length, max(0, distance))
        var low = 1, high = points.count - 1
        while low < high { let middle = (low + high) / 2; if cumulative[middle] < distance { low = middle + 1 } else { high = middle } }
        let start = points[low - 1], end = points[low]
        let span = cumulative[low] - cumulative[low - 1]
        let t = span > 0 ? (distance - cumulative[low - 1]) / span : 0
        return .init(latitude: start.latitude + t * (end.latitude - start.latitude), longitude: start.longitude + t * (end.longitude - start.longitude))
    }
    func section(from start: Double, to end: Double) -> [GeoPoint]? {
        guard points.count > 1, start >= 0, end <= length + 0.01, end > start else { return nil }
        var result = [point(at: start)]
        for index in points.indices where cumulative[index] > start && cumulative[index] < end { result.append(points[index]) }
        let last = point(at: end)
        if result.last != last { result.append(last) }
        return result.count > 1 ? result : nil
    }
    func projection(_ point: GeoPoint, segment index: Int) -> (along: Double, meters: Double) {
        let a = points[index], b = points[index + 1], scale = cos(point.latitude * .pi / 180)
        let x = (b.longitude - a.longitude) * scale, y = b.latitude - a.latitude
        let px = (point.longitude - a.longitude) * scale, py = point.latitude - a.latitude
        let squared = x*x + y*y
        let t = squared > 0 ? min(1, max(0, (px*x + py*y) / squared)) : 0
        let projected = GeoPoint(latitude: a.latitude + t * (b.latitude - a.latitude), longitude: a.longitude + t * (b.longitude - a.longitude))
        return (cumulative[index] + t * (cumulative[index + 1] - cumulative[index]), point.distance(to: projected))
    }
    func nearest(_ point: GeoPoint, limit: Int = 4) -> [Double] {
        let candidates = (0..<max(0, points.count - 1)).map { projection(point, segment: $0) }.sorted { $0.meters < $1.meters }
        var selected: [Double] = []
        for candidate in candidates where candidate.meters <= (candidates.first?.meters ?? 0) + 15 {
            if selected.allSatisfy({ abs($0 - candidate.along) > 50 }) { selected.append(candidate.along) }
            if selected.count == limit { break }
        }
        return selected
    }
}

enum RouteAccess {
    private struct Path {
        var service: TripService
        let measure: RouteMeasure
        var positions: Set<Int> = []
        var anchors: Set<Int> = []
    }
    private struct Cell: Hashable { let x: Int; let y: Int }
    private struct Segment { let path: Int; let index: Int }

    /// Parte de la red que no depende del viaje pedido: trazados, cuadrícula y puntos donde se cruzan las rutas.
    /// Antes se recalculaba en cada búsqueda (la parte más costosa); ahora se guarda por versión de la red.
    private struct Prepared {
        let documented: [TripService]
        let paths: [Path]
        let grid: [Cell: [Segment]]
        let scale: Double
    }
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var entries: [String: Prepared] = [:]
        var order: [String] = []
    }
    private static let cache = Cache()

    private static func key(_ source: [TripService]) -> String {
        // Incluye las coordenadas: antes bastaban identificador y cantidad de vértices, y una actualización que
        // movía puntos de una ruta sin cambiar cuántos eran seguía usando el trazado anterior (unos 60 mil puntos: < 1 ms).
        var hasher = Hasher()
        for service in source {
            hasher.combine(service.id)
            hasher.combine(service.circular)
            for stop in service.stops {
                hasher.combine(stop.id)
                hasher.combine(stop.point.latitude.bitPattern)
                hasher.combine(stop.point.longitude.bitPattern)
            }
            hasher.combine(service.geometry.count)
            for line in service.geometry {
                hasher.combine(line.count)
                for point in line {
                    hasher.combine(point.latitude.bitPattern)
                    hasher.combine(point.longitude.bitPattern)
                }
            }
        }
        return "\(source.count):\(hasher.finalize())"
    }

    private static func prepared(_ source: [TripService]) throws -> Prepared {
        let key = key(source)
        cache.lock.lock()
        if let hit = cache.entries[key] { cache.lock.unlock(); return hit }
        cache.lock.unlock()
        let value = try prepare(source)
        cache.lock.lock()
        cache.entries[key] = value
        cache.order.append(key)
        if cache.order.count > 4 { cache.entries.removeValue(forKey: cache.order.removeFirst()) }
        cache.lock.unlock()
        return value
    }

    private static func prepare(_ source: [TripService]) throws -> Prepared {
        let documented = source.filter { !$0.stops.isEmpty }
        var paths = source.filter { $0.stops.isEmpty }.flatMap { service in
            service.geometry.enumerated().compactMap { index, points -> Path? in
                let measure = RouteMeasure(points)
                guard points.count > 1, measure.length > 1 else { return nil }
                var part = service
                part.catalogRouteID = service.catalogRouteID ?? service.id
                part.id = service.id + ":part:\(index)"
                part.geometry = [points]
                part.circular = service.circular && points.first == points.last
                return Path(service: part, measure: measure)
            }
        }
        guard !paths.isEmpty else { return Prepared(documented: documented, paths: [], grid: [:], scale: 1) }
        let reference = paths.flatMap { $0.measure.points }.reduce(0) { $0 + $1.latitude }
            / Double(paths.reduce(0) { $0 + $1.measure.points.count })
        let scale = cos(reference * .pi / 180) * 111195
        var grid: [Cell: [Segment]] = [:]
        for index in paths.indices {
            try Task.checkCancellation()
            let measure = paths[index].measure
            insert(&paths[index], 0, offsets: false); insert(&paths[index], measure.length, offsets: false)
            for segment in 0..<measure.points.count - 1 {
                let a = cell(measure.points[segment], scale), b = cell(measure.points[segment + 1], scale)
                guard abs(a.x - b.x) <= 200 && abs(a.y - b.y) <= 200 else { continue }
                for x in min(a.x, b.x)...max(a.x, b.x) {
                    for y in min(a.y, b.y)...max(a.y, b.y) { grid[.init(x: x, y: y), default: []].append(.init(path: index, index: segment)) }
                }
            }
        }
        for service in documented {
            for stop in service.stops {
                for (path, projection) in connections(at: stop.point, excluding: nil, paths: paths, grid: grid, scale: scale) {
                    insert(&paths[path], projection.along, offsets: true)
                }
            }
        }
        // Encuentros entre rutas: el mejor por cada tramo de 1,5 km (antes uno solo por par, el más cercano,
        // aunque las rutas compartieran kilómetros de calle y conviniera transbordar en otro punto).
        struct Meeting: Hashable { let a: Int; let b: Int; let bucket: Int }
        var meetings: [Meeting: (from: Double, to: Double, meters: Double)] = [:]
        for index in paths.indices {
            try Task.checkCancellation()
            let measure = paths[index].measure
            let count = max(1, Int(ceil(measure.length / 250)))
            for sample in 0...count {
                if sample % 32 == 0 { try Task.checkCancellation() }
                let along = measure.length * Double(sample) / Double(count)
                let point = measure.point(at: along)
                for (other, projection) in connections(at: point, excluding: index, paths: paths, grid: grid, scale: scale) where other > index {
                    let key = Meeting(a: index, b: other, bucket: Int(along / 1500))
                    if projection.meters < (meetings[key]?.meters ?? .infinity) {
                        meetings[key] = (along, projection.along, projection.meters)
                    }
                }
            }
        }
        for (key, meeting) in meetings {
            insert(&paths[key.a], meeting.from, offsets: meeting.meters <= 2)
            insert(&paths[key.b], meeting.to, offsets: meeting.meters <= 2)
        }
        return Prepared(documented: documented, paths: paths, grid: grid, scale: scale)
    }

    private static func cell(_ point: GeoPoint, _ scale: Double) -> Cell {
        .init(x: Int(floor(point.longitude * scale / 200)), y: Int(floor(point.latitude * 111195 / 200)))
    }

    private static func insert(_ path: inout Path, _ along: Double, offsets: Bool) {
        for offset in offsets ? [-25.0, 0, 25] : [0.0] {
            let value = min(path.measure.length, max(0, along + offset))
            path.positions.insert(Int((value * 100).rounded()))
        }
    }

    private static func connections(at point: GeoPoint, excluding: Int?, paths: [Path], grid: [Cell: [Segment]],
                                    scale: Double) -> [Int: (along: Double, meters: Double)] {
        let center = cell(point, scale)
        var best: [Int: (along: Double, meters: Double)] = [:]
        var visited = Set<Int>()
        for x in center.x-2...center.x+2 {
            for y in center.y-2...center.y+2 {
                for segment in grid[.init(x: x, y: y)] ?? [] where segment.path != excluding {
                    guard visited.insert(segment.path &* 1_000_003 &+ segment.index).inserted else { continue }
                    let projected = paths[segment.path].measure.projection(point, segment: segment.index)
                    if projected.meters <= 350, projected.meters < (best[segment.path]?.meters ?? .infinity) {
                        best[segment.path] = projected
                    }
                }
            }
        }
        return best
    }

    /// Prepara la red en segundo plano al abrir la app: la primera búsqueda ya no paga ese costo.
    static func warm(_ source: [TripService]) {
        _ = try? prepared(source)
    }

    /// Servicios con puntos de acceso: los fijos de la red (cacheados) más los cercanos al origen y al destino de este viaje.
    static func services(_ source: [TripService], origin: GeoPoint, destination: GeoPoint) throws -> [TripService] {
        let base = try prepared(source)
        guard !base.paths.isEmpty else { return base.documented }
        var paths = base.paths
        for index in paths.indices {
            try Task.checkCancellation()
            paths[index].anchors = []
            for point in [origin, destination] {
                for along in paths[index].measure.nearest(point) {
                    for offset in [-25.0, 0, 25] {
                        let value = min(paths[index].measure.length, max(0, along + offset))
                        let position = Int((value * 100).rounded())
                        paths[index].positions.insert(position)
                        paths[index].anchors.insert(position)
                    }
                }
            }
            let measure = paths[index].measure
            for end in [0.0, measure.length] { paths[index].anchors.insert(Int((end * 100).rounded())) }
        }
        return base.documented + paths.map { path in
            var service = path.service
            var selected = path.anchors.sorted()
            for position in path.positions.sorted() where !path.anchors.contains(position) {
                if selected.allSatisfy({ abs($0 - position) >= 7500 }) { selected.append(position) }
            }
            for position in selected.sorted() {
                let along = min(path.measure.length, Double(position) / 100)
                if service.circular && along >= path.measure.length - 0.01 { continue }
                let id = "access:\(service.id):\(position)"
                service.stops.append(.init(id: id, name: "Punto sugerido", point: path.measure.point(at: along), suggested: true))
                service.accessPositions[id] = along
            }
            return service
        }
    }
}
