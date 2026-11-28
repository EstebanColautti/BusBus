import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct CatalogManifest: Codable, Equatable {
    let version: String
    let schemaVersion: Int
    let bytes: Int
    let sha256: String
    let downloadURL: URL
    var withdrawnVersions: [String]?
    var assets: [CatalogAsset]? = nil
}
struct PublishedCatalog: Codable {
    struct Information: Codable {
        struct Field: Codable { let category: String; let label: String; let value: String }
        let description: String
        let fields: [Field]
    }
    struct Feature: Codable {
        let id: String
        let name: String
        let groupID: String
        let kind: CatalogFeature.Kind
        let color: String
        let geometry: CatalogGeometry
        let information: Information
        var itinerary: CatalogFeature.Itinerary?
        var routeDetails: CatalogRouteDetails? = nil
        var media: [String]? = nil
    }
    let schemaVersion: Int
    let version: String
    let groups: [CatalogGroup]
    let features: [Feature]
    var serviceInformation: RouteCatalog.ServiceInformation?

    func catalog() throws -> RouteCatalog {
        guard schemaVersion == 2, !version.isEmpty else { throw CatalogSyncError.format }
        guard features.allSatisfy({ feature in
            (feature.routeDetails?.code.map(CatalogPublic.text) ?? true)
            && (feature.routeDetails?.direction.map(CatalogPublic.text) ?? true)
            && ((feature.media?.count ?? 0) <= 6)
            && (feature.media?.allSatisfy { $0.count == 64 && $0.allSatisfy { $0.isHexDigit && !$0.isUppercase } } ?? true)
        }) else { throw CatalogSyncError.format }
        let converted = features.map { feature in
            CatalogFeature(id: feature.id, name: feature.name, groupID: feature.groupID, kind: feature.kind,
                color: feature.color, verified: false, geometry: feature.geometry,
                information: CatalogPublic.information(CatalogInformation(description: feature.information.description,
                    fields: feature.information.fields.map { .init(category: $0.category, label: $0.label,
                        value: $0.value, evidence: "", inferred: false) }), description: true), itinerary: feature.itinerary,
                routeDetails: feature.routeDetails, media: feature.media)
        }
        let catalog = RouteCatalog(schemaVersion: 1, version: version, publishable: true, licenseStatus: "published",
                                   groups: groups, features: converted, serviceInformation: serviceInformation)
        _ = try RouteCatalog.decode(JSONEncoder().encode(catalog), allowPrivate: true)
        guard converted.allSatisfy({ feature in
            if feature.kind != .stop { return true }
            if case .point = feature.geometry { return true }
            return false
        }) else { throw CatalogSyncError.format }
        return catalog
    }
}
struct CatalogSnapshot: Sendable { let version: String; let sha256: String; let data: Data }
/// `Sendable`: la sincronización corre fuera del hilo principal mientras la app lee la misma caché.
protocol CatalogCache: Sendable {
    func snapshots() throws -> [CatalogSnapshot]
    func replace(_ snapshot: CatalogSnapshot) throws
    func remove(versions: Set<String>) throws
    func lastAttempt() throws -> Date?
    func recordAttempt(_ date: Date) throws
    func lastSuccess() throws -> Date?
    func recordSuccess(_ date: Date) throws
}
extension CatalogCache {
    func current() throws -> CatalogSnapshot? { try snapshots().first }
}
extension CatalogSnapshot {
    func validated(digest: (Data) -> String) throws -> RouteCatalog {
        guard digest(data) == sha256 else { throw CatalogSyncError.integrity }
        try CatalogPublic.validatePayload(data)
        let decoded = try JSONDecoder().decode(PublishedCatalog.self, from: data)
        guard decoded.version == version else { throw CatalogSyncError.integrity }
        return try decoded.catalog()
    }
}
protocol CatalogTransport: Sendable { func fetch(_ url: URL, limit: Int) async throws -> Data }
enum CatalogSyncError: Error { case format, integrity, address, response, tooLarge, storage }

struct CatalogSynchronizer: Sendable {
    let transport: any CatalogTransport
    let cache: any CatalogCache
    let digest: @Sendable (Data) -> String
    let allowLoopbackHTTP: Bool
    var mediaCache: (any CatalogMediaCache)? = nil
    static let maximumBytes = 16 * 1024 * 1024

    func update(from endpoint: URL, force: Bool, now: Date = Date()) async throws -> RouteCatalog? {
        try Self.checkAddress(endpoint, allowLoopbackHTTP: allowLoopbackHTTP)
        if !force {
            if let success = try cache.lastSuccess(), (0..<86_400).contains(now.timeIntervalSince(success)) { return nil }
            if let attempt = try cache.lastAttempt(), (0..<60).contains(now.timeIntervalSince(attempt)) { return nil }
        }
        try cache.recordAttempt(now)
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: true) else { throw CatalogSyncError.address }
        let knownVersions = try cache.snapshots().prefix(2).map(\.version).filter { UUID(uuidString: $0) != nil }
        if !knownVersions.isEmpty {
            components.queryItems = (components.queryItems ?? []) + knownVersions.map { URLQueryItem(name: "cached", value: $0) }
        }
        guard let manifestURL = components.url else { throw CatalogSyncError.address }
        let bytes = try await transport.fetch(manifestURL, limit: 64 * 1024)
        guard bytes.count <= 64 * 1024 else { throw CatalogSyncError.tooLarge }
        let manifest = try JSONDecoder().decode(CatalogManifest.self, from: bytes)
        guard manifest.schemaVersion == 2, !manifest.version.isEmpty, manifest.bytes > 0,
              manifest.bytes <= Self.maximumBytes, manifest.sha256.count == 64,
              manifest.sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { throw CatalogSyncError.format }
        let withdrawn = Set(manifest.withdrawnVersions ?? []).intersection(knownVersions)
        guard !withdrawn.contains(manifest.version) else { throw CatalogSyncError.format }
        if !withdrawn.isEmpty { try cache.remove(versions: withdrawn) }
        guard let downloadURL = URL(string: manifest.downloadURL.absoluteString, relativeTo: endpoint)?.absoluteURL else { throw CatalogSyncError.address }
        try Self.checkAddress(downloadURL, allowLoopbackHTTP: allowLoopbackHTTP)
        guard endpoint.scheme == downloadURL.scheme, endpoint.host == downloadURL.host,
              endpoint.port == downloadURL.port else { throw CatalogSyncError.address }
        let snapshot: CatalogSnapshot
        let catalog: RouteCatalog
        let replacing: Bool
        if let current = try cache.current(), current.version == manifest.version,
           current.sha256 == manifest.sha256, current.data.count == manifest.bytes,
           let saved = try? current.validated(digest: digest) {
            snapshot = current
            catalog = saved
            replacing = false
        } else {
            let payload = try await transport.fetch(downloadURL, limit: manifest.bytes)
            guard payload.count == manifest.bytes else { throw CatalogSyncError.integrity }
            snapshot = CatalogSnapshot(version: manifest.version, sha256: manifest.sha256, data: payload)
            catalog = try snapshot.validated(digest: digest)
            replacing = true
        }
        let assets = manifest.assets ?? []
        let referenced = Set(catalog.features.flatMap { $0.media ?? [] })
        guard Set(assets.map(\.id)).count == assets.count, referenced == Set(assets.map(\.id)) else { throw CatalogSyncError.format }
        if !assets.isEmpty {
            guard let mediaCache else { throw CatalogSyncError.storage }
            var total = snapshot.data.count
            for asset in assets {
                guard asset.isValid else { throw CatalogSyncError.format }
                total += asset.bytes
                guard total <= 32 * 1024 * 1024 else { throw CatalogSyncError.tooLarge }
                if try mediaCache.contains(asset, digest: digest) { continue }
                guard let address = URL(string: asset.downloadURL.relativeString, relativeTo: endpoint)?.absoluteURL else { throw CatalogSyncError.address }
                try Self.checkAddress(address, allowLoopbackHTTP: allowLoopbackHTTP)
                guard address.scheme == endpoint.scheme, address.host == endpoint.host, address.port == endpoint.port else { throw CatalogSyncError.address }
                let data = try await transport.fetch(address, limit: asset.bytes)
                try mediaCache.store(data, asset: asset, digest: digest)
            }
        }
        if replacing { try cache.replace(snapshot) }
        try cache.recordSuccess(now)
        return catalog
    }

    static func checkAddress(_ url: URL, allowLoopbackHTTP: Bool) throws {
        guard url.user == nil, url.password == nil, url.fragment == nil, url.host != nil else { throw CatalogSyncError.address }
        if url.scheme == "https" { return }
        guard allowLoopbackHTTP, url.scheme == "http", ["localhost","127.0.0.1","[::1]","::1"].contains(url.host!) else { throw CatalogSyncError.address }
    }
}

struct NetworkCatalogTransport: CatalogTransport {
    func fetch(_ url: URL, limit: Int) async throws -> Data { try await CatalogDownload.fetch(url, limit: limit) }
}
private final class CatalogDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<Data, Error>?
    private var payload = Data()
    private let limit: Int
    private var failure: Error?
    private init(limit: Int) { self.limit = limit }
    static func fetch(_ url: URL, limit: Int) async throws -> Data {
        let download = CatalogDownload(limit: limit)
        return try await withCheckedThrowingContinuation { continuation in
            download.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 60
            config.httpCookieStorage = nil; config.urlCache = nil; config.httpShouldSetCookies = false
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: download, delegateQueue: queue)
            var request = URLRequest(url: url); request.setValue("application/json, image/jpeg", forHTTPHeaderField: "Accept")
            session.dataTask(with: request).resume()
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        failure = CatalogSyncError.address; completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.expectedContentLength <= Int64(limit),
              ["application/json", "image/jpeg"].contains((response.mimeType ?? "").lowercased()) else {
            failure = CatalogSyncError.response; completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard payload.count + data.count <= limit else { failure = CatalogSyncError.tooLarge; dataTask.cancel(); return }
        payload.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = continuation; self.continuation = nil
        if let error = failure ?? error { continuation?.resume(throwing: error) }
        else { continuation?.resume(returning: payload) }
        session.invalidateAndCancel()
    }
}
