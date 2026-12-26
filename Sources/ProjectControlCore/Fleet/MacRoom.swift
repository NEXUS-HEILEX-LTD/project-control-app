import Darwin
import Foundation

/// How much this Mac can take. A command to all projects starts as many
/// sessions as there is room for, and no fixed number.
public struct MacRoom: Equatable, Sendable {
    public enum Obstacle: Equatable, Sendable {
        /// As many as the owner wants at once are at work.
        case enough
        /// Others are starting right now.
        case starting
        case memory, processors, heat

        public var words: String {
            switch self {
            case .enough: "Waits until another one is done"
            case .starting: "Starts in a moment"
            case .memory: "Waits until your Mac has more free memory"
            case .processors: "Waits until your Mac is less busy"
            case .heat: "Waits until your Mac has cooled down"
            }
        }
    }

    public var memory: UInt64
    /// What macOS could give to a program right away.
    public var freePercent: Int
    /// As macOS counts: 1 is normal, 2 is tight, 4 is critical.
    public var pressure: Int
    public var processors: Int
    /// Programs that want a processor at the same time, over the last minute.
    public var load: Double
    public var isHot: Bool

    public init(memory: UInt64, freePercent: Int = 80, pressure: Int = 1, processors: Int, load: Double = 0, isHot: Bool = false) {
        self.memory = memory; self.freePercent = freePercent; self.pressure = pressure; self.processors = max(1, processors); self.load = load; self.isHot = isHot
    }

    public static func now() -> MacRoom {
        let info = ProcessInfo.processInfo
        var load = [0.0]
        if getloadavg(&load, 1) != 1 { load = [0] }
        return MacRoom(memory: info.physicalMemory, freePercent: number("kern.memorystatus_level") ?? 80, pressure: number("kern.memorystatus_vm_pressure_level") ?? 1,
            processors: info.activeProcessorCount, load: load[0], isHot: info.thermalState == .serious || info.thermalState == .critical)
    }

    private static func number(_ name: String) -> Int? {
        var value: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }

    /// A program may hold only 256 files open at first, and every session needs
    /// some. macOS allows more to one that asks. Returns how many it is now.
    @discardableResult public static func allowManyFiles(_ wanted: UInt64 = 8_192) -> UInt64 {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return 0 }
        guard limit.rlim_cur < min(wanted, limit.rlim_max) else { return limit.rlim_cur }
        let before = limit.rlim_cur
        limit.rlim_cur = min(wanted, limit.rlim_max)
        return setrlimit(RLIMIT_NOFILE, &limit) == 0 ? limit.rlim_cur : before
    }

    /// The tool of one session takes little more than 100 MB. What it runs,
    /// such as a compiler, takes the rest.
    static let memoryPerSession: UInt64 = 400 << 20

    /// The most sessions at once, unless the owner says how many.
    public var most: Int { max(4, Int(memory / Self.memoryPerSession)) }

    /// Why no other session begins right now, or nil if one may.
    public func obstacle(working: Int, starting: Int, limit: Int?) -> Obstacle? {
        if working >= limit ?? most { return .enough }
        // One at a time always works.
        guard working > 0 else { return nil }
        if starting >= max(4, processors) { return .starting }
        if pressure > (limit == nil ? 1 : 2) || freePercent < 10 { return .memory }
        if isHot { return .heat }
        return limit == nil && load > Double(processors) * 2.5 ? .processors : nil
    }
}
