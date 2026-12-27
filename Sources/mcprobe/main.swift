import CleanerCore
import Foundation
import ScanKit

// Read-only checking tool: prints what the scanner sees. It has no way to remove anything.

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(2) }
func gb(_ b: Int64) -> String { String(format: "%9.3f GB", Double(b) / 1e9) }
func peakMB() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_maxrss) / 1e6 }
/// What Activity Monitor calls Memory, at its highest.
func peakFootprintMB() -> Double {
    var i = rusage_info_v4()
    let r = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
    return r == 0 ? Double(i.ri_lifetime_max_phys_footprint) / 1e6 : 0
}

let usage = """
usage: mcprobe scan [--depth N] [--min GB] [--path P] [--threads N] [--denied] [--quiet]
       mcprobe json [--path P] [--depth N] [--min GB]
       mcprobe volume
"""
var args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else { fail(usage) }
let command = args.removeFirst()
var depth = 3, minBytes: Int64 = 1_000_000_000, path = ScanResult.dataPrefix, threads = 0, showDenied = false, quiet = false
while !args.isEmpty {
    let flag = args.removeFirst()
    func value() -> String { if args.isEmpty { fail("\(flag) needs a value") }; return args.removeFirst() }
    switch flag {
    case "--depth": guard let n = Int(value()) else { fail(usage) }; depth = n
    case "--min": guard let n = Double(value()) else { fail(usage) }; minBytes = Int64(n * 1e9)
    case "--path": path = value()
    case "--threads": guard let n = Int(value()) else { fail(usage) }; threads = n
    case "--denied": showDenied = true
    case "--quiet": quiet = true
    default: fail(usage)
    }
}

let volume = try await VolumeReader.read()
func printVolume() {
    print("Disk \(gb(volume.totalBytes))   free \(gb(volume.freeBytes))   used \(gb(volume.usedBytes))")
    print("Data \(gb(volume.dataUsed))   system \(gb(volume.systemUsed))   preboot \(gb(volume.prebootUsed))   recovery \(gb(volume.recoveryUsed))   swap \(gb(volume.swapUsed))   snapshots \(volume.localSnapshots)")
    print("Full Disk Access: \(AccessProbe.hasFullDiskAccess() ? "yes" : "no")")
}
if command == "volume" { printVolume(); exit(0) }
guard ["scan", "json"].contains(command) else { fail(usage) }

let isTerminal = isatty(STDERR_FILENO) == 1 && !quiet
let scanner = DiskScanner(rootPath: path, threads: threads)
let result: ScanResult
do {
    result = try await scanner.scan(volume: volume) { p in
        if isTerminal { FileHandle.standardError.write(Data("\r\u{1B}[K\(p.files) files  \(gb(p.bytes))  \(p.currentPath.suffix(70))".utf8)) }
    }
} catch { fail(error.localizedDescription) }
if isTerminal { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
let root = result.root, whole = path == ScanResult.dataPrefix

/// Folders at least `minBytes` big, biggest first.
@MainActor func shown(_ n: DirNode) -> [DirNode] { n.children.filter { $0.totalAllocated >= minBytes }.sorted { $0.totalAllocated > $1.totalAllocated } }

if command == "json" {
    struct Row: Encodable { let path: String, bytes: Int64, reclaimable: Int64, files: Int, denied: Int }
    struct Summary: Encodable {
        let root: String, seconds: Double, peakMemoryMB: Double, volume: VolumeFacts, totalAllocated: Int64, totalReclaimable: Int64
        let files: Int, deniedCount: Int, unaccounted: Int64?, folders: [Row]
    }
    var rows: [Row] = []
    @MainActor func add(_ n: DirNode, _ level: Int) {
        rows.append(Row(path: result.path(of: n), bytes: n.totalAllocated, reclaimable: n.totalReclaimable, files: n.totalFiles, denied: n.deniedCount))
        if level < depth { for c in shown(n) { add(c, level + 1) } }
    }
    add(root, 0)
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let s = Summary(root: path, seconds: result.duration, peakMemoryMB: peakFootprintMB(), volume: volume, totalAllocated: root.totalAllocated, totalReclaimable: root.totalReclaimable,
                    files: root.totalFiles, deniedCount: root.deniedCount, unaccounted: whole ? volume.dataUsed - root.totalAllocated : nil, folders: rows)
    print(String(decoding: try enc.encode(s), as: UTF8.self))
    exit(0)
}

func count(_ root: DirNode) -> Int { var n = 0, s = [root]; while let x = s.popLast() { n += 1; s += x.children }; return n }
@MainActor func show(_ n: DirNode, _ name: String, _ level: Int) {
    let note = n.access == .denied ? "  (not readable)" : n.access == .otherVolume ? "  (another disk)" : n.deniedCount > 0 ? "  (\(n.deniedCount) not readable)" : ""
    print("\(gb(n.totalAllocated)) \(gb(n.totalReclaimable))  \(String(repeating: "  ", count: level))\(name)\(note)")
    if level < depth { for c in shown(n) { show(c, c.name, level + 1) } }
}
print("     on disk    comes back")
show(root, path, 0)
print("")
printVolume()
print("Scanned \(gb(root.totalAllocated)) in \(root.totalFiles) files, \(root.deniedCount) folders not readable")
if whole { print("Unaccounted: \(gb(volume.dataUsed - root.totalAllocated))") }
print("Folders: \(count(root))")
print(String(format: "Time %.1f s   peak memory %.0f MB (footprint %.0f MB)", result.duration, peakMB(), peakFootprintMB()))
if showDenied { for p in result.deniedPaths { print("  not readable: \(p)") } }
