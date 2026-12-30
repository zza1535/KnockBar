import SwiftUI

/// The practice diagram uses the same normalized regions as GestureEngine.
/// Only the vertical coordinate needs flipping for SwiftUI's top-left origin.
struct Plate: View {
    @ObservedObject var hub: Hub
    let tint: Color
    private var outline: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }
    private var inCorner: Bool {
        guard hub.settings.closeEnabled, let touch = hub.contact, touch.isFinger else { return false }
        return touch.x >= 1 - GestureEngine.cornerWidth && touch.y >= 1 - GestureEngine.cornerHeight
    }
    private var seeking: Bool {
        if case .playback? = hub.practiceResult { return true }
        return false
    }
    private var adjustingKeyboard: Bool {
        if case .keyboard? = hub.practiceResult { return true }
        return false
    }
    private var slideHint: String {
        let side: String
        switch (hub.settings.brightnessEnabled, hub.settings.volumeEnabled) {
        case (true, true): side = "两侧"
        case (true, false): side = "左侧"
        case (false, true): side = "右侧"
        case (false, false):
            return hub.settings.keyboardEnabled ? "沿左右两边同时上下滑动" : "沿底边横滑调节进度"
        }
        return hub.settings.seekEnabled ? "沿\(side)竖滑，沿底边横滑" : "单指沿\(side)上下滑动"
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let strip = hub.settings.edgeWidth * width
            let bottom = hub.settings.edgeWidth * height
            let cornerWidth = GestureEngine.cornerWidth * width
            let cornerHeight = hub.settings.closeEnabled ? GestureEngine.cornerHeight * height : 0
            ZStack {
                edge(active: hub.settings.brightnessEnabled || hub.settings.keyboardEnabled)
                    .frame(width: strip, height: height)
                    .position(x: strip / 2, y: height / 2)
                edge(active: hub.settings.volumeEnabled || hub.settings.keyboardEnabled)
                    .frame(width: strip, height: height - cornerHeight)
                    .position(x: width - strip / 2, y: (height + cornerHeight) / 2)
                edge(active: hub.settings.seekEnabled, horizontal: true)
                    .frame(width: width - 2 * strip, height: bottom)
                    .position(x: width / 2, y: height - bottom / 2)
                if hub.settings.closeEnabled {
                    corner.frame(width: cornerWidth, height: cornerHeight)
                        .position(x: width - cornerWidth / 2, y: cornerHeight / 2)
                }
                VStack(spacing: 10) {
                    HStack(spacing: 9) {
                        meter("屏幕亮度", "sun.max", value: hub.demoBrightness,
                              enabled: hub.settings.brightnessEnabled,
                              active: hub.practiceResult == .brightness(hub.demoBrightness))
                        meter("键盘亮度", "keyboard", value: hub.demoKeyboard,
                              enabled: hub.settings.keyboardEnabled, active: adjustingKeyboard)
                        meter("音量", "speaker.wave.2", value: hub.demoVolume,
                              enabled: hub.settings.volumeEnabled,
                              active: hub.practiceResult == .volume(hub.demoVolume))
                    }
                    if hub.settings.seekEnabled {
                        PlaybackTimeline(elapsed: hub.demoElapsed, duration: hub.demoDuration,
                                         tint: tint, thickness: 3)
                            .frame(width: 154)
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(seeking ? tint : .primary)
                    } else {
                        Text("播放进度调节已关闭")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    status.font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                }
                .position(x: width / 2, y: (height - bottom) / 2)
                if let touch = hub.contact {
                    marker(pressure: touch.pressure)
                        .position(x: touch.x * width, y: (1 - touch.y) * height)
                    if let other = touch.second {
                        marker(pressure: other.pressure)
                            .position(x: other.x * width, y: (1 - other.y) * height)
                    }
                }
            }
            .frame(width: width, height: height)
            .clipShape(outline)
            .overlay(outline.strokeBorder(.primary, lineWidth: 1.65))
        }
        .frame(height: 148)
        .contentShape(Rectangle())
    }

    private func marker(pressure: Double) -> some View {
        let diameter = 15 + 12 * min(1, pressure / hub.settings.closePressure)
        return Circle().fill(tint.opacity(0.18))
            .overlay(Circle().strokeBorder(tint, lineWidth: 1.6))
            .overlay(Circle().fill(tint).frame(width: 5, height: 5))
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
    }

    private func edge(active: Bool, horizontal: Bool = false) -> some View {
        Rectangle()
            .fill(tint.opacity((horizontal ? seeking : adjustingKeyboard) ? 0.24 : 0.11))
            .overlay {
                Path { path in
                    path.move(to: CGPoint(x: 3, y: 0))
                    path.addLine(to: CGPoint(x: 3, y: 36))
                    for y: CGFloat in [0, 36] {
                        let endpoint = y == 0 ? 4.0 : 32.0
                        path.move(to: CGPoint(x: 0, y: endpoint))
                        path.addLine(to: CGPoint(x: 3, y: y))
                        path.addLine(to: CGPoint(x: 6, y: endpoint))
                    }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .frame(width: 6, height: 36)
                .rotationEffect(.degrees(horizontal ? 90 : 0))
                .offset(y: horizontal ? (hub.settings.edgeWidth < 0.06 ? -2.5 : -1) : 0)
            }
            .opacity(active ? 1 : 0.18)
            .accessibilityHidden(true)
    }

    private var corner: some View {
        let pressed = inCorner || hub.practiceResult == .closed
        return Rectangle()
            .fill(tint.opacity(pressed ? 0.32 : 0.15))
            .overlay {
                Image(systemName: hub.practiceResult == .closed ? "checkmark" : "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
    }

    private func meter(_ title: String, _ icon: String, value: Double,
                       enabled: Bool, active: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium))
                .frame(height: 20)
            Text(enabled ? "\(Int((value * 100).rounded()))%" : "已关")
                .font(.system(size: 19, weight: .semibold, design: .rounded))
                .monospacedDigit()
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.23))
                Capsule().fill(tint).frame(width: enabled ? 50 * value : 0)
            }
            .frame(width: 50, height: 3)
        }
        .frame(width: 54)
        .foregroundStyle(active ? tint : .primary)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(enabled ? "\(Int((value * 100).rounded()))%" : "已关闭")
    }

    @ViewBuilder private var status: some View {
        if hub.practiceResult == .closed {
            Text("已识别关窗手势").foregroundStyle(tint)
        } else if adjustingKeyboard {
            Text("正在模拟调节键盘亮度").foregroundStyle(tint)
        } else if hub.contact?.isPair == true {
            Text("两指同时上滑或下滑").foregroundStyle(tint)
        } else if inCorner {
            Text("保持重按 0.25 秒").foregroundStyle(tint)
        } else if seeking {
            let jump = hub.practiceJump
            Text(jump == 0 ? "已回到起点" : (jump > 0 ? "快进 " : "快退 ") + "\(abs(jump)) 秒 · 快滑跳得更远")
                .monospacedDigit().foregroundStyle(tint)
        } else if !hub.settings.seekEnabled && !hub.settings.volumeEnabled &&
                    !hub.settings.brightnessEnabled && !hub.settings.keyboardEnabled {
            Text(hub.settings.closeEnabled ? "在右上角重按 0.25 秒" : "请先启用手势")
        } else {
            Text(slideHint).foregroundStyle(.secondary)
        }
    }
}
