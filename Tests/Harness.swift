import Foundation

/// 三十行的测试框架。
///
/// 用它而不是 swift-testing / XCTest，是因为这台机器的 CommandLineTools 里 SwiftPM
/// 坏了（见 Makefile 顶部），而不走 SPM 就没法方便地链接测试框架。零依赖换来的是
/// `make test` 在任何一台装了 swiftc 的 Mac 上都能跑。
enum T {
    nonisolated(unsafe) static var passed = 0
    nonisolated(unsafe) static var failures: [String] = []
    nonisolated(unsafe) private static var currentSuite = ""

    static func suite(_ name: String, _ body: () -> Void) {
        currentSuite = name
        print("\n\(name)")
        body()
    }

    static func test(_ name: String, _ body: () -> Void) {
        let before = failures.count
        body()
        if failures.count == before {
            passed += 1
            print("  ✓ \(name)")
        } else {
            print("  ✗ \(name)")
        }
    }

    static func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
        if !condition { failures.append("[\(currentSuite)] \(message())") }
    }

    static func eq<V: Equatable>(_ actual: V, _ expected: V, _ what: String) {
        if actual != expected {
            failures.append("[\(currentSuite)] \(what)：期望 \(expected)，实际 \(actual)")
        }
    }

    static func finish() -> Never {
        print("\n\(passed) 通过，\(failures.count) 失败")
        for f in failures { print("  ✗ \(f)") }
        exit(failures.isEmpty ? 0 : 1)
    }
}
