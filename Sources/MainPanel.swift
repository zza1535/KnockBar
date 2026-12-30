import SwiftUI

struct MainPanel: View {
    static let width: CGFloat = 302
    @ObservedObject var hub: Hub
    let done: () -> Void
    var viewportHeight: CGFloat? = nil
    @Environment(\.colorScheme) private var scheme
    @State var showVideoSetup = false
    @State var showPermissions = false

    private var ink: Color {
        scheme == .dark ? Color(red: 0.25, green: 0.90, blue: 0.91)
                        : Color(red: 0, green: 0.49, blue: 0.59)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if (showVideoSetup || showPermissions) && !hub.practicing {
                    Button { showVideoSetup = false; showPermissions = false } label: {
                        Label("返回", systemImage: "chevron.left")
                    }
                    .keyboardShortcut("[", modifiers: .command)
                }
                Text(hub.practicing ? "试用手势" : (showVideoSetup ? "视频进度" : showPermissions ? "权限详情" : "手势设置"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("完成", action: done).keyboardShortcut(.cancelAction)
            }
            if viewportHeight != nil {
                ViewThatFits(in: .vertical) {
                    page.fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical) {
                        page.frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .id(showVideoSetup ? "video" : showPermissions ? "permissions" : "main")
                }
            } else {
                page.fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .font(.system(size: 13))
        .tint(ink)
        .padding(.horizontal, 17)
        .padding(.vertical, 15)
        .frame(width: Self.width, height: viewportHeight, alignment: .topLeading)
    }

    @ViewBuilder private var page: some View {
        if hub.practicing { practice }
        else if showVideoSetup { VideoSetup(hub: hub, access: hub.permissions) }
        else if showPermissions {
            PermissionPanel(access: hub.permissions, manageWindows: hub.requestPermission) {
                showPermissions = false
                showVideoSetup = true
            }
        }
        else { settings }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            tuning("边缘宽度", "各边 \(Int((hub.settings.edgeWidth * 100).rounded()))%",
                   $hub.settings.edgeWidth, 0.04...0.15, step: 0.01)
            tuning("滑动灵敏度", String(format: "%.1f×", hub.settings.sensitivity),
                   $hub.settings.sensitivity, 0.5...2, step: 0.1)
            VStack(alignment: .leading, spacing: 5) {
                tuning("关窗压力阈值", String(Int(hub.settings.closePressure)),
                       $hub.settings.closePressure, 180...500, step: 10)
                Text("数值越大，关窗时需要的力度越大。可在「试用手势」中查看自己的按压峰值。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Toggle("震动反馈", isOn: $hub.hapticsEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("调节屏幕亮度、键盘亮度、音量或播放进度时提供触控板反馈")
                HStack {
                    Text("震感强度")
                    Spacer()
                    Picker("震感强度", selection: Binding(
                        get: { hub.strength }, set: { hub.selectStrength($0) })) {
                        Text("轻").tag(HapticStrength.light)
                        Text("中").tag(HapticStrength.medium)
                        Text("强").tag(HapticStrength.strong)
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    .frame(width:166).controlSize(.regular)
                    .accessibilityLabel("震感强度")
                }
                .disabled(!hub.hapticsEnabled || (hub.state == .active && !hub.supportsHapticStrength))
                if hub.state == .active && !hub.supportsHapticStrength {
                    Text("当前触控板只能使用系统默认触感。")
                        .font(.system(size:11.5)).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Toggle("显示调节提示", isOn: $hub.feedbackEnabled)
                    .help("调节时显示屏幕亮度、键盘亮度、音量或播放进度")
                Spacer(minLength: 8)
                Toggle("常驻菜单栏", isOn: $hub.showMenuBarIcon)
                    .accessibilityIdentifier("KnockBarMenuBarVisibility")
                    .help("关闭设置后隐藏图标。手势继续运行，双击轻叩可重新打开菜单。")
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            Text(hub.showMenuBarIcon ? "点按菜单栏中的触控板图标即可打开轻叩。"
                : "收起设置后隐藏图标，双击「轻叩」可再打开菜单。")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("视频进度")
                Spacer()
                Button("设置…") { showVideoSetup = true }
                    .help("设置浏览器权限和哔哩哔哩的快进、快退时长")
            }
            PermissionSwitch(access: hub.permissions, details: { showPermissions = true })
            if #available(macOS 27, *) {
                NativeControlHelp()
            } else if #available(macOS 26, *) { ControlHelp() }
            Divider()
            HStack {
                Text("更改立即生效").font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认", action: reset)
                    .help("恢复默认宽度、灵敏度、关窗力度、触感、调节提示和哔哩哔哩的快进时长")
            }
        }
    }

    private func tuning(_ name: String, _ number: String, _ value: Binding<Double>,
                        _ range: ClosedRange<Double>, step: Double) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(name)
                Spacer()
                Text(number).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step) { Text(name) }
                .labelsHidden()
                .accessibilityValue(number)
        }
    }

    private func reset() {
        let defaults = GestureSettings()
        var updated = hub.settings
        updated.edgeWidth = defaults.edgeWidth
        updated.sensitivity = defaults.sensitivity
        updated.closePressure = defaults.closePressure
        hub.settings = updated
        hub.feedbackEnabled = true
        hub.hapticsEnabled = true
        hub.strength = .medium
        hub.biliStep = 5
    }

    private var practice: some View {
        VStack(spacing: 11) {
            Plate(hub: hub, tint: ink)
            HStack(spacing: 6) {
                Text("压力峰值").foregroundStyle(.secondary)
                Text(String(hub.peak))
                    .foregroundStyle(Double(hub.peak) >= hub.settings.closePressure ? ink : .primary)
                    .fontWeight(.semibold)
                Spacer()
                Text("关窗阈值").foregroundStyle(.secondary)
                Text(String(Int(hub.settings.closePressure))).fontWeight(.semibold)
            }
            .font(.system(size: 12).monospacedDigit())
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                if hub.settings.keyboardEnabled {
                    Text("左右边缘各放一指，同时上下滑动调节键盘亮度。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("试用时只模拟调节和关窗。按 Esc 退出试用。")
                Text("重按前请将鼠标指针移到图内，避免误点。")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@available(macOS 27, *)
private struct NativeControlHelp: View {
    @State private var pinned = false
    var body: some View {
        Text(pinned ? "控制中心的「触控板手势」可暂停或恢复所有手势。"
                    : "在「控制中心 → 编辑控制 → 轻叩」中添加「触控板手势」。")
            .font(.system(size:11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal:false,vertical:true)
            .task { pinned = await GestureControlHost.isPinned() }
    }
}

// The system's Open App control is available even when WidgetKit doesn't
// list third-party controls for a locally signed build.
private struct ControlHelp: View {
    private static let name = "轻叩手势.app"
    private static var installedURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").appendingPathComponent(name)
    }
    private static var isInstalled: Bool {
        Bundle(url: installedURL)?.bundleIdentifier == "local.knockbar.GestureSwitch"
    }
    @State private var installed = Self.isInstalled
    @State private var failure: String?

    var body: some View {
        Group {
            if installed {
                Text("在控制中心的「编辑控制」里添加「打开 App」，然后选择「轻叩手势」。")
            } else {
                HStack {
                    Text("将手势开关添加到控制中心")
                    Spacer()
                    Button("安装开关", action: install)
                        .help("把「轻叩手势」复制到个人的「应用程序」文件夹，然后可在控制中心中选择它。")
                }
                if let failure { Text(failure) }
            }
        }
        .font(.system(size:11.5))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal:false,vertical:true)
    }
    private func install() {
        let source = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").appendingPathComponent(Self.name)
        let target = Self.installedURL
        do {
            let files = FileManager.default
            try files.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            if !Self.isInstalled { try files.copyItem(at:source,to:target) }
            installed = Self.isInstalled
            if !installed { failure = "无法识别开关应用，请检查「应用程序」文件夹。" }
        } catch {
            failure = "安装失败，请检查个人「应用程序」文件夹的权限和同名项目。"
        }
    }
}
