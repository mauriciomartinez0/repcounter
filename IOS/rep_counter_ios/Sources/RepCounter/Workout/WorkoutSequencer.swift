// The order of a routine's sets, with supersets: A1, B1, rest, A2, B2, rest...
// Only Foundation, so the tests in IOS/WorkoutSequencerTests build it on Linux.

import Foundation

struct SequenceItem: Equatable {
    var sets: Int
    var group: Int?
}

enum SequenceStep: Equatable {
    case end
    /// A -> B inside a pair: no rest, the user moves the sensor.
    case transition(item: Int)
    /// Rest of the item just done, then `item`. needsReady: B -> A inside a pair.
    case rest(item: Int, needsReady: Bool)
}

/// The other member of the pair: a group is a pair only if exactly two items
/// have it and they are adjacent.
func supersetPartner(of index: Int, in groups: [Int?]) -> Int? {
    guard groups.indices.contains(index), let group = groups[index] else { return nil }
    let members = groups.indices.filter { groups[$0] == group }
    guard members.count == 2, members[1] == members[0] + 1 else { return nil }
    return members[0] == index ? members[1] : members[0]
}

struct WorkoutSequencer {
    let items: [SequenceItem]
    /// Sets recorded or skipped, per item.
    private(set) var done: [Int]
    /// Groups split for today.
    private(set) var dissolved: Set<Int> = []

    init(items: [SequenceItem]) {
        self.items = items
        done = Array(repeating: 0, count: items.count)
    }

    /// One set of `item`, recorded or skipped.
    mutating func complete(_ item: Int) {
        guard items.indices.contains(item) else { return }
        done[item] = min(done[item] + 1, items[item].sets)
    }

    /// The user is done with `item`: none of its sets are left.
    mutating func exhaust(_ item: Int) {
        guard items.indices.contains(item) else { return }
        done[item] = items[item].sets
    }

    func setsLeft(_ item: Int) -> Int { items.indices.contains(item) ? items[item].sets - done[item] : 0 }

    mutating func dissolve(_ group: Int) {
        dissolved.insert(group)
    }

    /// Nil if the item is alone, its group is not a valid pair, or was dissolved.
    func partner(of item: Int) -> Int? {
        guard items.indices.contains(item), let group = items[item].group,
              !dissolved.contains(group) else { return nil }
        return supersetPartner(of: item, in: items.map(\.group))
    }

    /// The first block with sets left; in a pair, the member with fewer done
    /// sets (the first one if tied). Nil at the end.
    var nextItem: Int? {
        guard let first = items.indices.first(where: hasSetsLeft) else { return nil }
        guard let other = partner(of: first), hasSetsLeft(other) else { return first }
        // `first` is the pair's A: B only comes first once A is exhausted.
        return done[other] < done[first] ? other : first
    }

    func round(of item: Int) -> Int { items.indices.contains(item) ? done[item] + 1 : 1 }

    /// What comes after a set of `item`, already counted with `complete`.
    func step(after item: Int) -> SequenceStep {
        guard let next = nextItem else { return .end }
        guard next == partner(of: item) else { return .rest(item: next, needsReady: false) }
        return next > item ? .transition(item: next) : .rest(item: next, needsReady: true)
    }

    private func hasSetsLeft(_ item: Int) -> Bool { done[item] < items[item].sets }
}
