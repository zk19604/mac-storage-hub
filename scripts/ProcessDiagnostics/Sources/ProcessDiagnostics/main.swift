import Darwin
import Foundation
import StorageHubCore

// Explicit opt-in diagnostic, never run by the unit suite. Only print this process's data.
let sampler = LibprocSampler()
guard let me = sampler.sample().processes.first(where: { $0.pid == getpid() }),
      let memory = HostSystemMemory().read() else { fatalError("Kernel counters unavailable") }
precondition(me.footprintBytes > 0 && me.path != nil)
precondition(memory.appBytes + memory.wiredBytes + memory.compressedBytes + memory.cachedFilesBytes + memory.freeBytes == memory.totalBytes)
let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
var result = 0.0
for i in 0..<5_000_000 { result += sin(Double(i)) }
let burned = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
guard let after = sampler.sample().processes.first(where: { $0.pid == getpid() }) else { fatalError("Self disappeared") }
precondition(result != 0.5 && after.cpuTimeNanos >= me.cpuTimeNanos)
precondition(after.cpuTimeNanos - me.cpuTimeNanos >= burned / 2)
print("Self footprint: \(after.footprintBytes) bytes; CPU delta: \(after.cpuTimeNanos - me.cpuTimeNanos) ns")
print("System memory total: \(memory.totalBytes); used: \(memory.usedBytes). Live counter checks passed.")
