import Darwin
import Foundation

/// Sleep-safe monotonic clock backed by `CLOCK_UPTIME_RAW` (pauses during macOS system sleep).
public enum MonotonicClock {
  public static func uptimeSeconds() -> Double {
    var ts = timespec()
    if clock_gettime(CLOCK_UPTIME_RAW, &ts) == 0 {
      return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
    }
    return ProcessInfo.processInfo.systemUptime
  }

  public static func uptimeMilliseconds() -> Int64 {
    Int64((uptimeSeconds() * 1000.0).rounded())
  }
}
