import Foundation
import VigilCore

let version = "0.1.0"

let usage = """
vigil \(version) — 合上盖子，Mac 继续跑

用法:
  vigil status                     现在合盖会不会睡，以及为什么
  vigil daemon [选项]              前台守护（由 launchd / brew services 拉起）
  vigil version

daemon 选项:
  --mode assert|force              默认 assert
  --battery-floor N                force 模式下低于 N% 就放手，默认 30

两种模式:
  assert   IOKit 的 PreventSystemSleep。不干预外接显示器。
           但 macOS 规定它只在接电源时有效 —— 电池上合盖照睡。
  force    pmset disablesleep。电池上也拦得住，需要 root。
           代价是系统不处理合盖事件，外接显示器会黑。

安装成开机自启:
  sudo brew services start vigil
"""

// 手写参数解析：四个子命令不值得为它引一个依赖包。
var args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "status"

func flag(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

switch command {
case "status", "-s", "--status":
    print(StatusRenderer.render(Power.currentStatus()))

case "daemon":
    let modeText = flag("--mode") ?? "assert"
    guard let mode = Mode(rawValue: modeText) else {
        FileHandle.standardError.write(
            Data("未知模式 '\(modeText)'，只能是 assert 或 force\n".utf8))
        exit(2)
    }

    let floorText = flag("--battery-floor") ?? "30"
    guard let floor = Int(floorText), (0...100).contains(floor) else {
        FileHandle.standardError.write(
            Data("--battery-floor 要是 0-100 的整数，收到 '\(floorText)'\n".utf8))
        exit(2)
    }

    Supervisor(policy: Policy(mode: mode, batteryFloor: floor)).run()

case "version", "-v", "--version":
    print(version)

case "help", "-h", "--help":
    print(usage)

default:
    FileHandle.standardError.write(Data("未知命令 '\(command)'\n\n\(usage)\n".utf8))
    exit(2)
}
