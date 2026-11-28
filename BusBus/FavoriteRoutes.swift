import Foundation

enum FavoriteRoutes {
    static func decode(_ data: Data) -> [String] {
        (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    /// Mueve un favorito un lugar hacia arriba (-1) o hacia abajo (+1).
    static func move(_ id: String, by offset: Int, in data: Data) -> Data {
        var ids = decode(data)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return data }
        ids.swapAt(index, index + offset)
        return (try? JSONEncoder().encode(ids)) ?? data
    }

    static func toggle(_ id: String, in data: Data) -> Data {
        var ids = decode(data)
        if ids.contains(id) { ids.removeAll { $0 == id } }
        else { ids.append(id) }
        return (try? JSONEncoder().encode(ids)) ?? data
    }
}

/// Destinos elegidos en Inicio, del más reciente al más antiguo.
struct RecentDestination: Codable, Equatable, Identifiable {
    var name: String
    var latitude: Double
    var longitude: Double
    /// Dirección para distinguir lugares con el mismo nombre (opcional: los guardados antes no la tienen).
    var detail: String? = nil
    var id: String { name + "|\(latitude)|\(longitude)" }
    var point: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }
}

enum RecentDestinations {
    static let key = "recent-destinations"
    static let limit = 4

    static func decode(_ data: Data) -> [RecentDestination] {
        (try? JSONDecoder().decode([RecentDestination].self, from: data)) ?? []
    }

    /// Añade el destino al principio; quita repetidos por nombre o a menos de ~60 m.
    static func adding(_ item: RecentDestination, to data: Data) -> Data {
        var items = decode(data).filter { old in
            old.name != item.name && (abs(old.latitude - item.latitude) > 0.0006 || abs(old.longitude - item.longitude) > 0.0006)
        }
        items.insert(item, at: 0)
        return (try? JSONEncoder().encode(Array(items.prefix(limit)))) ?? data
    }

    static func removing(_ item: RecentDestination, from data: Data) -> Data {
        (try? JSONEncoder().encode(decode(data).filter { $0 != item })) ?? data
    }
}
