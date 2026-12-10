// "Biblioteca de rutinas": ready-made programs (Data/RoutineLibrary.swift)
// to copy into the user's routines, whole or one day at a time. A copy is an
// ordinary routine: editing it does not touch the library.

import SwiftUI

struct RoutineLibraryScreen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BackHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ScreenTitle("Biblioteca", subtitle: "Programas conocidos para copiar a tus rutinas. "
                        + "Después los puedes editar como quieras.")
                    ListCard {
                        ForEach(routineLibrary) { program in
                            if program.id != routineLibrary.first?.id { RowDivider() }
                            ListRow(program.name,
                                    subtitle: "\(program.level.rawValue) · \(program.daysPerWeek) · "
                                        + "\(program.days.count) \(plural(program.days.count, "rutina", "rutinas"))",
                                    semibold: true, chevron: true,
                                    action: { Router.shared.push(.libraryProgram(program.id)) })
                        }
                    }
                }
                .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 32, trailing: kGutter))
            }
        }
    }
}

struct LibraryProgramScreen: View {
    let programId: String
    @Environment(GymRepository.self) private var repo
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.colors) private var c

    private var program: RoutineProgram? { routineLibrary.first { $0.id == programId } }

    private func add(_ days: [ProgramDay], of program: RoutineProgram) {
        let known = { (id: String) in catalog.exercise(id)?.active == true }
        for day in days {
            repo.saveRoutine(program.routine(day, known: known))
        }
        Router.shared.popToFirst()
        Router.shared.homeTab = .routines
        showMessage(days.count == 1
            ? "Rutina agregada a tus rutinas."
            : "\(days.count) rutinas agregadas a tus rutinas.")
    }

    var body: some View {
        if let program {
            VStack(spacing: 0) {
                BackHeader()
                ScrollView {
                    VStack(alignment: .leading, spacing: 32) {
                        VStack(alignment: .leading, spacing: 12) {
                            ScreenTitle(program.name, subtitle: "\(program.level.rawValue) · \(program.daysPerWeek)", size: 28)
                            Text(program.summary)
                                .font(.text(15))
                                .foregroundStyle(c.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(program.days) { day in
                            DayBlock(program: program, day: day) { add([day], of: program) }
                        }
                    }
                    .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    BottomAction {
                        PrimaryButton(program.days.count == 1
                            ? "Agregar a mis rutinas"
                            : "Agregar las \(program.days.count) rutinas") { add(program.days, of: program) }
                    }
                }
            }
        } else {
            Color.clear
        }
    }
}

/// One day of a program: its exercises and plan, and a button to copy only
/// that day.
private struct DayBlock: View {
    let program: RoutineProgram
    let day: ProgramDay
    let onAdd: () -> Void
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.colors) private var c

    var body: some View {
        let routine = program.routine(day, known: { catalog.exercise($0) != nil })
        let positions = routinePositions(routine.items)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.name).font(.text(22, .semibold)).foregroundStyle(c.ink)
                    Text(routineSubtitle(routine)).font(.text(13)).foregroundStyle(c.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if program.days.count > 1 {
                    SmallButton("Agregar solo esta", action: onAdd)
                }
            }
            RoutinePlan(items: routine.items, dividerInset: 16) { i in
                let item = routine.items[i]
                let alternatives = item.alternativeIds.compactMap { catalog.exercise($0)?.name }
                RoutinePlanRow(position: positions[i], showsNumber: false,
                               name: catalog.exercise(item.exerciseId)?.name ?? item.exerciseId,
                               line: "\(item.sets) × \(item.reps)"
                                   + routineRestText(item, letter: positions[i].letter),
                               alternatives: alternatives.isEmpty ? [] : [alternatives.joined(separator: ", ")])
            }
        }
    }
}
