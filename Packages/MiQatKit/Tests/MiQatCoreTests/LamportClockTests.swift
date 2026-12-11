import Testing
@testable import MiQatCore

@Suite struct LamportClockTests {
    @Test func tickIncrements() {
        var clock = LamportClock()
        #expect(clock.tick() == 1)
        #expect(clock.tick() == 2)
    }

    @Test func observeJumpsPastRemote() {
        var clock = LamportClock(value: 3)
        clock.observe(10)
        #expect(clock.value == 11)
        clock.observe(2)
        #expect(clock.value == 12)
    }
}
