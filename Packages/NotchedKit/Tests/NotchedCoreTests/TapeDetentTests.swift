import Testing
@testable import NotchedCore

/// The minutes a finger passes, moving evenly from one length to another, and how long it spends on each.
private func sweep(_ from: Int, _ to: Int, step: Double = 0.01) -> [Int: Double] {
    var spent: [Int: Double] = [:]
    var travel = TapeDetent.travel(position: Double(from))
    let end = TapeDetent.travel(position: Double(to))
    while travel <= end {
        spent[Int(TapeDetent.position(travel: travel).rounded()), default: 0] += step
        travel += step
    }
    return spent
}

@Suite struct TapeDetents {
    @Test func everyMinuteCanStillBeHad() {
        let spent = sweep(1, 180)
        #expect(spent.keys.sorted() == Array(1...180))
        // the two ends are only half a minute wide; the rest are never less than 0.7
        #expect((2..<180).allSatisfy { spent[$0]! > 0.7 })
    }

    @Test func aFiveHoldsLongerThanTheMinutesBetween() {
        let spent = sweep(20, 30)
        #expect(spent[25]! > 1.4)
        #expect(spent[25]! < 1.7)
        #expect(spent[25]! > 1.8 * spent[23]!)
    }

    @Test func theTapeNeverRunsBackwards() {
        var last = TapeDetent.position(travel: 0)
        for i in 1...2000 {
            let next = TapeDetent.position(travel: Double(i) / 100)
            #expect(next > last)
            last = next
        }
    }

    @Test(arguments: [1.0, 2, 24, 25, 26.3, 180])
    func travelUndoesPosition(_ position: Double) {
        #expect(abs(TapeDetent.position(travel: TapeDetent.travel(position: position)) - position) < 1e-9)
    }

    @Test func aFiveGrowsAsItNearsTheNotch() {
        #expect(TapeDetent.emphasis(distance: 0) == 1)
        #expect(TapeDetent.emphasis(distance: 1) > TapeDetent.emphasis(distance: -2))
        #expect(TapeDetent.emphasis(distance: -1) == TapeDetent.emphasis(distance: 1))
        #expect(TapeDetent.emphasis(distance: 2.5) == 0)
        #expect(TapeDetent.emphasis(distance: 40) == 0)
    }
}
