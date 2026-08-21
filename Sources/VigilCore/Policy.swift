import Foundation

/// 两种守护方式。差别不在强度，在**代价**。
public enum Mode: String, Codable, Sendable, CaseIterable {
    /// IOKit 的 `PreventSystemSleep` assertion。
    /// 不干预 clamshell 的显示切换，外接显示器照常工作。
    /// **但 macOS 规定它只在接电源时有效** —— 电池供电时系统直接忽略，合盖照睡。
    case assert

    /// `pmset disablesleep 1`。电池供电时也拦得住，代价是系统压根不处理合盖事件，
    /// 外接显示器因此拿不到重新配置而黑掉（实测）。需要 root。
    case force
}

/// 某一时刻的电源与机身状态。字段可空是因为有些量在无用户会话的 daemon 里读不到，
/// 读不到就该说读不到，而不是编一个默认值。
public struct PowerSnapshot: Equatable, Sendable {
    public let onAC: Bool
    /// nil 表示这台机器没有电池。
    public let batteryPercent: Int?
    /// nil 表示读不到（非笔记本，或 IORegistry 里没有这个键）。
    public let lidClosed: Bool?
    /// nil 表示读不到 —— LaunchDaemon 没有窗口服务器连接时就是这样。
    public let externalDisplays: Int?
    /// 剩余分钟数，nil 表示系统还在估算或不适用。
    public let minutesRemaining: Int?

    public init(
        onAC: Bool,
        batteryPercent: Int? = nil,
        lidClosed: Bool? = nil,
        externalDisplays: Int? = nil,
        minutesRemaining: Int? = nil
    ) {
        self.onAC = onAC
        self.batteryPercent = batteryPercent
        self.lidClosed = lidClosed
        self.externalDisplays = externalDisplays
        self.minutesRemaining = minutesRemaining
    }
}

/// 决策结果。
///
/// `ineffective` 是这整个程序存在的理由：`caffeinate -s` 在这种情况下**什么都不说**，
/// 于是你以为合盖还在跑，实际早就睡了。把「持有了但系统不认」和「真的生效」分成
/// 两个状态，就是为了让它说得出口。
public enum Guarding: Equatable, Sendable {
    /// 守护生效，合盖不会睡。
    case effective
    /// 已经尽力（assertion 还持有着），但系统在当前条件下不认。
    case ineffective(reason: String)
    /// 主动放手，并且有明确理由。
    case released(reason: String)

    public var isEffective: Bool { self == .effective }
}

/// 纯函数决策。不碰 IOKit、不读文件、不看时钟 —— 所以「电池 15% 该不该放手」
/// 这类逻辑不需要真的拔电源就能测。
public struct Policy: Sendable {
    public let mode: Mode
    /// force 模式下的电量地板。低于它就放手，宁可让它正常休眠，
    /// 也不要一路跑到电量耗尽硬断电 —— 对 sds-a 上的 DRBD 来说硬断比睡眠糟得多。
    public let batteryFloor: Int

    public init(mode: Mode, batteryFloor: Int = 30) {
        self.mode = mode
        self.batteryFloor = batteryFloor
    }

    public func decide(_ s: PowerSnapshot) -> Guarding {
        if s.onAC { return .effective }

        switch mode {
        case .assert:
            return .ineffective(
                reason: "电池供电时 macOS 忽略 PreventSystemSleep。插上电源即可恢复。")

        case .force:
            guard let pct = s.batteryPercent else {
                // 没有电池却又不在 AC 上，是个说不通的状态。宁可继续守着也不要
                // 悄悄放手 —— 放手是会让机器睡掉的，那才是有破坏性的一边。
                return .effective
            }
            if pct <= batteryFloor {
                return .released(
                    reason: "电池 \(pct)% 已跌到阈值 \(batteryFloor)% 以下，放手以免耗尽后硬断电。")
            }
            return .effective
        }
    }
}
