import AppIntents
import Foundation

// Opt-in test only. Exercise the real WidgetKit branch in a different
// sandboxed process, then return the running app to its original state.
@main enum WidgetTests {
    @MainActor static func main() async {
        guard let initial = GestureIndicator.read() else {
            print("请先启动轻叩。")
            exit(2)
        }
        let action = ApplyGestureState()
        var failed = false
        // Repeat each explicit state. A duplicate must never invert the switch.
        for target in [!initial, !initial, initial, initial] {
            do {
                action.value = target
                _ = try await action.perform()
                if GestureIndicator.read() != target {
                    print("手势总开关状态不符，期望为",target ? "开启" : "关闭")
                    failed = true
                }
            } catch {
                print("开关请求失败", error)
                failed = true
            }
        }
        guard GestureIndicator.read() == initial else {
            print("未能恢复原设置，原状态为",initial ? "开启" : "关闭")
            exit(3)
        }
        if failed { print("开关测试失败，已恢复原设置"); exit(1) }
        print("控件与轻叩手势总开关同步成功，重复设置未反转状态，已恢复原设置")
    }
}
