import AppIntents
import Combine
import Foundation
import Network
import SwiftUI

/// Lugares guardados con un toque: Casa y Trabajo.
enum SavedPlaceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case home, work
    var id: String { rawValue }
    var title: String { self == .home ? "Casa" : "Trabajo" }
    var symbol: String { self == .home ? "house.fill" : "briefcase.fill" }
}

struct SavedPlace: Codable, Equatable, Sendable {
    var name: String
    var latitude: Double
    var longitude: Double
    var point: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }
}

enum SavedPlaces {
    static let key = "saved-places"

    static func decode(_ data: Data) -> [SavedPlaceKind: SavedPlace] {
        guard let raw = try? JSONDecoder().decode([String: SavedPlace].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in SavedPlaceKind(rawValue: key).map { ($0, value) } })
    }

    static func setting(_ place: SavedPlace?, for kind: SavedPlaceKind, in data: Data) -> Data {
        var raw = (try? JSONDecoder().decode([String: SavedPlace].self, from: data)) ?? [:]
        raw[kind.rawValue] = place
        return (try? JSONEncoder().encode(raw)) ?? data
    }
}

/// Pedidos que llegan a Inicio desde otras pantallas, el widget, Siri o un enlace.
@MainActor final class TripRequests: ObservableObject {
    static let shared = TripRequests()
    /// «Ir con esta ruta» desde la ficha de una ruta.
    @Published var route: (id: String, name: String)?
    /// «Cómo llego a casa / al trabajo» desde Siri, el widget o un enlace.
    @Published var place: SavedPlaceKind?
    /// Abrir la búsqueda de destino.
    @Published var search = false

    /// Enlaces `busbus://ir/casa`, `busbus://ir/trabajo` y `busbus://buscar`.
    func handle(_ url: URL) -> Bool {
        guard url.scheme == "busbus" else { return false }
        switch (url.host, url.lastPathComponent) {
        case ("ir", "casa"): place = .home
        case ("ir", "trabajo"): place = .work
        case ("buscar", _): search = true
        default: return false
        }
        return true
    }
}

/// Estado de la conexión para avisar sin conexión antes de que falle una búsqueda.
@MainActor final class NetworkStatus: ObservableObject {
    static let shared = NetworkStatus()
    @Published private(set) var online = true
    private let monitor = NWPathMonitor()

    private init() {
        // @Sendable explícito: con Swift 6 el cierre heredaría el actor principal y la cola del monitor lo detendría.
        monitor.pathUpdateHandler = { @Sendable path in
            let online = path.status == .satisfied
            Task { @MainActor in NetworkStatus.shared.online = online }
        }
        monitor.start(queue: DispatchQueue(label: "network-status"))
    }
}

// MARK: Siri y atajos

struct GoHomeIntent: AppIntent {
    static let title: LocalizedStringResource = "Cómo llego a casa"
    static let description = IntentDescription("Abre BusBus con el viaje a tu casa.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        TripRequests.shared.place = .home
        return .result()
    }
}

struct GoWorkIntent: AppIntent {
    static let title: LocalizedStringResource = "Cómo llego al trabajo"
    static let description = IntentDescription("Abre BusBus con el viaje a tu trabajo.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        TripRequests.shared.place = .work
        return .result()
    }
}

struct BusBusShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GoHomeIntent(), phrases: ["Cómo llego a casa con \(.applicationName)",
                                                      "Ir a casa con \(.applicationName)"],
                    shortTitle: "Ir a casa", systemImageName: "house.fill")
        AppShortcut(intent: GoWorkIntent(), phrases: ["Cómo llego al trabajo con \(.applicationName)",
                                                      "Ir al trabajo con \(.applicationName)"],
                    shortTitle: "Ir al trabajo", systemImageName: "briefcase.fill")
    }
}

// MARK: Bienvenida

/// Primera apertura: explica para qué se piden los permisos antes de los diálogos del sistema.
struct WelcomeView: View {
    var onContinue: () -> Void

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppDesign.primaryInk)
                .frame(width: 44, height: 44)
                .background(AppDesign.selectionFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(AppDesign.subtitle)
                Text(detail).font(AppDesign.body).foregroundStyle(AppDesign.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    AppBrandTitle(height: 30, color: AppDesign.primaryInk)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 36)
                    Text("Calafias y rutas de Tijuana, paso a paso.")
                        .font(AppDesign.type(24, relativeTo: .title, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                    row("location.fill", "Tu ubicación", "Para calcular el viaje desde donde estás y guiarte a la parada.")
                    row("lock.iphone", "Durante el viaje",
                        "Te avisamos antes de tu parada aunque bloquees el teléfono. Solo mientras viajas.")
                    row("bell.badge.fill", "Avisos", "«Se acerca tu parada» y «Tu parada es la siguiente».")
                    row("hand.raised.fill", "Privado", "Tus lugares, viajes y lo que la app aprende se quedan en tu teléfono. Para buscar lugares y caminos se consulta Apple Maps.")
                }
                .padding(.horizontal, 24)
            }
            Button(action: onContinue) {
                Text("Continuar").frame(maxWidth: .infinity)
            }
            .buttonStyle(AppActionStyle(verticalInset: 12))
            .padding(24)
            .accessibilityIdentifier("welcome-continue")
        }
        .interactiveDismissDisabled()
    }
}
