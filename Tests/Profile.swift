import AppKit
import Darwin

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

func snapshot(_ pid: pid_t) -> rusage_info_v2 {
    var result = rusage_info_v2()
    let status = withUnsafeMutablePointer(to: &result) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
        }
    }
    guard status == 0 else { fail("Process unavailable: \(String(cString: strerror(errno)))") }
    return result
}

let targets = ["original": "theboringteam.boringnotch", "floating": "local.floatingnotch.desktop"]
guard CommandLine.arguments.count == 3, let bundle = targets[CommandLine.arguments[1]],
      let duration = Int(CommandLine.arguments[2]), (1...3600).contains(duration) else {
    fail("Usage: swift Tests/Profile.swift original|floating seconds")
}
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
guard apps.count == 1, let app = apps.first else { fail("Expected exactly one running \(bundle)") }
let pid = app.processIdentifier
let first = snapshot(pid)
let start = mach_absolute_time()
let started = ISO8601DateFormatter().string(from: Date())
var conversion = mach_timebase_info_data_t()
mach_timebase_info(&conversion)
let units = Double(conversion.numer) / Double(conversion.denom) / 1e9
var peakRSS = first.ri_resident_size
var latest = first
var elapsed = 0.0
while elapsed < Double(duration) {
    Thread.sleep(forTimeInterval: min(5, Double(duration) - elapsed))
    latest = snapshot(pid)
    guard latest.ri_proc_start_abstime == first.ri_proc_start_abstime else { fail("Process restarted") }
    peakRSS = max(peakRSS, latest.ri_resident_size)
    elapsed = Double(mach_absolute_time() - start) * units
}
let cpu = (latest.ri_user_time - first.ri_user_time) + (latest.ri_system_time - first.ri_system_time)
let result: [String: Any] = [
    "bundle": bundle, "startedUTC": started, "seconds": elapsed,
    "system": ProcessInfo.processInfo.operatingSystemVersionString,
    "cpuPercentOfOneCore": Double(cpu) * units * 100 / elapsed,
    "interruptWakeups": latest.ri_interrupt_wkups - first.ri_interrupt_wkups,
    "packageIdleWakeups": latest.ri_pkg_idle_wkups - first.ri_pkg_idle_wkups,
    "rssStartBytes": first.ri_resident_size, "rssEndBytes": latest.ri_resident_size,
    "rssPeakSampleBytes": peakRSS
]
let json = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
print(String(decoding: json, as: UTF8.self))
