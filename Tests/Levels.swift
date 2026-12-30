import Foundation

// This probe only reads the panel, keyboard backlight and default output, with no
// accessibility request, window operation, mute change or level adjustment.
@main
struct Levels {
    @MainActor
    static func main() {
        let actions = SystemActions()
        for delta in [Double.nan, .infinity, -.infinity] {
            guard case .failure(.keyboardBrightness) = actions.adjustKeyboardBrightness(by: delta)
            else { preconditionFailure("Non-finite keyboard input should be rejected") }
        }
        let levels = [("内置屏幕亮度", actions.adjustBrightness(by: 0)),
                      ("内置键盘亮度", actions.adjustKeyboardBrightness(by: 0)),
                      ("默认输出有效音量", actions.adjustVolume(by: 0))]
        for (name, result) in levels {
            switch result {
            case .success(let value):
                precondition((0...1).contains(value))
                print("\(name) \(String(format: "%.1f%%", value * 100))")
            case .failure(let error):
                print("\(name) 不可用，\(error.localizedDescription)")
            }
        }
    }
}
