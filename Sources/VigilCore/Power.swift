import CoreGraphics
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

/// 读当前的电源与机身状态。只读，不做任何决策 —— 决策在 `Policy` 里，那边是纯函数。
public enum Power {

    public static func snapshot() -> PowerSnapshot {
        let (onAC, pct, minutes) = readPowerSource()
        return PowerSnapshot(
            onAC: onAC,
            batteryPercent: pct,
            lidClosed: readLidClosed(),
            externalDisplays: readExternalDisplayCount(),
            minutesRemaining: minutes
        )
    }

    // MARK: - 电源

    private static func readPowerSource() -> (onAC: Bool, percent: Int?, minutes: Int?) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            // 读不到就当接着电源。这个方向是安全的：误判成 AC 只会让我们多守一会儿，
            // 误判成电池会让 force 模式在真该守着的时候放手。
            return (true, nil, nil)
        }

        let providing = IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() as String?
        let onAC = (providing == kIOPSACPowerValue)

        guard let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return (onAC, nil, nil)
        }

        for source in sources {
            guard
                let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue()
                    as? [String: Any],
                let current = desc[kIOPSCurrentCapacityKey] as? Int,
                let max = desc[kIOPSMaxCapacityKey] as? Int,
                max > 0
            else { continue }

            let pct = Int((Double(current) / Double(max) * 100).rounded())
            // -1 表示系统还在估算，别把它当成真的分钟数往外报。
            let raw = desc[kIOPSTimeToEmptyKey] as? Int
            let minutes = (raw.map { $0 > 0 ? $0 : nil } ?? nil)
            return (onAC, pct, onAC ? nil : minutes)
        }

        // 走到这里说明没有电池 —— 台式机，或者电池被拔了。
        return (onAC, nil, nil)
    }

    // MARK: - 盖子

    /// `AppleClamshellState` 在 IOPMrootDomain 上。台式机没有这个键，返回 nil。
    private static func readLidClosed() -> Bool? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        let value = IORegistryEntryCreateCFProperty(
            service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Bool
    }

    // MARK: - 显示器

    /// 外接显示器数量。
    ///
    /// 返回 nil 表示**读不到**，不是「零个」。这两者差得很远：LaunchDaemon 没有窗口
    /// 服务器连接，CoreGraphics 在那种环境下拿不到显示器列表。把读不到报成零，
    /// 会让状态输出信誓旦旦地说错话。
    private static func readExternalDisplayCount() -> Int? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
        if count == 0 { return nil }

        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }

        return ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.count
    }
}

// MARK: - IOKit assertion

/// `PreventSystemSleep` assertion 的薄封装。唯一职责是持有和释放。
///
/// 这正是 `caffeinate -s` 举的那个 assertion，也是唯一能拦住合盖睡眠、
/// 同时**不干预 clamshell 显示切换**的那个。
public final class PowerAssertion {
    private var id: IOPMAssertionID = IOPMAssertionID(0)
    private let name: String

    public private(set) var isHeld = false

    public init(name: String) {
        self.name = name
    }

    @discardableResult
    public func hold() -> Bool {
        guard !isHeld else { return true }
        var newID = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &newID)
        guard result == kIOReturnSuccess else { return false }
        id = newID
        isHeld = true
        return true
    }

    public func release() {
        guard isHeld else { return }
        IOPMAssertionRelease(id)
        id = IOPMAssertionID(0)
        isHeld = false
    }

    deinit { release() }
}
