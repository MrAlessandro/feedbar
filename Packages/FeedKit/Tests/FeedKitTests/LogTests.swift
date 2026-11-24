import Testing
@testable import FeedKit

@Suite struct LogTests {
    @Test func subsystemFallsBackWhenInfoPlistKeyIsMissing() {
        #expect(!Log.subsystem.isEmpty)
    }
}
