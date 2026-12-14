import Darwin
import Foundation

/// Sendable mirror of a property list, built only after size and depth checks.
public indirect enum PlistValue: Sendable, Equatable {
    case string(String), integer(Int64), real(Double), bool(Bool), date(Date), data(Int)
    case array([PlistValue]), dict([String: PlistValue])

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var array: [PlistValue]? { if case .array(let a) = self { a } else { nil } }
    public var dict: [String: PlistValue]? { if case .dict(let d) = self { d } else { nil } }
}

public enum PlistError: Error, Equatable {
    case unreadable, notRegularFile, tooLarge, tooDeep, tooManyObjects, malformed
}

public struct PlistLimits: Sendable {
    public var maxBytes = 1 << 20
    public var maxDepth = 32
    public var maxObjects = 50_000
    public var maxStringBytes = 16 * 1024
    public init() {}
}

/// Bounded plist reading: no-follow, non-blocking open, regular file only, size cap, and a structural
/// depth/object pre-scan before Foundation's recursive parser runs.
public enum BoundedPlistReader {
    public static func read(_ url: URL, limits: PlistLimits = .init()) -> Result<PlistValue, PlistError> {
        readBytes(url, limits: limits).flatMap { parse($0, limits: limits) }
    }

    public static func readBytes(_ url: URL, limits: PlistLimits = .init()) -> Result<Data, PlistError> {
        let path = url.path
        guard path.hasPrefix("/"), !path.utf8.contains(0), path.utf8.count < 4096 else { return .failure(.unreadable) }
        // No-follow on the final component, non-blocking so a FIFO or device can't hang us.
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(errno == ELOOP ? .notRegularFile : .unreadable) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return .failure(.unreadable) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .failure(.notRegularFile) }
        guard info.st_size <= Int64(limits.maxBytes) else { return .failure(.tooLarge) }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { return .failure(.unreadable) }
            if n == 0 { break }
            data.append(contentsOf: buffer.prefix(n))
            guard data.count <= limits.maxBytes else { return .failure(.tooLarge) }
        }
        return .success(data)
    }

    public static func parse(_ data: Data, limits: PlistLimits = .init()) -> Result<PlistValue, PlistError> {
        guard !data.isEmpty else { return .failure(.malformed) }
        guard data.count <= limits.maxBytes else { return .failure(.tooLarge) }
        let bytes = [UInt8](data)
        let prescan = bytes.starts(with: Array("bplist".utf8)) ? scanBinary(bytes, limits) : scanText(bytes, limits)
        if let error = prescan { return .failure(error) }
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return .failure(.malformed)
        }
        var budget = limits.maxObjects
        guard let value = convert(object, depth: 0, limits: limits, budget: &budget) else { return .failure(.tooManyObjects) }
        return .success(value)
    }

    // MARK: Pre-scans

    /// XML and OpenStep: count container nesting. Brackets inside strings can only over-count,
    /// which fails closed.
    static func scanText(_ b: [UInt8], _ limits: PlistLimits) -> PlistError? {
        var depth = 0, maxDepth = 0, objects = 0
        func matches(_ i: Int, _ word: String) -> Bool {
            let w = Array(word.utf8)
            return i + w.count <= b.count && Array(b[i..<(i + w.count)]) == w
        }
        var i = 0
        while i < b.count {
            switch b[i] {
            case UInt8(ascii: "<"):
                if matches(i + 1, "dict>") || matches(i + 1, "array>") { depth += 1; objects += 1 }
                else if matches(i + 1, "/dict>") || matches(i + 1, "/array>") { depth -= 1 }
                else if matches(i + 1, "string>") || matches(i + 1, "integer>") || matches(i + 1, "key>") { objects += 1 }
            case UInt8(ascii: "{"), UInt8(ascii: "("): depth += 1; objects += 1
            case UInt8(ascii: "}"), UInt8(ascii: ")"): depth -= 1
            default: break
            }
            maxDepth = max(maxDepth, depth)
            if maxDepth > limits.maxDepth { return .tooDeep }
            if objects > limits.maxObjects { return .tooManyObjects }
            i += 1
        }
        return nil
    }

    /// Binary plist: validate the trailer and offset table, then walk the object graph iteratively,
    /// rejecting cycles, excessive depth and out-of-range references.
    static func scanBinary(_ b: [UInt8], _ limits: PlistLimits) -> PlistError? {
        guard b.count >= 8 + 32 else { return .malformed }
        func uint(_ at: Int, _ size: Int) -> UInt64? {
            guard size >= 1, size <= 8, at >= 0, at + size <= b.count else { return nil }
            return b[at..<(at + size)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        }
        let t = b.count - 32
        let offsetSize = Int(b[t + 6]), refSize = Int(b[t + 7])
        guard let count64 = uint(t + 8, 8), let top64 = uint(t + 16, 8), let table64 = uint(t + 24, 8),
              (1...8).contains(offsetSize), (1...8).contains(refSize) else { return .malformed }
        guard count64 >= 1, count64 <= UInt64(limits.maxObjects) else { return count64 == 0 ? .malformed : .tooManyObjects }
        let count = Int(count64)
        guard top64 < count64, table64 >= 8, table64 <= UInt64(t),
              Int(table64) + count * offsetSize <= t else { return .malformed }
        var offsets = [Int](repeating: 0, count: count)
        for i in 0..<count {
            guard let o = uint(Int(table64) + i * offsetSize, offsetSize), o >= 8, o < table64 else { return .malformed }
            offsets[i] = Int(o)
        }
        /// Children refs of a container object, or [] for scalars; nil when malformed.
        func children(_ index: Int) -> [Int]? {
            let at = offsets[index]
            let marker = b[at], type = marker >> 4
            guard type == 0xA || type == 0xC || type == 0xD else { return [] }
            var n = Int(marker & 0x0F), start = at + 1
            if n == 0x0F {
                guard start < b.count, b[start] >> 4 == 0x1 else { return nil }
                let width = 1 << Int(b[start] & 0x0F)
                guard width <= 8, let v = uint(start + 1, width), v <= UInt64(limits.maxObjects) else { return nil }
                n = Int(v); start += 1 + width
            }
            let refs = type == 0xD ? n * 2 : n
            guard start + refs * refSize <= Int(table64) else { return nil }
            var out: [Int] = []
            out.reserveCapacity(refs)
            for r in 0..<refs {
                guard let ref = uint(start + r * refSize, refSize), ref < count64 else { return nil }
                out.append(Int(ref))
            }
            return out
        }
        // 0 unvisited, 1 on stack, 2 done. Memoized depth so shared subtrees are walked once.
        var state = [UInt8](repeating: 0, count: count), depth = [Int](repeating: 0, count: count)
        var stack: [(node: Int, kids: [Int], next: Int)] = []
        guard let rootKids = children(Int(top64)) else { return .malformed }
        stack.append((Int(top64), rootKids, 0)); state[Int(top64)] = 1
        while var frame = stack.popLast() {
            if frame.next < frame.kids.count {
                let child = frame.kids[frame.next]
                frame.next += 1
                stack.append(frame)
                switch state[child] {
                case 1: return .malformed // cycle
                case 2: continue
                default:
                    guard let kids = children(child) else { return .malformed }
                    state[child] = 1
                    stack.append((child, kids, 0))
                    if stack.count > limits.maxDepth + 1 { return .tooDeep }
                }
            } else {
                state[frame.node] = 2
                depth[frame.node] = 1 + (frame.kids.map { depth[$0] }.max() ?? 0)
                if depth[frame.node] > limits.maxDepth + 1 { return .tooDeep }
            }
        }
        return nil
    }

    // MARK: Conversion

    static func convert(_ object: Any, depth: Int, limits: PlistLimits, budget: inout Int) -> PlistValue? {
        budget -= 1
        guard budget >= 0, depth <= limits.maxDepth else { return nil }
        switch object {
        case let s as String: return .string(Bounded.string(s, limits.maxStringBytes))
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            if CFNumberIsFloatType(n) { return .real(n.doubleValue) }
            return .integer(n.int64Value)
        case let d as Date: return .date(d)
        case let d as Data: return .data(d.count)
        case let a as [Any]:
            var out: [PlistValue] = []
            for item in a {
                guard let v = convert(item, depth: depth + 1, limits: limits, budget: &budget) else { return nil }
                out.append(v)
            }
            return .array(out)
        case let d as [String: Any]:
            var out: [String: PlistValue] = [:]
            for (k, item) in d {
                guard let v = convert(item, depth: depth + 1, limits: limits, budget: &budget) else { return nil }
                out[Bounded.string(k, limits.maxStringBytes)] = v
            }
            return .dict(out)
        default:
            return nil
        }
    }
}
