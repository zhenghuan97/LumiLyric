import SwiftUI

struct MeloSyncSettings: View {
    @ObservedObject var model: MeloSyncModel
    @State private var draft: MeloSyncConfig
    @State private var token = ""
    @State private var replacing = false
    @State private var testing = false

    init(model: MeloSyncModel) {
        self.model = model
        _draft = State(initialValue: model.config)
    }

    private var serverChanged: Bool { draft.normalized.serverURL != model.config.serverURL }
    private var needsToken: Bool { !model.hasToken || replacing || serverChanged }
    private var dirty: Bool { draft.normalized != model.config || needsToken || !model.status.isConfigured }
    private var busy: Bool { model.isSaving || testing }
    private var canSync: Bool {
        draft.isEnabled && !dirty && !busy && !model.status.blocked && !model.status.isSyncing
    }

    var body: some View {
        Form {
            Section {
                Toggle("启用多端同步", isOn: $draft.isEnabled)
                    .toggleStyle(.switch)
                    .onChange(of: draft.isEnabled) {
                        if !draft.isEnabled {
                            token = ""
                            replacing = false
                            var disabled = model.config
                            disabled.isEnabled = false
                            Task { await model.save(disabled) }
                        }
                    }
                TextField("服务器地址", text: $draft.serverURL, prompt: Text("https://你的服务器:端口"))
                TextField("本机名称", text: $draft.deviceName, prompt: Text("家里 Mac"))
                credential
                if let message = draft.validationMessage, !draft.serverURL.isEmpty {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if serverChanged && model.hasToken {
                    Text("更换服务器时请重新粘贴令牌，原服务器的待传记录会留在本机。")
                        .foregroundStyle(.secondary)
                }
                if draft.isEnabled && dirty {
                    HStack {
                        Text("保存后开始自动同步").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("保存设置") {
                            Task {
                                if await model.save(draft, token: needsToken ? token : nil) {
                                    draft = model.config
                                    token = ""
                                    replacing = false
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.validationMessage != nil ||
                                  (needsToken && token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }
                }
            } header: {
                Text("多端同步 · MeloSync")
            } footer: {
                Text("只向指定的服务器发送播放明细和设备信息。设备令牌保存在本机钥匙串中。")
            }
            .disabled(busy)

            Section {
                LabeledContent("上次同步") {
                    if let date = model.status.lastSync {
                        Text(date.formatted(.dateTime.year().month().day().hour().minute()))
                    } else { Text("尚未同步") }
                }
                LabeledContent("待传记录", value: "\(model.status.pending) 条")
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle().fill(indicatorColor).frame(width: 8, height: 8)
                    Text(model.errorMessage ?? model.status.message)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(testing ? "正在测试…" : "测试连接") {
                        testing = true
                        Task {
                            await model.service.testConnection()
                            testing = false
                        }
                    }
                    Spacer()
                    Button(model.status.isSyncing ? "同步中…" : "立即同步") {
                        Task { await model.service.flush(includingHistory: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .disabled(!canSync)
            } header: {
                Text("同步状态")
            } footer: {
                Text("切歌或停止后自动同步有效播放。「立即同步」会补传有准确时间的历史明细，重复同步不会多计。旧版的按天汇总仅保留在本机。")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .task { await model.checkSavedToken() }
        .onChange(of: draft.normalized.serverURL) { token = "" }
        .onDisappear { token = "" }
    }

    private var indicatorColor: Color {
        if model.errorMessage != nil || model.status.failed { return .orange }
        if !model.status.isConfigured { return .secondary }
        return model.status.pending == 0 ? .green : .blue
    }

    private var credential: some View {
        LabeledContent("设备令牌") {
            if needsToken {
                SecureField("粘贴设备令牌", text: $token)
                    .labelsHidden().textFieldStyle(.roundedBorder)
                if replacing && !serverChanged {
                    Button("取消") { replacing = false; token = "" }
                }
            } else {
                Label("•••••• 已保存", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.secondary)
                Button("更换") { replacing = true }
            }
            if model.hasToken {
                Button("清除", role: .destructive) {
                    Task {
                        await model.clearToken()
                        if !model.hasToken {
                            token = ""
                            replacing = false
                            draft = model.config
                        }
                    }
                }
            }
        }
    }
}
