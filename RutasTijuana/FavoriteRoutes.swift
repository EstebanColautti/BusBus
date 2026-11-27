import Foundation

enum FavoriteRoutes {
    static func decode(_ data: Data) -> [String] {
        (try? JSONDecoder().decode([String].self, from: data)) ?? []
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
