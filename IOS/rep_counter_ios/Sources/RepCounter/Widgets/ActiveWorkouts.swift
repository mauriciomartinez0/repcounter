// The workouts in progress on screen: the switcher at the top of a workout
// when there are several, and the pill that leads back to them from
// anywhere else (see WorkoutCenter).

import SwiftUI

/// Accent dot for a workout waiting for the trainer (its rest ended).
private struct AttentionDot: View {
    @Environment(\.colors) private var c

    var body: some View {
        Circle()
            .fill(c.dot)
            .overlay(Circle().strokeBorder(c.dotRing ?? .clear, lineWidth: 1.5))
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}

// MARK: - Switcher

/// One chip per workout in progress, the one on screen highlighted, and "+"
/// to start another. Tapping a chip shows that workout in place of this one.
struct WorkoutSwitcher: View {
    /// The workout on screen.
    let current: UUID
    @Environment(WorkoutCenter.self) private var center
    @Environment(TrainerController.self) private var trainer

    var body: some View {
        ChipRow {
            ForEach(center.workouts) { workout in
                WorkoutChip(workout: workout, selected: workout.id == current) {
                    guard workout.id != current else { return }
                    tick()
                    // Its screen takes the sensor when it appears.
                    Router.shared.switchToWorkout(workout.spec)
                }
            }
            RoundButton(.plus, label: "Entrenar a otra persona", action: addAnother)
        }
        .padding(.vertical, 4)
    }

    /// Who else trains: the user or a client without a workout in progress.
    /// Then the usual way: their routines, or a free workout. This one goes
    /// on in the background meanwhile, as it was, until another one starts.
    private func addAnother() {
        // A client who claimed their data is busy under the new id too
        // (see WorkoutCenter.workout(for:)).
        let clients = (trainer.clients ?? []).map(\.ref)
            .filter { center.workout(for: $0) == nil && !trainer.isGone($0) && !trainer.isMoving($0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let meFree = center.workout(for: nil) == nil
        Task {
            let choice: WhoChoice? = await OverlayCenter.shared.sheet { finish in
                AnyView(WhoSheet(meFree: meFree, clients: clients, finish: finish))
            }
            let router = Router.shared
            switch choice {
            case .me:
                router.popToFirst()
                router.homeTab = .routines
            case .client(let client):
                router.path = [.clientDetail(client)]
            case nil:
                break
            }
        }
    }
}

private struct WorkoutChip: View {
    let workout: ActiveWorkout
    let selected: Bool
    let action: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        let ink = selected ? c.selectInk : c.ink
        Pressable(action: action) {
            HStack(spacing: 8) {
                if workout.needsAttention && !selected { AttentionDot() }
                VStack(alignment: .leading, spacing: 0) {
                    Text(workout.name)
                        .font(.text(15, .semibold))
                        .foregroundStyle(ink)
                    Text(workout.status)
                        .font(.text(12, .medium))
                        .monospacedDigit()
                        .foregroundStyle(selected ? c.selectInk : c.ink2)
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(selected ? c.select : c.fill, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? c.selectEdge ?? .clear : .clear, lineWidth: 1.5))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(workout.name), \(workout.status)")
        .accessibilityHint(selected ? "" : "Muestra este entrenamiento")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private enum WhoChoice {
    case me
    case client(ClientRef)
}

/// "¿Quién más entrena?": the user, or one of the clients.
private struct WhoSheet: View {
    let meFree: Bool
    let clients: [ClientRef]
    let finish: (WhoChoice?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("¿Quién más entrena?",
                       subtitle: "Los entrenamientos en curso siguen mientras eliges la rutina.")
            Spacer().frame(height: 16)
            HeightCap(height: 420) {
                ViewThatFits(in: .vertical) {
                    list
                    ScrollView { list }
                }
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            if meFree {
                ListRow("Tú", subtitle: "Tus rutinas", icon: .dumbbell, semibold: true, chevron: true,
                        action: { finish(.me) })
                    .container(inSheet: true, clipped: true)
            }
            if !clients.isEmpty {
                VStack(spacing: 0) {
                    ForEach(clients, id: \.id) { client in
                        if client.id != clients.first?.id { RowDivider(inset: 52) }
                        ListRow(client.name, icon: .people, semibold: true, chevron: true,
                                action: { finish(.client(client)) })
                    }
                }
                .container(inSheet: true, clipped: true)
            }
            if !meFree && clients.isEmpty {
                NoteBox("Todas las personas ya tienen un entrenamiento en curso.")
            }
        }
    }
}

// MARK: - Back to the workouts

/// "Entrenando: Ana", or "2 entrenamientos en curso", away from the workout
/// screens. Tapping it goes back to the workout that has the sensor. A dot
/// and "Listo" when one in the background finished its rest.
struct ActiveWorkoutsPill: View {
    @Environment(WorkoutCenter.self) private var center
    @Environment(\.colors) private var c

    var body: some View {
        let all = center.workouts
        if let target = center.focused ?? center.next {
            let waiting = all.filter(\.needsAttention)
            Pressable(action: { tick(); showWorkout(target.spec) }) {
                HStack(spacing: 8) {
                    if !waiting.isEmpty { AttentionDot() }
                    Text(title(all))
                        .font(.text(15, .semibold))
                        .lineLimit(1)
                    if !waiting.isEmpty {
                        Text(waiting.count == 1 ? "· Listo" : "· \(waiting.count) listos")
                            .font(.text(15, .medium))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    AppIcon(.forward, size: 16, color: c.btnInk)
                }
                .foregroundStyle(c.btnInk)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .background(c.btnBg, in: Capsule())
                .frame(height: 44)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title(all) + (waiting.isEmpty ? "" : ", \(waiting.count) "
                + plural(waiting.count, "listo", "listos")))
            .accessibilityHint("Vuelve al entrenamiento")
            .accessibilityAddTraits(.isButton)
        }
    }

    private func title(_ all: [ActiveWorkout]) -> String {
        guard all.count == 1, let only = all.first else { return "\(all.count) entrenamientos en curso" }
        return only.client.map { "Entrenando: \($0.name)" } ?? "Entrenamiento en curso"
    }
}
