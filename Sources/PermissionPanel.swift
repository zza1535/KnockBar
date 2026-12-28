import SwiftUI

struct PermissionSwitch: View {
    @ObservedObject var access: PermissionCenter
    var details: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Toggle("一键申请所有权限", isOn: Binding(
                    get: { access.enabled }, set: { access.setEnabled($0) }))
                    .toggleStyle(.switch).controlSize(.small)
                Spacer()
                if let details { Button("详情…", action: details) }
            }
            Group {
                if let item = access.requesting { Text("等待系统确认 · " + item.title) }
                else if access.needsBiliSettings && details != nil { Text("哔哩哔哩待确认。若无弹窗，点「详情」前往系统设置。") }
                else if access.enabled { Text("新打开的播放器也会申请。关闭后保留已有授权。") }
                else { Text("申请哔哩哔哩辅助功能及播放器、浏览器自动化权限。") }
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PermissionPanel: View {
    @ObservedObject var access: PermissionCenter
    let manageWindows: () -> Void
    let showVideo: () -> Void
    private var players: [AccessItem] { access.listed.filter { $0 != .bilibili } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PermissionSwitch(access: access)
            Divider()
            HStack {
                Text("辅助功能").fontWeight(.semibold)
                Spacer()
                Button("管理关窗应用…", action: manageWindows)
            }
            if access.listed.contains(.bilibili) { row(.bilibili) }
            if #available(macOS 27.3, *) {
                note(access.needsBiliSettings
                    ? "未弹出提示时，点「去设置」添加轻叩，只选哔哩哔哩。"
                    : "只申请控制哔哩哔哩。关窗需要的其他应用可在系统设置中单独添加。")
            } else {
                note("辅助功能用于进度控制和关窗，请在系统设置中确认。")
            }
            Divider()
            HStack {
                Text("自动化").fontWeight(.semibold)
                Spacer()
                Button("系统设置…") { manageAutomation() }
            }
            ForEach(players, id: \.self) { item in row(item) }
            note("未运行的应用会等到打开后再检查。网页精确定位还需在浏览器内允许 Apple 事件中的 JavaScript。")
            Divider()
            HStack {
                Button("视频设置…", action: showVideo)
                Spacer()
                Button(access.enabled ? "重新申请" : "检查状态") {
                    if access.enabled { access.retry() } else { access.refresh() }
                }.disabled(access.busy)
            }
        }
        .task { access.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !access.busy { access.refresh() }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ item: AccessItem) -> some View {
        HStack {
            Text(item.title).lineLimit(1)
            Spacer()
            if access.requesting == item { Text("等待确认").foregroundStyle(.secondary) }
            else {
                switch access.states[item] {
                case .granted: Label("已允许",systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                case .denied: Button("去设置…") { if item == .bilibili { manageWindows() } else { manageAutomation() } }
                case .needsConsent:
                    if item == .bilibili && access.needsBiliSettings {
                        Button("去设置…", action: manageWindows)
                    } else {
                        Button("申请…") { access.request(item) }.disabled(access.busy)
                    }
                case .waitingForLaunch: Text("未运行").foregroundStyle(.secondary)
                case .unavailable: Text("暂不可用").foregroundStyle(.secondary)
                case .notInstalled: EmptyView()
                case nil: Text("检查中").foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size:12.5)).frame(height:19)
    }

    private func manageAutomation() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
