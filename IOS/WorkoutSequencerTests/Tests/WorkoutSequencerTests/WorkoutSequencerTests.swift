import XCTest
@testable import WorkoutSequencer

final class WorkoutSequencerTests: XCTestCase {
    private func make(_ items: (sets: Int, group: Int?)...) -> WorkoutSequencer {
        WorkoutSequencer(items: items.map { SequenceItem(sets: $0.sets, group: $0.group) })
    }

    /// Does one set of every step until the end: "0.1 > 1.1 | 0.2" reads item
    /// 0 set 1, transition, item 1 set 1, rest, item 0 set 2. "||" is a rest
    /// that needs "Sensor listo".
    private func play(_ start: WorkoutSequencer) -> String {
        var s = start
        var text = ""
        var current = s.nextItem
        for _ in 0..<200 {
            guard let item = current else { return text }
            text += "\(item).\(s.round(of: item))"
            s.complete(item)
            switch s.step(after: item) {
            case .end:
                XCTAssertNil(s.nextItem)
                current = nil
            case .transition(let next):
                XCTAssertEqual(s.nextItem, next)
                text += " > "
                current = next
            case .rest(let next, let needsReady):
                XCTAssertEqual(s.nextItem, next)
                text += needsReady ? " || " : " | "
                current = next
            }
        }
        XCTFail("no end")
        return text
    }

    // MARK: Without supersets

    func testNoGroupsIsLinear() {
        XCTAssertEqual(play(make((3, nil), (2, nil), (1, nil))), "0.1 | 0.2 | 0.3 | 1.1 | 1.2 | 2.1")
    }

    func testSingleItem() {
        XCTAssertEqual(play(make((2, nil))), "0.1 | 0.2")
        XCTAssertEqual(play(make((1, nil))), "0.1")
    }

    func testEmpty() {
        let s = make()
        XCTAssertNil(s.nextItem)
        XCTAssertNil(s.partner(of: 0))
        XCTAssertEqual(s.step(after: 0), .end)
    }

    // MARK: Pairs

    func testEqualPair() {
        XCTAssertEqual(play(make((3, 1), (3, 1))), "0.1 > 1.1 || 0.2 > 1.2 || 0.3 > 1.3")
    }

    func testLongerA() {
        XCTAssertEqual(play(make((4, 1), (3, 1))), "0.1 > 1.1 || 0.2 > 1.2 || 0.3 > 1.3 || 0.4")
    }

    func testMuchLongerA() {
        XCTAssertEqual(play(make((4, 1), (2, 1))), "0.1 > 1.1 || 0.2 > 1.2 || 0.3 | 0.4")
    }

    func testLongerB() {
        XCTAssertEqual(play(make((2, 1), (4, 1))), "0.1 > 1.1 || 0.2 > 1.2 | 1.3 | 1.4")
    }

    func testTwoPairs() {
        XCTAssertEqual(play(make((2, 1), (2, 1), (1, 2), (2, 2))),
                       "0.1 > 1.1 || 0.2 > 1.2 | 2.1 > 3.1 | 3.2")
    }

    func testPairLast() {
        XCTAssertEqual(play(make((2, nil), (2, 1), (2, 1))), "0.1 | 0.2 | 1.1 > 2.1 || 1.2 > 2.2")
    }

    func testPairFirstThenNormalItem() {
        XCTAssertEqual(play(make((1, 1), (1, 1), (2, nil))), "0.1 > 1.1 | 2.1 | 2.2")
    }

    func testLeftoverOfAThenNormalItem() {
        XCTAssertEqual(play(make((2, 1), (1, 1), (1, nil))), "0.1 > 1.1 || 0.2 | 2.1")
    }

    func testPartner() {
        let s = make((3, nil), (3, 7), (3, 7), (3, nil))
        XCTAssertEqual((0..<4).map { s.partner(of: $0) }, [nil, 2, 1, nil])
        XCTAssertNil(s.partner(of: -1))
        XCTAssertNil(s.partner(of: 4))
    }

    // MARK: Groups that are not pairs

    func testGroupOfOne() {
        let s = make((2, 1), (1, nil))
        XCTAssertNil(s.partner(of: 0))
        XCTAssertEqual(play(s), "0.1 | 0.2 | 1.1")
    }

    func testGroupOfThree() {
        let s = make((2, 1), (2, 1), (2, 1))
        XCTAssertEqual((0..<3).map { s.partner(of: $0) }, [nil, nil, nil])
        XCTAssertEqual(play(s), "0.1 | 0.2 | 1.1 | 1.2 | 2.1 | 2.2")
    }

    func testNonAdjacent() {
        let s = make((2, 1), (1, nil), (2, 1))
        XCTAssertNil(s.partner(of: 0))
        XCTAssertNil(s.partner(of: 2))
        XCTAssertEqual(play(s), "0.1 | 0.2 | 1.1 | 2.1 | 2.2")
    }

    func testTwoPairsWithTheSameNumber() {
        XCTAssertEqual(play(make((1, 1), (1, 1), (1, 1), (1, 1))), "0.1 | 1.1 | 2.1 | 3.1")
    }

    // MARK: Skipping (a skip counts as done)

    func testSkipA() {
        var s = make((2, 1), (2, 1))
        s.complete(0)
        XCTAssertEqual(s.step(after: 0), .transition(item: 1))
        XCTAssertEqual(play(s), "1.1 || 0.2 > 1.2")
    }

    func testSkipB() {
        var s = make((2, 1), (2, 1))
        s.complete(0)
        s.complete(1)
        XCTAssertEqual(s.step(after: 1), .rest(item: 0, needsReady: true))
        XCTAssertEqual(s.done, [1, 1])
        XCTAssertEqual(play(s), "0.2 > 1.2")
    }

    func testSkipBothInTheMiddle() {
        var s = make((3, 1), (3, 1))
        for item in [0, 1, 0] { s.complete(item) }
        XCTAssertEqual(s.step(after: 0), .transition(item: 1))
        s.complete(1)
        XCTAssertEqual(s.step(after: 1), .rest(item: 0, needsReady: true))
        XCTAssertEqual(play(s), "0.3 > 1.3")
    }

    func testSkipBothInTheLastRound() {
        var s = make((1, 1), (1, 1))
        s.complete(0)
        s.complete(1)
        XCTAssertEqual(s.step(after: 1), .end)

        var t = make((1, 1), (1, 1), (1, nil))
        t.complete(0)
        t.complete(1)
        XCTAssertEqual(t.step(after: 1), .rest(item: 2, needsReady: false))
    }

    // MARK: Splitting for today

    func testDissolveAfterA() {
        var s = make((3, 1), (2, 1), (1, nil))
        s.complete(0)
        s.dissolve(1)
        XCTAssertNil(s.partner(of: 0))
        XCTAssertNil(s.partner(of: 1))
        XCTAssertEqual(s.step(after: 0), .rest(item: 0, needsReady: false))
        XCTAssertEqual(play(s), "0.2 | 0.3 | 1.1 | 1.2 | 2.1")
    }

    func testDissolveAfterTheOnlySetOfA() {
        var s = make((1, 1), (2, 1))
        s.complete(0)
        s.dissolve(1)
        XCTAssertEqual(s.step(after: 0), .rest(item: 1, needsReady: false))
        XCTAssertEqual(play(s), "1.1 | 1.2")
    }

    func testDissolveAfterARound() {
        var s = make((3, 1), (3, 1))
        s.complete(0)
        s.complete(1)
        s.dissolve(1)
        XCTAssertEqual(s.step(after: 1), .rest(item: 0, needsReady: false))
        XCTAssertEqual(play(s), "0.2 | 0.3 | 1.2 | 1.3")
    }

    func testDissolveBeforeAnySet() {
        var s = make((2, 1), (2, 1))
        s.dissolve(1)
        XCTAssertEqual(s.dissolved, [1])
        XCTAssertEqual(play(s), "0.1 | 0.2 | 1.1 | 1.2")
    }

    func testDissolveOnlyThatGroup() {
        var s = make((1, 1), (1, 1), (1, 2), (1, 2))
        s.dissolve(1)
        XCTAssertEqual(play(s), "0.1 | 1.1 | 2.1 > 3.1")
    }

    // MARK: End and rounds

    func testEnd() {
        var s = make((1, 1), (1, 1))
        XCTAssertEqual(s.nextItem, 0)
        s.complete(0)
        XCTAssertEqual(s.nextItem, 1)
        s.complete(1)
        XCTAssertNil(s.nextItem)
        XCTAssertEqual(s.step(after: 1), .end)
    }

    func testRound() {
        var s = make((3, 1), (3, 1))
        XCTAssertEqual([s.round(of: 0), s.round(of: 1)], [1, 1])
        s.complete(0)
        XCTAssertEqual([s.round(of: 0), s.round(of: 1)], [2, 1])
    }
}
