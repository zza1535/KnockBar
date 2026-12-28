import AppKit
import SwiftUI

struct VideoSetup: View {
    @ObservedObject var hub: Hub
    @ObservedObject var access: PermissionCenter
    @State private var selected: AccessItem?
    private var biliAllowed: Bool {
        hub.hasPermission && VideoControls.authorized(VideoControls.bilibili)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            note("沿下缘横滑，慢滑微调，快滑跳得更远。默认滑过四分之一宽度，慢滑约 9 秒，普通约 15 秒，快滑约 27 秒。抬手跳转。")
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("网页视频").fontWeight(.semibold)
                note("先打开浏览器，再授权轻叩使用「自动化」。授权时不会读取网页。")
                HStack(spacing: 8) {
                    ForEach([AccessItem.safari, .chrome], id: \.self) { browser in
                        Button {
                            selected = browser
                            access.request(browser)
                        } label: {
                            Text(access.requesting == browser ? "等待授权…" : "授权 \(browser.title)…")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(access.busy)
                    }
                }
                if let selected, let state = access.states[selected] {
                    Text(message(selected, state)).font(.system(size: 11.5, weight: .medium))
                }
                note("可在「系统设置 → 隐私与安全 → 自动化」中更改授权。")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("允许 Apple 事件中的 JavaScript（可选）")
                    .font(.system(size: 12, weight: .semibold))
                note("在 Safari「设置 → 高级」勾选「显示网页开发者功能」，再到「设置 → 开发者」中开启。")
                note("在 Chrome 菜单栏「查看 → 开发者」中开启。")
                note("此选项用于按滑距调节网页视频。轻叩不会自动开启。开启后，其他获授权的 App 也能在网页上运行脚本。")
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("哔哩哔哩").fontWeight(.semibold)
                    Spacer()
                    Button(biliAllowed ? "管理辅助功能…" : access.needsBiliSettings ? "去设置…" : "授权辅助功能…") {
                        if biliAllowed || access.needsBiliSettings { hub.requestPermission() }
                        else { access.request(.bilibili) }
                    }.disabled(access.busy)
                }
                note(!biliAllowed && access.needsBiliSettings
                    ? "若无系统提示，点「去设置」添加轻叩，并允许控制哔哩哔哩。"
                    : "授权后优先按时间定位。仅在使用备用方向键时，需匹配播放器的单次跳转时长。")
                HStack {
                    Text("方向键步长")
                    Spacer()
                    Picker("每次跳转", selection: $hub.biliStep) {
                        ForEach([5, 10, 15], id: \.self) { seconds in
                            Text("\(seconds) 秒").tag(seconds)
                        }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 181)
                    .accessibilityLabel("哔哩哔哩方向键单次跳转时长")
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func message(_ item: AccessItem, _ status: AccessStatus) -> String {
        switch status {
        case .granted: "已允许轻叩控制 \(item.title)。"
        case .waitingForLaunch: "请先打开 \(item.title)。"
        case .denied: "未获授权，请在系统设置中管理。"
        case .needsConsent: "请确认系统授权提示。"
        case .notInstalled: "未安装 \(item.title)。"
        case .unavailable: "暂时无法确认授权。"
        }
    }
}
