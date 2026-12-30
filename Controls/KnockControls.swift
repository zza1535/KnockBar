import AppIntents
import WidgetKit
import SwiftUI

@main
struct KnockControls: WidgetBundle {
    var body: some Widget { GestureControl() }
}

struct GestureControl: ControlWidget {
    struct Provider: ControlValueProvider {
        var previewValue: Bool { true }
        func currentValue() async throws -> Bool {
            // During an upgrade the extension can start before the host.
            // Let the host publish the saved preference before caching off.
            for _ in 0..<12 {
                if let enabled = GestureIndicator.read() { return enabled }
                try await Task.sleep(for: .milliseconds(50))
            }
            return GestureIndicator.read() ?? false
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: GestureIndicator.kind, provider: Provider()) { enabled in
            ControlWidgetToggle("触控板手势", isOn: enabled, action: ApplyGestureState()) { active in
                Label(active ? "已开启" : "已暂停", systemImage: "hand.draw")
            }.tint(.teal)
        }
        .displayName("触控板手势")
        .description("暂停或恢复轻叩的屏幕亮度、键盘亮度、音量、播放进度和关窗手势，保留各项设置。")
    }
}
