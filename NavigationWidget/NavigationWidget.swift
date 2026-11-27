import WidgetKit
import SwiftUI
import ActivityKit

/// Colores de BusBus (el widget no comparte el catálogo de diseño de la app).
private enum Brand {
    static let primary = Color(red: 0, green: 80 / 255, blue: 208 / 255)
    static let primaryLight = Color(red: 0.65, green: 0.81, blue: 1)
    static let accent = Color(red: 184 / 255, green: 170 / 255, blue: 1)
    static let walk = Color(red: 244 / 255, green: 162 / 255, blue: 62 / 255)
    static let ink = Color(red: 23 / 255, green: 25 / 255, blue: 30 / 255)
    static let background = Color(red: 18 / 255, green: 20 / 255, blue: 28 / 255)

    static func fill(_ kind: NavigationAttributes.ContentState.Kind) -> Color {
        switch kind {
        case .walk: walk
        case .wait, .ride: primary
        case .arrived: accent
        case .paused: Color(white: 0.45)
        }
    }

    static func glyph(_ kind: NavigationAttributes.ContentState.Kind) -> Color {
        kind == .walk || kind == .arrived ? ink : .white
    }
}

/// Icono de la etapa en un cuadro de color, igual que en el modo viaje de la app.
private struct StageTile: View {
    let state: NavigationAttributes.ContentState
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: state.symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(Brand.glyph(state.kind))
            .frame(width: size, height: size)
            .background(Brand.fill(state.kind), in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

/// Tira de etapas: lila las hechas, el color de su tipo la actual, gris las pendientes.
private struct StageStrip: View {
    let state: NavigationAttributes.ContentState

    var body: some View {
        if state.stages > 1 {
            HStack(spacing: 3) {
                ForEach(0..<state.stages, id: \.self) { index in
                    Capsule()
                        .fill(index < state.stage || state.kind == .arrived ? Brand.accent
                              : index == state.stage ? Brand.fill(state.kind) : Color.white.opacity(0.18))
                        .frame(height: 4)
                }
            }
        }
    }
}

/// Hora de llegada con su rótulo; si no hay estimación, la distancia de la etapa.
private struct ArrivalFigure: View {
    let state: NavigationAttributes.ContentState

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if let arrival = state.arrival, state.kind != .arrived {
                Text(arrival, style: .time).font(.title3.weight(.semibold)).monospacedDigit()
                Text("llegada").font(.caption2).foregroundStyle(.white.opacity(0.65))
            } else if state.meters > 0 {
                Text(distance(state.meters)).font(.title3.weight(.semibold)).monospacedDigit()
            }
        }
    }
}

private func distance(_ meters: Int) -> String {
    meters < 1000 ? "\(meters) m" : String(format: "%.1f km", Double(meters) / 1000).replacingOccurrences(of: ".", with: ",")
}

private struct LockScreenView: View {
    let context: ActivityViewContext<NavigationAttributes>

    var body: some View {
        let state = context.state
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                StageTile(state: state)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.headline).lineLimit(2)
                    Text(context.isStale ? "Abre BusBus para actualizar" : state.detail)
                        .font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 8)
                ArrivalFigure(state: state)
            }
            StageStrip(state: state)
            HStack(spacing: 4) {
                Image(systemName: "mappin.circle.fill").foregroundStyle(Brand.accent)
                Text(context.attributes.destination).lineLimit(1)
                Spacer(minLength: 4)
                if state.meters > 0, state.arrival != nil, state.kind != .arrived {
                    Text(distance(state.meters)).monospacedDigit()
                }
            }
            .font(.caption).foregroundStyle(.white.opacity(0.7))
        }
        .foregroundStyle(.white)
        .padding(16)
        .privacySensitive()
        .activityBackgroundTint(Brand.background.opacity(0.92))
        .activitySystemActionForegroundColor(.white)
    }
}

@main struct NavigationWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NavigationAttributes.self) { context in
            LockScreenView(context: context)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StageTile(state: state, size: 40).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ArrivalFigure(state: state).foregroundStyle(.white).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.title).font(.headline).lineLimit(1)
                        Text(context.isStale ? "Abre BusBus para actualizar" : state.detail)
                            .font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .privacySensitive()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    StageStrip(state: state).padding(.horizontal, 4).padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: state.symbol).foregroundStyle(Brand.fill(state.kind) == Brand.primary ? Brand.primaryLight : Brand.fill(state.kind))
            } compactTrailing: {
                if let arrival = state.arrival, state.kind != .arrived {
                    Text(arrival, style: .time).monospacedDigit().foregroundStyle(Brand.accent)
                } else if state.meters > 0 {
                    Text(distance(state.meters)).monospacedDigit()
                } else {
                    Image(systemName: "checkmark").foregroundStyle(Brand.accent)
                }
            } minimal: {
                Image(systemName: state.symbol).foregroundStyle(Brand.accent)
            }
            .keylineTint(Brand.accent)
        }
    }
}
