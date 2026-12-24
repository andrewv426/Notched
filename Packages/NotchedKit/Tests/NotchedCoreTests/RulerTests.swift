import Testing
@testable import NotchedCore

private func ruler(minutes: Int) -> Ruler { Ruler(TimerDuration(seconds: minutes * 60)!) }

@Suite struct Rulers {
    @Test(arguments: [
        // minutes, seconds per notch, notches, minutes between tall ones
        (50, 60, 50, 5), (25, 30, 50, 5), (10, 10, 60, 1), (5, 5, 60, 1), (90, 120, 45, 10), (999, 1200, 50, 60),
    ])
    func aRunGetsAFullRowWithTallNotchesOnRoundMinutes(_ minutes: Int, _ step: Int, _ steps: Int, _ tall: Int) {
        let r = ruler(minutes: minutes)
        #expect(r.step == step && r.steps == steps)
        #expect(r.step * r.majorEvery == tall * 60)
    }

    @Test func everyLengthFitsTheRow() {
        for seconds in [1, 2, 59, 60, 61, 3_599, 3_601, TimerDuration.range.upperBound] {
            let r = Ruler(TimerDuration(seconds: seconds)!)
            #expect((1...Ruler.maxSteps).contains(r.steps))
            #expect(r.steps * r.step >= seconds)
        }
    }

    @Test func theLastNotchIsReachedOnlyAtTheEnd() {
        let r = ruler(minutes: 50)
        #expect(r.reached(by: .zero) == 0)
        #expect(r.reached(by: .seconds(59)) == 0)
        #expect(r.reached(by: .seconds(60)) == 1)
        #expect(r.reached(by: .seconds(50 * 60 - 1)) == 49)
        #expect(r.reached(by: .seconds(50 * 60)) == 50)
        #expect(r.reached(by: .seconds(9_999)) == 50)
    }
}
