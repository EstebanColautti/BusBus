import ActivityKit
import Foundation

/// Actividad en vivo de un viaje completo (o de una guía a pie): la comparten la app y el widget.
struct NavigationAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Kind: String, Codable, Hashable { case walk, wait, ride, arrived, paused }

        var kind: Kind
        /// Indicación principal, corta: «Sube en Av. Tepatitlán», «Gira a la derecha».
        var title: String
        /// Contexto en una línea: «R1 · Por subir», «Caminata · 350 m».
        var detail: String
        /// Etapa actual (desde 0) y total; 0 etapas oculta la barra de progreso.
        var stage: Int
        var stages: Int
        /// Hora estimada de llegada al destino final.
        var arrival: Date?
        /// Metros que faltan de la etapa actual.
        var meters: Int

        var symbol: String {
            switch kind {
            case .walk: "figure.walk"
            case .wait, .ride: "bus.fill"
            case .arrived: "checkmark"
            case .paused: "pause.fill"
            }
        }
    }
    var destination: String
}
