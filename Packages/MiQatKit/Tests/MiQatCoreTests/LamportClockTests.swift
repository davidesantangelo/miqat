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

    @Test func hostileValuesCannotOverflow() {
        var clock = LamportClock()
        clock.observe(.max)
        #expect(clock.value == LamportClock.ceiling)
        #expect(clock.tick() == LamportClock.ceiling)
        #expect(Int64(exactly: clock.value) != nil)
    }
}
