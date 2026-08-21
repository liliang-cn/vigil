# vigil

合上盖子，Mac 继续跑 —— 并且在守不住的时候**明确告诉你守不住**。

```
brew install liliang-cn/tap/vigil
sudo brew services start vigil
```

## 它解决什么

把 MacBook 当家里的服务器用：合盖之后 SSH 还在、跑着的虚拟机不挂起。

`caffeinate -s` 也能做到这件事，但它有个要命的毛病 —— **拔掉电源它就默默失效**。
macOS 规定 `PreventSystemSleep` 只在接电源时有效，电池供电时系统直接忽略。
于是你以为合盖还在跑，实际早就睡了，而且没有任何东西提示过你。

`vigil status` 存在的全部理由就是回答这一个问题：

```
$ vigil status
守护      生效中 · vigil
电源      接电源 · 100%
盖子      合上
外接屏    无

合盖不会休眠。
```

拔掉电源之后：

```
$ vigil status
守护      已失效 · vigil（见下）
电源      电池 · 67% · 剩约 3h20m
盖子      打开
外接屏    无

⚠️  现在合盖会休眠。
macOS 在电池供电时忽略 PreventSystemSleep —— assertion 还持有着，但系统不认。
插上电源即可恢复；要在电池上也守住，只能用 force 模式（外接屏会黑）。
```

它报的是**系统的现状**而不是自己的意图：别的程序（比如 `caffeinate`）在守着时，
`vigil status` 会照实把它列出来，而不是只看自己那一份就说「会休眠」。

## 两种模式，差别在代价

| | assert（默认） | force |
|---|---|---|
| 手段 | IOKit `PreventSystemSleep` | `pmset disablesleep` |
| 电池供电时 | **无效**（macOS 忽略） | 有效 |
| 外接显示器 | 正常 | **会黑** |
| 需要 root | 否 | 是 |

`force` 让系统压根不处理合盖事件，于是 clamshell 模式不发生，外接显示器拿不到
重新配置。这是实测的代价，不是理论风险。默认不开。

开 `force` 时有一条护栏：电量跌破阈值（默认 30%）自动放手，宁可让它正常休眠，
也不要一路跑到耗尽后硬断电 —— 对跑在上面的 DRBD 之类来说，硬断比睡眠糟得多。

```sh
vigil daemon --mode force --battery-floor 40
```

## 用法

```
vigil status                     现在合盖会不会睡，以及为什么
vigil daemon [--mode assert|force] [--battery-floor N]
vigil version
```

`daemon` 是前台运行的，由 launchd 负责保活 —— 不自己 fork。

```sh
brew services start vigil          # 登录后启动
sudo brew services start vigil     # 开机启动（LaunchDaemon），force 模式必须这个
```

退出时（含 `SIGTERM`）会释放 assertion 并把 `disablesleep` 放回去。
这一步不能省：带着 `disablesleep=1` 死掉的话，这台机器就再也不会休眠，
而且没有任何东西会告诉下一个人为什么。

## 从源码构建

```sh
make          # 本机
make test     # 18 个测试，全是纯函数，不需要真的拔电源
make universal
```

用 `swiftc` + Makefile，没有 SwiftPM，也没有任何外部依赖。
（不用 SPM 的原因写在 `Makefile` 顶部。）

决策逻辑在 `Sources/VigilCore/Policy.swift`，是一个纯函数：
`(电源, 电量, 盖子, 模式) → 该不该守 + 为什么`。IO 全在边缘，所以
「电池 15% 该不该放手」这种事不用真的拔电源就能测。

## 许可

MIT
