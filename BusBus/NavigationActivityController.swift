// `Activity` aún no se declara `Sendable`; ActivityKit permite actualizarla desde cualquier hilo.
@preconcurrency import ActivityKit
import Foundation

/// Mantiene una sola actividad en vivo por viaje: se crea al empezar, cambia con cada etapa y termina al llegar.
@MainActor final class NavigationActivityController {
    private static var cleaned = false
    static func clearPreviousSession() async {
        guard !cleaned else { return }
        cleaned = true
        for activity in Activity<NavigationAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    private var activity: Activity<NavigationAttributes>?
    private var lastState: NavigationAttributes.ContentState?
    private var lastUpdate = Date.distantPast
    private var lastLocationCurrent: Bool?
    private var pending: Task<Void, Never>?

    /// Publica el estado; ignora repeticiones y limita las actualizaciones de solo distancia a una cada 30 s.
    func show(destination: String, state: NavigationAttributes.ContentState, locationCurrent: Bool = true) {
        var state = state
        state.meters = max(0, state.meters / 10 * 10)
        let now = Date()
        let onlyDistance = lastState.map { previous in
            var other = previous
            other.meters = state.meters
            other.arrival = state.arrival
            return other == state
        } ?? false
        guard state != lastState || locationCurrent != lastLocationCurrent else { return }
        if onlyDistance, locationCurrent == lastLocationCurrent, now.timeIntervalSince(lastUpdate) < 30 { return }
        lastState = state
        lastLocationCurrent = locationCurrent
        lastUpdate = now
        // Con seguimiento activo, si deja de llegar la ubicación el sistema marca la actividad como desactualizada.
        let stale = state.kind == .ride ? now.addingTimeInterval(locationCurrent ? 90 : 0) : nil
        let content = ActivityContent(state: state, staleDate: stale, relevanceScore: 100)
        if let activity {
            pending?.cancel()
            pending = Task {
                guard !Task.isCancelled else { return }
                await activity.update(content)
            }
        } else if Self.enabled {
            activity = try? Activity.request(attributes: NavigationAttributes(destination: destination), content: content, pushType: nil)
        }
    }

    /// Compatibilidad con la guía a pie: una indicación y la distancia del paso.
    func update(destination: String, instruction: String, meters: Int, status: String, locationCurrent: Bool) {
        show(destination: destination, state: .init(kind: .walk, title: instruction, detail: status, stage: 0, stages: 0,
                                                     arrival: nil, meters: meters), locationCurrent: locationCurrent)
    }

    /// Termina la actividad. Con `final`, deja el resumen visible unos minutos en la pantalla bloqueada.
    func end(message: String, final: NavigationAttributes.ContentState? = nil) {
        pending?.cancel(); pending = nil
        guard let activity else { return }
        self.activity = nil; lastState = nil; lastLocationCurrent = nil
        Task {
            let state = final ?? .init(kind: .paused, title: message, detail: "", stage: 0, stages: 0, arrival: nil, meters: 0)
            await activity.end(ActivityContent(state: state, staleDate: nil),
                               dismissalPolicy: final == nil ? .immediate : .after(Date().addingTimeInterval(240)))
        }
    }
}
