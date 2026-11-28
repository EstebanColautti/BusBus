import SwiftUI
import ImageIO

/// Foto del transporte. Antes se leía y decodificaba el JPEG completo en el hilo principal en cada redibujo de la
/// ficha; ahora se decodifica una vez en segundo plano, reducida al tamaño en pantalla, y queda en memoria.
struct CatalogPhoto: View {
    let id: String
    @ObservedObject private var repository = CatalogRepository.shared
    @State private var image: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        let url = repository.imageURL(for: id)
        Group {
            if let image, loadedURL == url {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                    .accessibilityLabel("Fotografía del transporte")
                    .accessibilityIdentifier("catalog-photo")
            } else if url != nil && loadedURL != url {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Label("Fotografía no disponible", systemImage: "photo")
            }
        }
        .task(id: url) {
            guard let url else { image = nil; loadedURL = nil; return }
            let decoded = await CatalogPhotoMemory.shared.image(at: url)
            guard !Task.isCancelled else { return }
            image = decoded
            loadedURL = url
        }
    }
}

/// Fotos ya decodificadas (NSCache las libera solo si falta memoria).
final class CatalogPhotoMemory: @unchecked Sendable {
    static let shared = CatalogPhotoMemory()
    private let cache = NSCache<NSURL, UIImage>()

    init() { cache.countLimit = 24 }

    /// Lado mayor en píxeles: el ancho de un iPhone grande a 3x, de sobra para 240 pt de alto.
    func image(at url: URL, maxPixels: Int = 1400) async -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: image)
        }.value
        if let decoded { cache.setObject(decoded, forKey: url as NSURL) }
        return decoded
    }
}
