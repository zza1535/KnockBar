import SwiftUI
import AppKit

enum MediaClock {
    static func text(_ seconds: Double) -> String {
        guard seconds.isFinite, let total = Int(exactly: max(0, seconds).rounded(.down)) else {
            return "–:––"
        }
        func twoDigits(_ number: Int) -> String { number < 10 ? "0\(number)" : String(number) }
        let minutes = total / 60
        let secondsPart = twoDigits(total % 60)
        if minutes < 60 { return "\(minutes):\(secondsPart)" }
        return "\(minutes / 60):\(twoDigits(minutes % 60)):\(secondsPart)"
    }
}

/// The HUD and practice panel both display elapsed time on the left.
struct PlaybackTimeline: View {
    let elapsed: Double
    let duration: Double
    let tint: Color
    let thickness: CGFloat

    private var fraction: Double {
        guard elapsed.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(max(elapsed / duration, 0), 1)
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(MediaClock.text(elapsed))
            GeometryReader { geometry in
                let progress = geometry.size.width * fraction
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.14))
                    Capsule().fill(tint).frame(width: progress)
                    Circle().fill(tint)
                        .frame(width: thickness + 4, height: thickness + 4)
                        .offset(x: progress - (thickness + 4) / 2)
                }
                .frame(width: geometry.size.width, height: thickness)
            }
            .frame(height: thickness)
            Text(MediaClock.text(duration)).foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(MediaClock.text(elapsed)) / \(MediaClock.text(duration))")
    }
}

@MainActor
final class Overlay {
    private var panel: NSPanel?
    private var display = FeedbackDisplay()
    private var pendingDismissal: Task<Void, Never>?

    func show(_ result: Feedback) {
        display.value = result
        if panel == nil {
            let box = NSPanel(contentRect: CGRect(x: 0,y: 0,width: 300,height: 76),
                              styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: true)
            box.isFloatingPanel = true
            box.level = .statusBar
            box.isReleasedWhenClosed = false
            box.backgroundColor = .clear
            box.isOpaque = false
            box.hasShadow = false
            box.hidesOnDeactivate = false
            box.ignoresMouseEvents = true
            box.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle,.transient]
            box.contentView = NSHostingView(rootView: FeedbackPlate(display: display))
            panel = box
        }
        guard let box = panel else { return }
        if !box.isVisible {
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
            guard let screen else { return }
            let area = screen.visibleFrame
            box.setFrameOrigin(NSPoint(x: round(area.midX - 150),y: round(area.minY + 34)))
            box.orderFrontRegardless()
        }
        pendingDismissal?.cancel()
        var delay: Int = 950
        if case .issue = result { delay = 3000 }
        pendingDismissal = Task { [weak box] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            if !Task.isCancelled { box?.orderOut(nil) }
        }
    }

    func hide() {
        pendingDismissal?.cancel()
        panel?.orderOut(nil)
    }
}

@MainActor
private final class FeedbackDisplay: ObservableObject {
    @Published var value: Feedback = .brightness(0.5)
}

private struct FeedbackPlate: View {
    @ObservedObject var display: FeedbackDisplay
    @Environment(\.colorScheme) private var scheme
    private var tint: Color {
        scheme == .dark ? Color(red:0.25,green:0.90,blue:0.91)
                        : Color(red:0,green:0.49,blue:0.59)
    }
    var body: some View {
        Group {
            switch display.value {
            case .brightness(let n):
                meter(n, icon: "sun.max.fill", label: "屏幕亮度", color: tint)
            case .keyboard(let n):
                meter(n, icon: "keyboard.fill", label: "键盘亮度", color: tint)
            case .volume(let n):
                meter(n, icon: n == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                      label: "系统音量", color: tint)
            case .playback(let elapsed, let duration):
                HStack(spacing: 10) {
                    Image(systemName: "play.rectangle").font(.system(size: 16))
                        .accessibilityHidden(true)
                    PlaybackTimeline(elapsed: elapsed, duration: duration, tint: tint, thickness: 5)
                }
                .frame(width: 234)
            case .skip(let seconds):
                Label(seconds == 0 ? "保持当前进度" : (seconds > 0 ? "快进 " : "快退 ") + "\(Int(abs(seconds))) 秒",
                      systemImage: seconds == 0 ? "play.rectangle" : (seconds > 0 ? "goforward" : "gobackward"))
                    .monospacedDigit()
            case .closed:
                Label("已请求关闭窗口", systemImage: "checkmark.circle")
            case .gestureState(let enabled):
                Label(enabled ? "触控板手势已开启" : "触控板手势已暂停",
                      systemImage: enabled ? "hand.draw.fill" : "pause.circle")
            case .issue(let text):
                HStack(spacing: 9) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text(text).lineLimit(2).minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 244)
            }
        }
        .foregroundStyle(.primary)
        .font(.system(size: 13, weight: .semibold, design:.rounded))
        .padding(.horizontal, 16).frame(minHeight: 46)
        .background(MenuMaterial().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.15)))
        .shadow(color: .black.opacity(0.19),radius: 6,y: 3)
        .frame(width: 300,height: 76)
    }

    private func meter(_ value: Double, icon: String, label: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 16)).frame(width: 20)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.14))
                Capsule().fill(color).frame(width: 132 * min(max(0, value),1))
            }.frame(width: 132,height: 6)
            Text("\(Int((value * 100).rounded()))%").monospacedDigit().frame(width: 40,alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(Int(value * 100))%")
    }
}

private struct MenuMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
