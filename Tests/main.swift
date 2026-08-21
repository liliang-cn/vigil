import Foundation
import VigilCore

// 这一组测试是整个程序的核心断言：什么时候「守得住」，什么时候只是「以为守得住」。
// 全是纯函数，不需要真的拔电源。

T.suite("assert 模式") {
    let p = Policy(mode: .assert)

    T.test("接电源时生效") {
        T.eq(p.decide(PowerSnapshot(onAC: true, batteryPercent: 100)), .effective, "AC 决策")
    }

    // 这条对应 caffeinate 最大的毛病：拔了电源它默默失效，什么都不说。
    T.test("电池供电时无效，而且必须说得出理由") {
        guard case .ineffective(let reason) = p.decide(
            PowerSnapshot(onAC: false, batteryPercent: 90))
        else {
            T.expect(false, "电池供电时应当报告无效")
            return
        }
        T.expect(reason.contains("插上电源"), "理由里要告诉人怎么恢复，实际是：\(reason)")
    }

    T.test("电量再高也救不了 —— assert 模式在电池上就是不生效") {
        for pct in [1, 50, 99, 100] {
            T.expect(
                !p.decide(PowerSnapshot(onAC: false, batteryPercent: pct)).isEffective,
                "电池 \(pct)% 时不该报生效")
        }
    }
}

T.suite("force 模式") {
    let p = Policy(mode: .force, batteryFloor: 30)

    T.test("接电源时生效") {
        T.eq(p.decide(PowerSnapshot(onAC: true, batteryPercent: 100)), .effective, "AC 决策")
    }

    T.test("电池电量高于地板时照样守着") {
        T.expect(p.decide(PowerSnapshot(onAC: false, batteryPercent: 31)).isEffective, "31% 应生效")
        T.expect(p.decide(PowerSnapshot(onAC: false, batteryPercent: 80)).isEffective, "80% 应生效")
    }

    T.test("跌到地板就放手，宁可正常休眠也不要硬断电") {
        for pct in [30, 29, 5, 0] {
            guard case .released(let reason) = p.decide(
                PowerSnapshot(onAC: false, batteryPercent: pct))
            else {
                T.expect(false, "电池 \(pct)% 时应当放手")
                continue
            }
            T.expect(reason.contains("\(pct)%"), "放手的理由里要带上当前电量，实际是：\(reason)")
        }
    }

    // 边界写死，免得以后有人把 <= 改成 < 而没人发现。
    T.test("地板含等号：正好等于阈值就放手") {
        T.expect(!p.decide(PowerSnapshot(onAC: false, batteryPercent: 30)).isEffective, "30% 应放手")
        T.expect(p.decide(PowerSnapshot(onAC: false, batteryPercent: 31)).isEffective, "31% 应守着")
    }

    T.test("阈值可配") {
        let strict = Policy(mode: .force, batteryFloor: 60)
        T.expect(!strict.decide(PowerSnapshot(onAC: false, batteryPercent: 55)).isEffective, "55%")
        T.expect(strict.decide(PowerSnapshot(onAC: false, batteryPercent: 65)).isEffective, "65%")
    }

    // 放手是会让机器睡掉的那一边；读不到电量时不该往破坏性的方向倒。
    T.test("读不到电量时继续守着，不要悄悄放手") {
        T.eq(p.decide(PowerSnapshot(onAC: false, batteryPercent: nil)), .effective, "未知电量")
    }
}

T.suite("合盖到底安不安全") {
    func status(ac: Bool, held: Bool, disabled: Bool, ext: Int?) -> SystemStatus {
        SystemStatus(
            snapshot: PowerSnapshot(onAC: ac, batteryPercent: 80, lidClosed: false, externalDisplays: ext),
            sleepBlockers: held ? ["vigil"] : [], sleepDisabled: disabled)
    }

    T.test("接电源 + 持有 assertion → 安全") {
        T.expect(status(ac: true, held: true, disabled: false, ext: 0).lidCloseIsSafe, "")
    }

    // 这正是今天踩的坑：assertion 还在，人以为守着，实际系统根本不认。
    T.test("电池 + 持有 assertion → 不安全") {
        T.expect(!status(ac: false, held: true, disabled: false, ext: 0).lidCloseIsSafe, "")
    }

    T.test("force 模式在电池上也安全") {
        T.expect(status(ac: false, held: false, disabled: true, ext: 0).lidCloseIsSafe, "")
    }

    T.test("没开守护，但接了外接屏 + 电源 → 原生 clamshell，也安全") {
        T.expect(status(ac: true, held: false, disabled: false, ext: 1).lidCloseIsSafe, "")
    }

    T.test("没开守护、没有外接屏 → 不安全") {
        T.expect(!status(ac: true, held: false, disabled: false, ext: 0).lidCloseIsSafe, "")
    }

    // nil 是「读不到」不是「零块」。读不到时不能推断出原生 clamshell 成立。
    T.test("显示器读不到时，不能当成接了外接屏") {
        T.expect(!status(ac: true, held: false, disabled: false, ext: nil).lidCloseIsSafe, "")
    }
}

T.suite("状态输出") {
    T.test("电池 + 持有 assertion 时，必须明说现在会睡以及怎么恢复") {
        let out = StatusRenderer.render(
            SystemStatus(
                snapshot: PowerSnapshot(onAC: false, batteryPercent: 67, lidClosed: true, externalDisplays: 0),
                sleepBlockers: ["vigil"], sleepDisabled: false))
        T.expect(out.contains("会休眠"), "要说会睡")
        T.expect(out.contains("插上电源"), "要说怎么恢复")
    }

    T.test("读不到显示器时不能报成「无」") {
        let out = StatusRenderer.render(
            SystemStatus(
                snapshot: PowerSnapshot(onAC: true, batteryPercent: 100, lidClosed: false, externalDisplays: nil),
                sleepBlockers: ["vigil"], sleepDisabled: false))
        T.expect(out.contains("读不到"), "外接屏这一行应说读不到，实际输出：\n\(out)")
    }

    T.test("force 模式要把外接屏会黑这个代价写在脸上") {
        let out = StatusRenderer.render(
            SystemStatus(
                snapshot: PowerSnapshot(onAC: true, batteryPercent: 100, lidClosed: true, externalDisplays: 0),
                sleepBlockers: ["vigil"], sleepDisabled: true))
        T.expect(out.contains("外接屏会黑"), "force 模式要提示代价，实际输出：\n\(out)")
    }
}

T.finish()
