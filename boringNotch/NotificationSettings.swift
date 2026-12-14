import SwiftUI
import UniformTypeIdentifiers

struct NotificationSettings: View {
    @ObservedObject private var coordinator = NotificationCoordinator.shared
    private typealias Flag = State<Bool>
    private typealias Query = State<String>
    @Flag private var picking = false
    @Flag private var resetting = false
    @Query private var search = ""

    private var status: String {
        switch coordinator.status {
        case "listening": return "正在监听系统横幅"
        case "permission": return "需要辅助功能权限"
        case "waiting": return "正在连接通知中心"
        case "empty": return "请先添加并启用一个应用"
        case "reconnecting": return "连接中断，正在重试"
        case "signature": return "无法验证应用签名，监听已停止"
        case "unsupported": return "无法监听当前系统的通知横幅"
        default: return "未监听"
        }
    }

    var body: some View {
        Form {
            Section("消息通知") {
                Toggle("启用灵动岛通知", isOn: $coordinator.preferences.enabled)
                LabeledContent("监听状态") {
                    Text(status).foregroundStyle(.secondary)
                    if coordinator.status == "permission" {
                        Button("授权辅助功能") { XPCHelperClient.shared.requestAccessibilityAuthorization() }
                        Button("系统设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } else if coordinator.preferences.enabled {
                        Button("重新连接") { coordinator.configure() }
                    }
                }
                Text("只镜像系统实际弹出的横幅，不关闭原通知。辅助进程在本机识别来源，通知内容不写入历史记录。锁屏、全屏和仅手动模式不提醒。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("通知显示") {
                Picker("显示时长", selection: $coordinator.preferences.seconds) {
                    ForEach([2, 3, 4, 5, 8, 10], id: \.self) { seconds in
                        Text("\(seconds) 秒").tag(seconds)
                    }
                }
                Toggle("悬停暂停收起", isOn: $coordinator.preferences.pauseOnHover)
                Toggle("点击通知打开应用", isOn: $coordinator.preferences.openOnClick)
                Toggle("合并 3 秒内来自同一应用的通知", isOn: $coordinator.preferences.merge)
            }
            Section("允许显示通知的应用") {
                HStack {
                    TextField("搜索已添加的应用", text: $search)
                    Button("添加应用…") { picking = true }
                }
                if coordinator.preferences.rules.isEmpty {
                    Text("尚未添加应用，默认不显示任何应用的通知。").foregroundStyle(.secondary)
                }
                ForEach($coordinator.preferences.rules) { $rule in
                    if matches(rule, query: search) {
                        NotificationRuleRow(rule: $rule) {
                            let id = rule.id
                            coordinator.preferences.rules.removeAll { $0.id == id }
                        }
                    }
                }
            }
            HStack {
                Button("发送测试通知") { coordinator.preview() }
                Spacer()
                Button("恢复默认设置") { resetting = true }
            }
            Text("测试仅预览鼠标所在屏幕的灵动岛，不验证系统通知权限。若无法识别来源，将忽略该通知。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .sheet(isPresented: $picking) {
            NotificationAppPicker { app in
                if !coordinator.preferences.rules.contains(where: { $0.id == app.id }) {
                    coordinator.preferences.rules.append(app)
                }
                search = ""
                picking = false
            }
        }
        .confirmationDialog("关闭通知并移除全部规则？", isPresented: $resetting) {
            Button("恢复默认设置", role: .destructive) { coordinator.preferences = BannerPreferences() }
        }
    }
}

private func matches(_ app: NotificationAppRule, query: String) -> Bool {
    query.isEmpty || app.displayName.localizedCaseInsensitiveContains(query) || app.id.localizedCaseInsensitiveContains(query)
}

private struct NotificationRuleRow: View {
    @Binding var rule: NotificationAppRule
    let remove: () -> Void
    private typealias Query = State<String>
    @Query private var alias = ""

    var body: some View {
        DisclosureGroup {
            Text(rule.id).font(.caption).textSelection(.enabled)
            Text("仅当系统横幅的来源名称与应用名称不同时填写。确认后该名称将映射到此应用，不能区分同名来源。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("系统横幅中的应用名称", text: $alias)
                Button("确认映射") {
                    let name = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                    rule.confirmedName = name.isEmpty ? nil : name
                }
            }
            .onAppear { alias = rule.confirmedName ?? "" }
            Button("移除应用", role: .destructive, action: remove)
        } label: {
            HStack {
                NotificationAppIcon(id: rule.id, size: 28)
                Text(rule.displayName).lineLimit(1)
                Spacer()
                Picker("预览", selection: $rule.previewMode) {
                    Text("仅应用名称").tag(NotificationPreviewMode.appOnly)
                    Text("显示标题").tag(NotificationPreviewMode.titleOnly)
                    Text("标题和正文").tag(NotificationPreviewMode.full)
                }.labelsHidden().frame(width: 130)
                Toggle("允许显示", isOn: $rule.enabled).labelsHidden().toggleStyle(.switch)
            }
        }
    }
}

private struct NotificationAppPicker: View {
    @ObservedObject private var coordinator = NotificationCoordinator.shared
    @Environment(\.dismiss) private var dismiss
    private typealias Query = State<String>
    @Query private var query = ""
    let add: (NotificationAppRule) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加通知应用").font(.headline)
            TextField("搜索本机或正在运行的应用", text: $query)
            List(coordinator.apps.filter { matches($0, query: query) }) { app in
                HStack {
                    NotificationAppIcon(id: app.id, size: 32)
                    VStack(alignment: .leading) {
                        Text(app.displayName)
                        Text(app.id).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("添加") { add(app) }
                        .disabled(coordinator.preferences.rules.contains { $0.id == app.id })
                }
            }
            HStack {
                Button("选择 .app…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.applicationBundle]
                    panel.begin { response in
                        if response == .OK, let url = panel.url, let app = NotificationAppRegistry.application(url) {
                            add(app)
                        }
                    }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 470, height: 480)
        .task { await coordinator.refreshApps() }
    }
}
