import Foundation

/// Keep the original condition deadline on a monotonic clock. Accessibility
/// queries themselves may block inside XCTest, so only the polling delay is
/// under our control. The test runner pauses, not the application under test.
enum UITestWaitPolicy {
    static func until(timeout: TimeInterval,
                      now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                      sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                      condition: () -> Bool) -> Bool {
        let deadline = now() + max(0, timeout)
        var interval: TimeInterval = 0.2
        while true {
            if condition() { return true }
            let remaining = deadline - now()
            guard remaining > 0 else { return false }
            sleep(min(interval, remaining))
            interval = min(interval * 1.5, 2.0)
        }
    }
}
