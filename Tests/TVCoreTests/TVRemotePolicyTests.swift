import Testing
@testable import TVCore

@Test func remoteBoostReversesAtBothLimitsAndNormalizesSavedRates() {
    var boost = TVRemotePolicy.Boost(start: 0)
    #expect(boost.rate == 2)
    for expected: Float in [2.5, 3, 3.5, 4, 3.5, 3, 2.5, 2, 2.5] {
        boost.advance()
        #expect(boost.rate == expected)
    }
    var highest = TVRemotePolicy.Boost(start: 4)
    highest.advance()
    #expect(highest.rate == 3.5)
}

@Test func remoteScrubDistinguishesTapsSwipesAndHolds() {
    func step(_ swipe: Bool, _ repeats: Int, _ gain: Double = 1) -> Double {
        TVRemotePolicy.step(duration: 7200, seconds: 10, swipe: swipe, repeats: repeats, sensitivity: gain)
    }
    #expect(step(false, 0) == 10)
    #expect(step(true, 0) == 144)
    #expect(step(true, 0, 0.5) == 72)
    #expect(step(false, 3) == 30)
    #expect(step(false, 10) == 60)
}

@Test func remoteEpisodeRangesCoverEachEpisodeExactlyOnce() {
    for count in [0, 1, 49, 50, 51, 100, 101, 998] {
        let ranges = TVRemotePolicy.ranges(count: count)
        #expect(ranges.flatMap { Array($0) } == Array(0..<count))
        #expect(ranges.allSatisfy { !$0.isEmpty && $0.count <= 50 })
    }
}

@Test func remoteIntermediateBoostCanThrottleAndRecover() {
    var throttle = SpeedBoost.Throttle(wanted: 3.5)
    throttle.update(ahead: 0, waiting: true)
    #expect(throttle.rate == 3)
    for _ in 0...SpeedBoost.Throttle.settle {
        throttle.update(ahead: 60, waiting: false)
    }
    #expect(throttle.rate == 3.5)
}
