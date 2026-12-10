import SwiftUI

/// A session inside a ListCard.
struct SessionRow: View {
    let session: WorkoutSession
    @Environment(GymRepository.self) private var repo
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: { Router.shared.push(.summary(session, justFinished: false, client: repo.client)) },
                  label: "\(session.title), \(formatDay(session.startedAt)), "
                      + "\(wholeMinutes(session.duration)) minutos, \(formatNumber(session.volumeKg)) kg. "
                      + "Abrir para ver y editar.") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title)
                        .font(.text(17, .semibold))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                    Text("\(formatDay(session.startedAt)) · \(wholeMinutes(session.duration)) min")
                        .font(.text(13))
                        .foregroundStyle(c.ink2)
                        .lineLimit(1)
                    if let recorder = recorderLabel(session, in: repo) {
                        Text(recorder)
                            .font(.text(12, .medium))
                            .foregroundStyle(c.ink3)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(formatNumber(session.volumeKg)) kg")
                    .font(.text(17))
                    .monospacedDigit()
                    .foregroundStyle(c.ink2)
                    .lineLimit(1)
                    .fixedSize()
                AppIcon(.forward, size: 16, color: c.ink3, strokeWidth: 3)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 72)
        }
    }
}

/// Sessions in one card, with a divider between rows.
private struct SessionCard: View {
    let sessions: [WorkoutSession]

    var body: some View {
        ListCard {
            ForEach(Array(sessions.enumerated()), id: \.element.id) { i, session in
                if i > 0 { RowDivider() }
                SessionRow(session: session)
            }
        }
    }
}

/// Sessions under one title: "Esta semana", then one group per month.
private struct SessionGroup: Identifiable {
    let title: String
    var sessions: [WorkoutSession]
    var id: String { "\(title) \(sessions[0].id)" }

    private static let months = ["Enero", "Febrero", "Marzo", "Abril", "Mayo", "Junio", "Julio",
                                 "Agosto", "Septiembre", "Octubre", "Noviembre", "Diciembre"]

    /// Keeps the order of `sessions` (newest first).
    static func group(_ sessions: [WorkoutSession], now: Date = Date()) -> [SessionGroup] {
        var calendar = Calendar.current
        calendar.firstWeekday = 2 // Monday, as in formatDay.
        let week = calendar.dateInterval(of: .weekOfYear, for: now)
        let thisYear = calendar.component(.year, from: now)
        var groups: [SessionGroup] = []
        for session in sessions {
            let date = session.startedAt
            let title: String
            if let week, date >= week.start, date < week.end {
                title = "Esta semana"
            } else {
                let month = months[calendar.component(.month, from: date) - 1]
                let year = calendar.component(.year, from: date)
                title = year == thisYear ? month : "\(month) \(year)"
            }
            if groups.last?.title == title {
                groups[groups.count - 1].sessions.append(session)
            } else {
                groups.append(SessionGroup(title: title, sessions: [session]))
            }
        }
        return groups
    }
}

/// Every session, newest first, and a way to add one the sensor missed.
struct HistoryTab: View {
    var body: some View {
        VStack(spacing: 0) {
            TabHeader(title: "Historial")
            ScrollView {
                HistoryContent()
                    .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
            }
            .contentMargins(.bottom, kTabBarInset, for: .scrollContent)
        }
    }
}

/// What Historial lists, without header or scroll: also a client's history
/// for a trainer.
struct HistoryContent: View {
    @Environment(GymRepository.self) private var repo

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if repo.sessions.isEmpty {
                NoteBox(repo.client == nil
                    ? "Aquí aparecerán tus sesiones cuando termines la primera."
                    : "Todavía no hay sesiones.")
                    .padding(.bottom, 16)
            }
            // For a workout the sensor did not record.
            ListCard {
                ListRow("Agregar sesión sin sensor", icon: .plus, chevron: true,
                        action: { Router.shared.push(.manualSession(client: repo.client)) })
            }
            ForEach(SessionGroup.group(repo.sessions)) { group in
                SectionTitle(group.title)
                    .padding(.top, 24)
                    .padding(.bottom, 8)
                SessionCard(sessions: group.sessions)
            }
        }
    }
}

/// Who recorded a session, when it was not the one looking: the user's
/// trainer, or the trainer for a client.
@MainActor
func recorderLabel(_ session: WorkoutSession, in repo: GymRepository) -> String? {
    guard let by = session.recordedBy else { return nil }
    if repo.client == nil { return "Registrado por tu entrenador" }
    return by == repo.userId ? "Registrado por ti" : nil
}

/// Tab "Progreso": each routine's progress, then the weight of each
/// exercise with its small chart.
struct ProgressTab: View {
    var body: some View {
        VStack(spacing: 0) {
            TabHeader(title: "Progreso")
            ScrollView {
                ProgressContent()
                    .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
            }
            .contentMargins(.bottom, kTabBarInset, for: .scrollContent)
        }
    }
}

/// What Progreso shows, without header or scroll: also a client's progress
/// for a trainer.
struct ProgressContent: View {
    @Environment(GymRepository.self) private var repo

    var body: some View {
        let routines = repo.trainedRoutines()
        let withWeight = repo.exercisesWithWeight()
        let weights = sessionWeights(repo.sessions.reversed())
        VStack(alignment: .leading, spacing: 0) {
            if routines.isEmpty && withWeight.isEmpty {
                NoteBox(repo.client == nil
                    ? "Aquí verás tu progreso cuando termines tu primera sesión."
                    : "Aquí se verá el progreso cuando haya sesiones.")
            }
            if !routines.isEmpty {
                SectionTitle("Por rutina").padding(.bottom, 8)
                ListCard {
                    ForEach(Array(routines.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { RowDivider() }
                        ListRow(r.name, chevron: true, action: {
                            Router.shared.push(.routineProgress(r.id, client: repo.client))
                        })
                    }
                }
                .padding(.bottom, 28)
            }
            if !withWeight.isEmpty {
                SectionTitle("Peso por ejercicio").padding(.bottom, 8)
                ListCard {
                    ForEach(Array(withWeight.enumerated()), id: \.element.id) { i, e in
                        if i > 0 { RowDivider() }
                        WeightRow(exercise: e, weights: weights[e.id] ?? [])
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The heaviest weight per session of every exercise, in the order of
/// `sessions`, in one pass.
@MainActor
private func sessionWeights(_ sessions: [WorkoutSession]) -> [String: [Double]] {
    var result: [String: [Double]] = [:]
    for session in sessions {
        for (id, sets) in Dictionary(grouping: session.sets, by: \.exerciseId) {
            if let kg = ProgressMetric.weight.valueOf(sets) { result[id, default: []].append(kg) }
        }
    }
    return result
}

/// One exercise in "Peso por ejercicio": its heaviest weight last session,
/// the change from the session before, and a small chart of the last twelve.
private struct WeightRow: View {
    let exercise: Exercise
    /// Oldest first.
    let weights: [Double]
    @Environment(GymRepository.self) private var repo
    @Environment(\.colors) private var c

    var body: some View {
        let recent = Array(weights.suffix(12))
        let latest = recent.last ?? 0
        let change = recent.count > 1 ? latest - recent[recent.count - 2] : nil
        let changeText = change.map { $0 == 0 ? "Igual que la sesión anterior" : formatSigned($0, decimals: 2) + " kg" }
            ?? "Primera sesión"

        return Pressable(action: { Router.shared.push(.progress(exercise, client: repo.client)) },
                         label: "\(exercise.name), \(formatKg(latest)) kg. \(changeText). Abrir su progreso.") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(exercise.name)
                        .font(.text(17))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                    Text(changeText)
                        .font(.text(13))
                        .foregroundStyle(c.ink2)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if recent.count > 1 {
                    Sparkline(values: recent)
                        .frame(width: 60, height: 32)
                }
                Text("\(formatKg(latest)) kg")
                    .font(.text(17, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .fixedSize()
                AppIcon(.forward, size: 16, color: c.ink3, strokeWidth: 3)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 72)
        }
    }
}

/// One metric over time: the latest value, the period, the chart and the
/// three figures under it. Shared by an exercise and a routine.
private struct PeriodPanel: View {
    let points: [ChartPoint]
    let unit: String
    let caption: String
    var bestLabel = "Mejor marca"
    let format: (Double) -> String
    var step = false
    @Binding var range: ProgressRange
    @Environment(\.colors) private var c

    private func tile(_ label: String, _ value: String?, _ footnote: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.text(13, .medium))
                .foregroundStyle(c.ink2)
                .minimumScaleFactor(0.8)
            Text(value ?? "—")
                .font(.number(32))
                .foregroundStyle(c.ink)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            // A blank keeps the three tiles aligned when there is no date.
            Text(footnote.isEmpty ? " " : footnote)
                .font(.text(12, .medium))
                .foregroundStyle(c.ink3)
                .minimumScaleFactor(0.8)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .card(12, tile: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.map { "\(label): \($0) \(unit), \(footnote)" } ?? "\(label): sin datos")
    }

    var body: some View {
        let latest = points.last
        let best = points.reduce(nil as ChartPoint?) { a, b in a == nil || b.value >= a!.value ? b : a }
        let average = points.isEmpty ? nil : points.map(\.value).reduce(0, +) / Double(points.count)
        let change = points.count < 2 ? nil : points.last!.value - points.first!.value

        VStack(alignment: .leading, spacing: 0) {
            NumberWithUnit(value: latest.map { format($0.value) } ?? "—",
                           unit: latest == nil ? nil : unit, size: 72, unitSize: 17)
                .minimumScaleFactor(0.6)
            Text(latest.map { "\(caption) · última sesión, \(formatShortDate($0.date))" }
                ?? "\(caption) · sin datos en este periodo")
                .font(.text(13))
                .foregroundStyle(c.ink2)
                .fixedSize(horizontal: false, vertical: true)
            TabSwitch(tabs: ProgressRange.allCases, selected: range, label: \.label) { range = $0 }
                .padding(.top, 12)
            LineChart(points: points, format: format, step: step)
                .card()
                .padding(.top, 16)
            HStack(spacing: 8) {
                tile(bestLabel, best.map { format($0.value) }, best.map { formatShortDate($0.date) } ?? "")
                tile("Promedio", average.map(format), "por sesión")
                tile("Cambio", change.map { ($0 > 0 ? "+" : "") + format($0) },
                     range == .all ? "desde el inicio" : "en \(range.label)")
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)
        }
    }
}

/// One way of reading a session's sets of an exercise.
enum ProgressMetric: CaseIterable {
    case weight, reps, volume, oneRepMax, velocity, range

    var label: String {
        switch self {
        case .weight: "Peso"
        case .reps: "Repeticiones"
        case .volume: "Volumen"
        case .oneRepMax: "1RM estimado"
        case .velocity: "Velocidad"
        case .range: "Rango"
        }
    }

    var unit: String {
        switch self {
        case .weight, .volume, .oneRepMax: "kg"
        case .reps: "reps"
        case .velocity: "m/s"
        case .range: "°"
        }
    }

    var caption: String {
        switch self {
        case .weight: "Peso máximo por sesión"
        case .reps: "Repeticiones totales por sesión"
        case .volume: "Volumen por sesión"
        case .oneRepMax: "1RM estimado por sesión"
        case .velocity: "Velocidad media por sesión"
        case .range: "Rango de movimiento máximo por sesión"
        }
    }

    var step: Bool { self == .weight }

    func valueOf(_ sets: [SetRecord]) -> Double? {
        switch self {
        case .weight:
            return sets.compactMap(\.weightKg).max()
        case .reps:
            return Double(sets.reduce(0) { $0 + $1.reps })
        case .volume:
            let v = sets.reduce(0) { $0 + $1.volumeKg }
            return v == 0 ? nil : v
        case .oneRepMax:
            // Epley: weight × (1 + reps / 30).
            return sets.compactMap { s in s.weightKg.map { $0 * (1 + Double(s.reps) / 30) } }.max()
        case .velocity:
            let v = sets.compactMap(\.meanVelocity)
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        case .range:
            return sets.compactMap(\.rangeDegrees).max()
        }
    }

    func format(_ v: Double) -> String {
        switch self {
        case .velocity: formatVelocity(v)
        case .weight: formatKg(v)
        case .oneRepMax: formatNumber(v, decimals: 1)
        default: formatNumber(v)
        }
    }
}

enum ProgressRange: CaseIterable {
    case weeks4, weeks12, all

    var label: String {
        switch self {
        case .weeks4: "4 semanas"
        case .weeks12: "12 semanas"
        case .all: "Todo"
        }
    }

    var days: Int? {
        switch self {
        case .weeks4: 28
        case .weeks12: 84
        case .all: nil
        }
    }
}

struct ProgressScreen: View {
    let exercise: Exercise
    @Environment(GymRepository.self) private var repo
    @State private var metric: ProgressMetric = .weight
    @State private var range: ProgressRange = .weeks12
    @State private var didSetup = false

    var body: some View {
        let now = Date()
        var points: [ChartPoint] = []
        for (session, sets) in repo.historyFor(exercise.id) {
            if let days = range.days, Int(now.timeIntervalSince(session.startedAt) / 86400) > days {
                continue
            }
            if let v = metric.valueOf(sets) { points.append(ChartPoint(date: session.startedAt, value: v)) }
        }

        return VStack(spacing: 0) {
            BackHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScreenTitle(exercise.name, subtitle: "Progreso", size: 28)
                    ChipRow {
                        ForEach(ProgressMetric.allCases, id: \.self) { m in
                            FillChip(label: m.label, selected: m == metric) { metric = m }
                        }
                    }
                    .padding(.horizontal, -kGutter)
                    .padding(.vertical, 12)
                    PeriodPanel(points: points, unit: metric.unit, caption: metric.caption,
                                format: metric.format, step: metric.step, range: $range)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 32, trailing: kGutter))
            }
        }
        .onAppear {
            guard !didSetup else { return }
            didSetup = true
            // Body-weight exercises have no load; start on something they have.
            let hasWeight = repo.historyFor(exercise.id).contains { ProgressMetric.weight.valueOf($0.1) != nil }
            if !hasWeight { metric = .reps }
        }
    }
}

/// One way of reading a whole session of a routine.
enum RoutineMetric: CaseIterable {
    case volume, reps, sets, duration, velocity

    var label: String {
        switch self {
        case .volume: "Volumen"
        case .reps: "Repeticiones"
        case .sets: "Series"
        case .duration: "Duración"
        case .velocity: "Velocidad"
        }
    }

    var unit: String {
        switch self {
        case .volume: "kg"
        case .reps: "reps"
        case .sets: "series"
        case .duration: "min"
        case .velocity: "m/s"
        }
    }

    var caption: String {
        switch self {
        case .volume: "Volumen total por sesión"
        case .reps: "Repeticiones totales por sesión"
        case .sets: "Series por sesión"
        case .duration: "Duración por sesión"
        case .velocity: "Velocidad media por sesión"
        }
    }

    /// The best mark is the largest value; for duration that is just the
    /// longest session, not a better one.
    var bestLabel: String { self == .duration ? "Más larga" : "Mejor marca" }

    func valueOf(_ session: WorkoutSession) -> Double? {
        switch self {
        case .volume:
            let v = session.volumeKg
            return v == 0 ? nil : v
        case .reps:
            return Double(session.sets.reduce(0) { $0 + $1.reps })
        case .sets:
            return Double(session.sets.count)
        case .duration:
            return (session.duration / 60).rounded()
        case .velocity:
            let v = session.sets.compactMap(\.meanVelocity)
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
    }

    func format(_ v: Double) -> String {
        self == .velocity ? formatVelocity(v) : formatNumber(v)
    }
}

/// How a routine's sessions add up over time: one chart per metric, the best
/// mark, the average and the change, then its exercises and sessions.
struct RoutineProgressScreen: View {
    let routineId: String
    @Environment(GymRepository.self) private var repo
    @State private var metric: RoutineMetric = .volume
    @State private var range: ProgressRange = .weeks12
    @State private var didSetup = false

    var body: some View {
        let all = repo.sessionsOf(routine: routineId)
        let name = repo.routine(routineId)?.name ?? all.last?.title ?? "Rutina"
        let now = Date()
        var points: [ChartPoint] = []
        for session in all {
            if let days = range.days, Int(now.timeIntervalSince(session.startedAt) / 86400) > days {
                continue
            }
            if let v = metric.valueOf(session) { points.append(ChartPoint(date: session.startedAt, value: v)) }
        }

        return VStack(spacing: 0) {
            BackHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScreenTitle(name, subtitle: "Progreso · \(all.count) \(plural(all.count, "sesión", "sesiones"))", size: 28)
                    if all.isEmpty {
                        NoteBox("Aquí verás tu progreso cuando termines esta rutina por primera vez.")
                            .padding(.top, 24)
                    } else {
                        ChipRow {
                            ForEach(RoutineMetric.allCases, id: \.self) { m in
                                FillChip(label: m.label, selected: m == metric) { metric = m }
                            }
                        }
                        .padding(.horizontal, -kGutter)
                        .padding(.vertical, 12)
                        PeriodPanel(points: points, unit: metric.unit, caption: metric.caption,
                                    bestLabel: metric.bestLabel, format: metric.format, range: $range)
                        RoutineLists(routineId: routineId)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 32, trailing: kGutter))
            }
        }
        .onAppear {
            guard !didSetup else { return }
            didSetup = true
            // Body-weight routines have no volume; start on something they have.
            if !all.contains(where: { RoutineMetric.volume.valueOf($0) != nil }) { metric = .reps }
        }
    }
}

/// Exercises and last sessions of a routine. Its own view, so picking a
/// metric or a period does not go over the sessions again.
private struct RoutineLists: View {
    private static let visibleSessions = 5
    let routineId: String
    @Environment(GymRepository.self) private var repo
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.colors) private var c

    var body: some View {
        let all = repo.sessionsOf(routine: routineId)
        let weights = sessionWeights(all)
        // Exercises done in these sessions, in the routine's order, then any
        // others (alternatives, exercises since removed from the routine).
        var exerciseIds = repo.routine(routineId)?.items.map(\.exerciseId) ?? []
        for session in all.reversed() {
            for id in session.exerciseIds where !exerciseIds.contains(id) { exerciseIds.append(id) }
        }
        let done = Set(all.flatMap(\.exerciseIds))
        let exercises = exerciseIds.filter(done.contains).compactMap(catalog.exercise)

        return VStack(alignment: .leading, spacing: 0) {
            if !exercises.isEmpty {
                SectionTitle("Por ejercicio")
                    .padding(.top, 24)
                    .padding(.bottom, 8)
                ListCard {
                    ForEach(Array(exercises.enumerated()), id: \.element.id) { i, e in
                        if i > 0 { RowDivider() }
                        ListRow(e.name, chevron: true,
                                action: { Router.shared.push(.progress(e, client: repo.client)) }) {
                            if let kg = weights[e.id]?.last {
                                Text("\(formatKg(kg)) kg")
                                    .font(.text(17))
                                    .monospacedDigit()
                                    .foregroundStyle(c.ink2)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                    }
                }
            }

            SectionTitle("Sesiones")
                .padding(.top, 24)
                .padding(.bottom, 8)
            SessionCard(sessions: Array(all.reversed().prefix(Self.visibleSessions)))
        }
    }
}
