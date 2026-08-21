import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// assertion 的显示名。**必须是 ASCII** —— 带中文时 `pmset -g assertions` 会把这一栏
/// 渲染成空字符串，于是别人排查这台机器为什么不睡时，看到的是一个没有名字的 assertion。
public let vigilAssertionName = "vigil: keep running with lid closed"

extension Power {
    /// 谁在举 `PreventSystemSleep`。
    ///
    /// **刻意不只找 vigil 自己的。** 决定合盖会不会睡的是系统里有没有这个 assertion，
    /// 举的人是谁无所谓 —— 只报告自己那一份，就会在 caffeinate 或别的程序正守着时
    /// 信誓旦旦地说「会休眠」。status 要说的是现实。
    public static func sleepBlockers() -> [String] {
        var out: Unmanaged<CFDictionary>?
        guard
            IOPMCopyAssertionsByProcess(&out) == kIOReturnSuccess,
            let byProcess = out?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return [] }

        var names: [String] = []
        for (pid, assertions) in byProcess {
            for a in assertions {
                guard
                    let type = a[kIOPMAssertionTypeKey] as? String,
                    type == kIOPMAssertionTypePreventSystemSleep
                else { continue }
                let who = (a["Process Name"] as? String) ?? "pid \(pid)"
                if !names.contains(who) { names.append(who) }
            }
        }
        return names.sorted()
    }

    public static func currentStatus() -> SystemStatus {
        SystemStatus(
            snapshot: snapshot(),
            sleepBlockers: sleepBlockers(),
            sleepDisabled: SleepDisabler.isDisabled())
    }
}

/// 守护进程。前台运行 —— 由 launchd（`brew services`）负责保活，不自己 fork。
public final class Supervisor {
    private let policy: Policy
    private let assertion = PowerAssertion(name: vigilAssertionName)
    private var lastGuarding: Guarding?
    private var log: (String) -> Void

    public init(policy: Policy, log: @escaping (String) -> Void = Supervisor.stderrLog) {
        self.policy = policy
        self.log = log
    }

    public static func stderrLog(_ message: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        FileHandle.standardError.write(Data("\(ts)  \(message)\n".utf8))
    }

    public func run() -> Never {
        log("vigil 启动 · 模式 \(policy.mode.rawValue)"
            + (policy.mode == .force ? " · 电量地板 \(policy.batteryFloor)%" : ""))

        if policy.mode == .force && !SleepDisabler.isRoot {
            log("⚠️  force 模式需要 root，当前不是。降级为 assert 模式 —— "
                + "电池供电时将无法拦住合盖睡眠。")
        }

        installSignalHandlers()

        // 电源变化立刻触发，另外每 30 秒兜一次底：盖子状态和显示器接拔不在这个通知里。
        let source = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                Unmanaged<Supervisor>.fromOpaque(context).takeUnretainedValue().tick()
            },
            Unmanaged.passUnretained(self).toOpaque()
        )?.takeRetainedValue()

        if let source {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        } else {
            log("⚠️  订阅电源变化失败，改为纯轮询。")
        }

        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.tick()
        }

        tick()
        CFRunLoopRun()

        // CFRunLoopRun 只在被显式 stop 时返回，正常路径走不到这里。
        shutdown(reason: "运行循环退出")
    }

    // MARK: - 每次决策

    func tick() {
        let snapshot = Power.snapshot()
        let decision = policy.decide(snapshot)

        apply(decision, snapshot: snapshot)

        // 只在状态**变化**时记一行。否则每 30 秒一条，日志会淹掉真正的事件。
        if decision != lastGuarding {
            log(describe(decision, snapshot: snapshot))
            lastGuarding = decision
        }
    }

    private func apply(_ decision: Guarding, snapshot: PowerSnapshot) {
        switch decision {
        case .effective, .ineffective:
            // 电池上 assertion 不生效，但仍然持有着 —— 一插上电源就立刻恢复，
            // 不用等下一次 tick。
            if !assertion.hold() {
                log("⚠️  IOPMAssertionCreateWithName 失败")
            }
            if policy.mode == .force, SleepDisabler.isRoot, !SleepDisabler.isDisabled() {
                do { try SleepDisabler.set(true) } catch { log("⚠️  \(error)") }
            }

        case .released:
            assertion.release()
            if policy.mode == .force, SleepDisabler.isRoot, SleepDisabler.isDisabled() {
                do { try SleepDisabler.set(false) } catch { log("⚠️  \(error)") }
            }
        }
    }

    private func describe(_ decision: Guarding, snapshot: PowerSnapshot) -> String {
        let power = snapshot.onAC ? "AC" : "电池"
            + (snapshot.batteryPercent.map { " \($0)%" } ?? "")
        switch decision {
        case .effective:
            return "[\(power)] 守护生效，合盖不会休眠。"
        case .ineffective(let reason):
            return "[\(power)] ⚠️  守护已失效：\(reason)"
        case .released(let reason):
            return "[\(power)] 主动放手：\(reason)"
        }
    }

    // MARK: - 退出

    private var signalSources: [DispatchSourceSignal] = []

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)  // 交给 DispatchSource，别让默认行为先把进程杀了
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                self?.shutdown(reason: "收到信号 \(sig)")
            }
            src.resume()
            signalSources.append(src)
        }
    }

    /// 退出前必须把 `disablesleep` 放回去。带着它死掉，这台机器就再也不会休眠，
    /// 而且没有任何东西会告诉下一个人为什么。
    private func shutdown(reason: String) -> Never {
        log("退出（\(reason)）")
        assertion.release()
        if policy.mode == .force {
            SleepDisabler.restoreQuietly()
        }
        exit(0)
    }
}
