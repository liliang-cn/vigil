import Foundation

/// `vigil status` 报告的**实际**系统状态。
///
/// 刻意不读配置文件：配置说的是意图，这里要说的是现实。守护有没有真的立住，
/// 只能从 assertion 和 pmset 的落盘值上看，问配置是问不出来的。
public struct SystemStatus: Equatable, Sendable {
    public let snapshot: PowerSnapshot
    /// 系统里所有举着 `PreventSystemSleep` 的进程名。不限于 vigil 自己 ——
    /// 合盖会不会睡取决于这个 assertion 存不存在，不取决于是谁举的。
    public let sleepBlockers: [String]
    /// 系统的 `SleepDisabled`（force 模式的痕迹）。
    public let sleepDisabled: Bool

    public var assertionHeld: Bool { !sleepBlockers.isEmpty }
    public var heldByVigil: Bool { sleepBlockers.contains { $0.localizedCaseInsensitiveContains("vigil") } }

    public init(snapshot: PowerSnapshot, sleepBlockers: [String], sleepDisabled: Bool) {
        self.snapshot = snapshot
        self.sleepBlockers = sleepBlockers
        self.sleepDisabled = sleepDisabled
    }

    /// 合盖到底会不会睡。这是整个程序要回答的那一个问题。
    public var lidCloseIsSafe: Bool {
        if sleepDisabled { return true }
        if assertionHeld && snapshot.onAC { return true }
        // 没有守护时，接了外接显示器且在 AC 上，macOS 原生的 clamshell 模式也不会睡。
        if let ext = snapshot.externalDisplays, ext > 0, snapshot.onAC { return true }
        return false
    }
}

public enum StatusRenderer {

    public static func render(_ s: SystemStatus) -> String {
        var lines: [String] = []

        lines.append(row("守护", guardLine(s)))
        lines.append(row("电源", powerLine(s.snapshot)))
        lines.append(row("盖子", lidLine(s.snapshot)))
        lines.append(row("外接屏", displayLine(s.snapshot)))
        lines.append("")
        lines.append(verdict(s))

        return lines.joined(separator: "\n")
    }

    // MARK: - 各行

    private static func guardLine(_ s: SystemStatus) -> String {
        if s.sleepDisabled {
            return "force 模式（pmset disablesleep）—— 外接屏会黑，这是它的代价"
        }
        if s.assertionHeld {
            // 把举 assertion 的进程报出来。今天这台机器上是 caffeinate 在守着，
            // 不写出来的话「生效中」三个字会让人以为是 vigil 干的。
            let who = s.sleepBlockers.joined(separator: ", ")
            return s.snapshot.onAC
                ? "生效中 · \(who)"
                : "已失效 · \(who)（见下）"
        }
        return "未开启"
    }

    private static func powerLine(_ p: PowerSnapshot) -> String {
        var parts = [p.onAC ? "接电源" : "电池"]
        if let pct = p.batteryPercent { parts.append("\(pct)%") }
        if let m = p.minutesRemaining { parts.append("剩约 \(m / 60)h\(m % 60)m") }
        return parts.joined(separator: " · ")
    }

    private static func lidLine(_ p: PowerSnapshot) -> String {
        guard let closed = p.lidClosed else { return "读不到" }
        return closed ? "合上" : "打开"
    }

    private static func displayLine(_ p: PowerSnapshot) -> String {
        // nil 和 0 必须说成不同的话，否则 daemon 里读不到会被当成「没接」。
        guard let n = p.externalDisplays else { return "读不到（无窗口服务器会话时正常）" }
        return n == 0 ? "无" : "\(n) 块"
    }

    // MARK: - 结论

    private static func verdict(_ s: SystemStatus) -> String {
        if s.lidCloseIsSafe {
            if !s.assertionHeld && !s.sleepDisabled {
                return "合盖不会休眠 —— 靠的是 macOS 原生 clamshell（接了外接屏 + 电源）。\n"
                    + "拔掉外接屏这条就不成立了，开 vigil 才稳。"
            }
            return "合盖不会休眠。"
        }

        if s.assertionHeld && !s.snapshot.onAC {
            return "⚠️  现在合盖会休眠。\n"
                + "macOS 在电池供电时忽略 PreventSystemSleep —— assertion 还持有着，但系统不认。\n"
                + "插上电源即可恢复；要在电池上也守住，只能用 force 模式（外接屏会黑）。"
        }

        return "⚠️  现在合盖会休眠。\n"
            + "开启守护：`sudo brew services start vigil`"
    }

    // MARK: - 排版

    private static func row(_ label: String, _ value: String) -> String {
        // 中文按两个宽度算，否则对不齐。
        let width = label.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
        let pad = String(repeating: " ", count: max(0, 10 - width))
        return "\(label)\(pad)\(value)"
    }
}
