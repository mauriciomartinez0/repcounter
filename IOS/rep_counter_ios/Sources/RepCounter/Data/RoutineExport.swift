import Foundation

/// A routine as plain text, to paste in a chat or a note:
///
///     Pecho y tríceps
///     5 ejercicios · 60 min
///
///     1. Press de banca
///        4 × 8 · 60 kg · descanso 2:00
///        Alternativas: Press con mancuernas, Press en máquina
///
///     2. Biserie · 3 rondas
///        2A. Fondos en paralelas
///            3 × 10 · peso corporal
///        2B. Extensión de tríceps en polea
///            3 × 12 · 20 kg · descanso 1:30 por ronda
///
/// `name` gives the name of an exercise by id.
func routineExportText(_ routine: Routine, name: (String) -> String) -> String {
    let items = routine.items
    let positions = routinePositions(items)
    var blocks: [String] = []

    func describe(_ item: RoutineItem, letter: String?, indent: String) -> [String] {
        var lines = [indent + routineItemLine(item, letter: letter)]
        if !item.alternativeIds.isEmpty {
            let label = item.alternativeIds.count == 1 ? "Alternativa" : "Alternativas"
            lines.append(indent + "\(label): " + item.alternativeIds.map(name).joined(separator: ", "))
        }
        return lines
    }

    for section in routineSections(items) {
        if section.isPair {
            let (a, b) = (section.indices[0], section.indices[1])
            let number = positions[a].number
            var lines = ["\(number). " + pairTitle(items[a], items[b])]
            for i in [a, b] {
                let letter = positions[i].letter ?? ""
                lines.append("   \(number)\(letter). " + name(items[i].exerciseId))
                lines += describe(items[i], letter: letter, indent: "       ")
            }
            blocks.append(lines.joined(separator: "\n"))
        } else {
            for i in section.indices {
                let lines = ["\(positions[i].number). " + name(items[i].exerciseId)]
                    + describe(items[i], letter: nil, indent: "   ")
                blocks.append(lines.joined(separator: "\n"))
            }
        }
    }

    let header = routine.name + "\n" + routineSubtitle(routine)
    return ([header] + blocks).joined(separator: "\n\n") + "\n"
}
