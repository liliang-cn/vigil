import Foundation

/// force 模式的实现：`pmset -a disablesleep`。
///
/// **这个开关有真实代价，不要当成「更强的 assertion」。** 它让系统压根不处理合盖
/// 事件，于是 clamshell 模式不发生，外接显示器拿不到重新配置而黑掉（实测过）。
/// 换来的是电池供电时也能拦住合盖睡眠 —— assertion 做不到这一点。
public enum SleepDisabler {

    public static var isRoot: Bool { geteuid() == 0 }

    /// 系统当前的 `SleepDisabled`。读的是 pmset 真正落盘的那份，不是我们以为的值。
    public static func isDisabled() -> Bool {
        let path = "/Library/Preferences/com.apple.PowerManagement.plist"
        guard
            let data = FileManager.default.contents(atPath: path),
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any],
            let system = plist["SystemPowerSettings"] as? [String: Any],
            let disabled = system["SleepDisabled"] as? Bool
        else { return false }
        return disabled
    }

    public enum Failure: Error, CustomStringConvertible {
        case needsRoot
        case pmsetFailed(status: Int32, output: String)

        public var description: String {
            switch self {
            case .needsRoot:
                return "force 模式要改系统级电源设置，需要 root。用 `sudo brew services start vigil`。"
            case .pmsetFailed(let status, let output):
                return "pmset 退出码 \(status)：\(output)"
            }
        }
    }

    public static func set(_ disabled: Bool) throws {
        guard isRoot else { throw Failure.needsRoot }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe

        try task.run()
        let out = String(
            data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        task.waitUntilExit()

        guard task.terminationStatus == 0 else {
            throw Failure.pmsetFailed(
                status: task.terminationStatus,
                output: out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// 退出时务必调用。
    ///
    /// 如果 vigil 带着 `disablesleep=1` 死掉，这台机器就**再也不会休眠**，而且没有任何
    /// 东西会提示你为什么 —— 下一个人只会看到一台永不入睡的 Mac 和一块黑掉的外接屏。
    public static func restoreQuietly() {
        guard isRoot, isDisabled() else { return }
        try? set(false)
    }
}
