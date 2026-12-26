import SwiftUI
import UIKit

struct RunRequest: Identifiable {
    let id = UUID()
    let title: String
    let command: String
    var onRecoveredCommand: ((String) -> Void)? = nil
}

/// 待确认的维护操作（重启/更新内核/卸载都要二次确认后才执行）。
struct PendingMaintenance: Identifiable {
    let id = UUID()
    let title: String
    let subcommand: String
    let message: String
    let destructive: Bool
}

struct DeployView: View {
    let server: ServerProfile

    @State private var config: DeployConfig

    init(server: ServerProfile) {
        self.server = server
        _config = State(initialValue: PresetStore.load(server: server))
    }
    @State private var runRequest: RunRequest?
    @State private var confirmDeploy = false
    @State private var repMode = false
    @State private var confirmResetParams = false
    @State private var showToken = false
    @State private var pendingMaintenance: PendingMaintenance?
    @State private var copiedPreview = false
    @State private var commandDraft = ""
    @State private var lastGeneratedCommand = ""
    @State private var parseMessage: String?
    @State private var loadedServerID: UUID?

    private var deployConfirmMessage: String {
        let names = ProtocolCatalog.all
            .filter { config.state(for: $0.variable).enabled }
            .map(\.title)
        let base = "将部署到 \(server.displayName)（\(server.host)），共 \(names.count) 个协议：\(names.joined(separator: "、"))。若这台已装过 argosbx，旧节点链接可能失效。"
        return repMode ? base + "本次命令末尾带 rep，按新变量调整并更新脚本。" : base
    }

    // 参数输入框随协议启用：没选相关协议时变灰禁用，不能输入
    private func anyEnabled(_ variables: [String]) -> Bool {
        variables.contains { config.state(for: $0).enabled }
    }
    /// CDN 优选 cfip：Vmess-ws / Vless-xhttp-tls-TCP/UDP / Vless-ws-enc / Vless-xhttp-enc
    private var cfipEnabled: Bool { anyEnabled(["vmpt", "xcpt", "vwpt", "vxpt"]) }
    /// CF 解析域名 cdnym：Vmess-ws / Vless-ws-enc / Vless-xhttp-enc
    private var cdnymEnabled: Bool { anyEnabled(["vmpt", "vwpt", "vxpt"]) }
    /// Reality 域名 reym：Vless-tcp-reality-enc / Vless-xhttp-reality-enc（Any-reality 同属 Reality）
    private var reymEnabled: Bool { anyEnabled(["vlpt", "xhpt", "arpt"]) }
    /// HY2 端口跳跃 hyjpt：选了 Hysteria2 才能输入
    private var hyjptEnabled: Bool { config.state(for: "hypt").enabled }

    private var problems: [String] { CommandBuilder.validate(config) }
    private var deployCommand: String { CommandBuilder.deployCommand(config) }
    /// 实际执行/预览的命令：repMode 时命令末尾多出 rep（调整并更新）
    private var effectiveCommand: String { repMode ? deployCommand + " rep" : deployCommand }

    var body: some View {
        ScrollView {
            VStack(spacing: GlassTheme.cardSpacing) {
                serverSection
                statusSection
                protocolSections
                globalSection
                subscriptionSection
                argoSection
                advancedSection
                previewSection
                maintenanceSection
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle(server.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: config) { _, newValue in
            // 页面状态还没按本台服务器载入时不保存，防止复用的旧状态串写到新服务器
            guard loadedServerID == server.id else { return }
            PresetStore.save(newValue, server: server)
        }
        .onDisappear {
            guard loadedServerID == server.id else { return }
            PresetStore.save(config, server: server)
        }
        .onAppear {
            // 每次进入都按本台服务器重新载入预设，绝不沿用上一台的页面状态
            config = PresetStore.load(server: server)
            loadedServerID = server.id
            // Naiveproxy 依赖域名 IP 证书 TLS：预设里有 Naiveproxy 就把 alns 补开，
            // 不能反过来关协议（查看节点恢复的命令可能只有 Naiveproxy，关掉就变空命令）
            if !config.alns, config.state(for: "nvpt").enabled {
                config.alns = true
            }
            commandDraft = effectiveCommand
            lastGeneratedCommand = effectiveCommand
        }
        .onChange(of: effectiveCommand) { _, newCommand in
            // 用户没改过预览框时，开关变化自动同步；改过/粘贴过则保留，等解析应用
            if commandDraft == lastGeneratedCommand {
                commandDraft = newCommand
            }
            lastGeneratedCommand = newCommand
        }
        .fullScreenCover(item: $runRequest) { request in
            RunLogView(server: server, title: request.title, command: request.command, onRecoveredCommand: request.onRecoveredCommand)
        }
        .confirmationDialog(repMode ? "确定要调整并更新吗？" : "确定要一键部署吗？", isPresented: $confirmDeploy, titleVisibility: .visible) {
            Button(repMode ? "开始调整并更新（rep）" : "开始部署") {
                runRequest = RunRequest(title: repMode ? "调整并更新（rep）" : "一键部署", command: effectiveCommand)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(deployConfirmMessage)
        }
        .confirmationDialog("确定要重置参数吗？", isPresented: $confirmResetParams, titleVisibility: .visible) {
            Button("重置到初始命令", role: .destructive) {
                config = DeployConfig()
                repMode = false
                commandDraft = CommandBuilder.deployCommand(DeployConfig())
                lastGeneratedCommand = commandDraft
                parseMessage = nil
                copiedPreview = false
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("协议开关、端口和全部参数恢复初始状态，命令代码回到初始样子。服务器列表和 SSH 密码不受影响。")
        }
        .confirmationDialog(
            pendingMaintenance.map { "确定要\($0.title)吗？" } ?? "",
            isPresented: Binding(
                get: { pendingMaintenance != nil },
                set: { if !$0 { pendingMaintenance = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingMaintenance
        ) { pending in
            Button(pending.title, role: pending.destructive ? .destructive : nil) {
                runRequest = RunRequest(
                    title: pending.title,
                    command: CommandBuilder.maintenanceCommand(pending.subcommand, config: config)
                )
                pendingMaintenance = nil
            }
            Button("取消", role: .cancel) { pendingMaintenance = nil }
        } message: { pending in
            Text(pending.message)
        }
    }

    // MARK: - 服务器信息

    private var serverSection: some View {
        GlassCard {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("服务器地址")
                        .font(.headline)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 8)
                    Text("\(server.username)@\(server.host):" + String(server.port))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                NavigationLink {
                    AIChatView(preselectedServer: server)
                } label: {
                    Label("问 AI（已选这台为目标服务器）", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(GlassTheme.accent)
            }
        }
    }

    private var statusSection: some View {
        GlassCard(title: "服务器状态") {
            ServerStatusSection(server: server, detailed: true)
        }
    }

    // MARK: - 协议选择

    private var protocolSections: some View {
        ForEach(ProtocolOption.Group.allCases, id: \.self) { group in
            GlassCard(
                title: group.rawValue,
                footer: group == .xray ? "打开开关启用协议，端口留空就是随机端口。至少选一个。" : nil
            ) {
                VStack(spacing: 0) {
                    let options = ProtocolCatalog.options(in: group)
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        protocolRow(option)
                        if index < options.count - 1 {
                            GlassDivider()
                        }
                    }
                }
            }
        }
    }

    private func protocolRow(_ option: ProtocolOption) -> some View {
        let state = config.state(for: option.variable)
        // 三个隧道协议互斥：一个打开时另外两个变灰禁用，关掉当前才恢复
        let lockedByOtherArgo = Self.argoVariables.contains(option.variable)
            && !state.enabled
            && Self.argoVariables.contains { $0 != option.variable && config.state(for: $0).enabled }
        // Naiveproxy 依赖域名 IP 证书 TLS（alns）：未开启时变灰禁用，不能手动打开；
        // alns 开启后恢复可操作（默认关，白色），由用户手动打开才算最终开启
        let lockedByAlns = option.variable == "nvpt" && !config.alns
        return HStack(spacing: 10) {
            Toggle(isOn: bindingEnabled(option.variable)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.title)
                    Text(lockedByAlns ? "\(option.variable) · 需先开域名 IP 证书 TLS（alns）" : option.variable)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(GlassTheme.accent)
            .disabled(lockedByOtherArgo || lockedByAlns)
            if state.enabled {
                TextField("随机端口", text: bindingPort(option.variable))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 104)
                    .glassField()
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(state.enabled ? GlassTheme.accent.opacity(0.14) : Color.clear)
        )
        .opacity(lockedByOtherArgo || lockedByAlns ? 0.45 : 1)
    }

    private func bindingEnabled(_ variable: String) -> Binding<Bool> {
        Binding(
            get: { config.state(for: variable).enabled },
            set: { newValue in
                var state = config.state(for: variable)
                state.enabled = newValue
                if !newValue { state.port = "" }
                config.setState(state, for: variable)
                // Argo 联动（互斥）：三个可走 Argo 的协议同时只能开一个。
                // 打开其中一个时自动切到对应 Argo 模式并关掉另外两个；
                // 关掉正在走 Argo 的协议时 Argo 回到不开。其余协议不影响 Argo。
                if newValue, Self.argoVariables.contains(variable) {
                    config.argoMode = variable
                    disableOtherArgoProtocols(except: variable)
                } else if !newValue, config.argoMode == variable {
                    config.argoMode = ""
                }
            }
        )
    }

    private static let argoVariables = ["vwpt", "vmpt", "vxpt"]

    /// 关掉三个 Argo 协议里除指定协议外的另外两个（互斥切换）。
    private func disableOtherArgoProtocols(except keep: String) {
        for variable in Self.argoVariables where variable != keep {
            var state = config.state(for: variable)
            if state.enabled {
                state.enabled = false
                state.port = ""
                config.setState(state, for: variable)
            }
        }
    }

    /// Argo 选择器双向联动（互斥）：手动选某个协议走 Argo 时，
    /// 同步打开上面对应的协议开关，并关掉另外两个 Argo 协议。
    private var argoModeBinding: Binding<String> {
        Binding(
            get: { config.argoMode },
            set: { newMode in
                config.argoMode = newMode
                guard !newMode.isEmpty else { return }
                var state = config.state(for: newMode)
                if !state.enabled {
                    state.enabled = true
                    config.setState(state, for: newMode)
                }
                disableOtherArgoProtocols(except: newMode)
            }
        )
    }

    private func applyPastedCommand() {
        guard let result = CommandParser.parse(commandDraft) else {
            parseMessage = "没认出变量，请粘贴完整的一键命令（变量组 + bash <(...) 形式）。"
            return
        }
        var parsedConfig = result.config
        var extraNote = ""
        if !parsedConfig.alns, parsedConfig.state(for: "nvpt").enabled {
            parsedConfig.alns = true
            extraNote = "Naiveproxy 需要域名 IP 证书 TLS（alns），已自动补开 alns。"
        }
        config = parsedConfig
        PresetStore.save(parsedConfig, server: server)
        repMode = commandDraft.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(" rep")
        // 应用后预览框同步为重新生成的规范命令
        let regenerated = CommandBuilder.deployCommand(parsedConfig) + (repMode ? " rep" : "")
        commandDraft = regenerated
        lastGeneratedCommand = regenerated
        var message = "已解析 \(result.recognized) 个变量，协议开关和参数已按命令打开并保存。"
        if !result.notes.isEmpty {
            message += result.notes.joined()
        }
        message += extraNote
        parseMessage = message
    }

    /// 查看节点恢复到服务器上次完整命令：同步协议开关/参数，预览呈现完整原命令。
    private func applyRecoveredCommand(_ recovered: String) {
        guard let result = CommandParser.parse(recovered) else { return }
        var parsedConfig = result.config
        if !parsedConfig.alns, parsedConfig.state(for: "nvpt").enabled {
            parsedConfig.alns = true
        }
        // 保留当前命令类型选择（curl/wget 是本机偏好，不被服务器旧命令覆盖）
        parsedConfig.commandType = config.commandType
        config = parsedConfig
        PresetStore.save(parsedConfig, server: server)
        repMode = recovered.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(" rep")
        commandDraft = recovered
        lastGeneratedCommand = recovered
        parseMessage = "已从服务器恢复上次完整命令，协议开关和参数已同步为原设置。"
        copiedPreview = false
    }

    /// alns 关闭时 Naiveproxy 一并关闭并变灰；开启后 Naiveproxy 恢复可手动开启（不自动打开）。
    private var alnsBinding: Binding<Bool> {
        Binding(
            get: { config.alns },
            set: { newValue in
                config.alns = newValue
                if !newValue, config.state(for: "nvpt").enabled {
                    var naive = config.state(for: "nvpt")
                    naive.enabled = false
                    naive.port = ""
                    config.setState(naive, for: "nvpt")
                }
            }
        )
    }

    private var commandTypeBinding: Binding<String> {
        Binding(
            get: { config.commandType ?? "curl" },
            set: { config.commandType = $0 }
        )
    }

    private func bindingPort(_ variable: String) -> Binding<String> {
        Binding(
            get: { config.state(for: variable).port },
            set: { newValue in
                var state = config.state(for: variable)
                state.port = newValue
                config.setState(state, for: variable)
            }
        )
    }

    // MARK: - 全局参数

    private var globalSection: some View {
        GlassCard(title: "全局参数") {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    TextField("UUID（留空随机）", text: $config.uuid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                        .glassField()
                    Button("生成") {
                        config.uuid = UUID().uuidString.lowercased()
                    }
                    .buttonStyle(.glass)
                }
                labeledField("Reality 域名", enabled: reymEnabled) {
                    TextField("apple.com", text: $config.reym)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                labeledField("节点名称前缀") {
                    TextField("留空用协议名", text: $config.name)
                        .multilineTextAlignment(.trailing)
                }
                HStack(spacing: 12) {
                    Text("WARP 出站")
                        .fixedSize()
                    Spacer()
                    Picker("WARP 出站", selection: $config.warp) {
                        ForEach(WarpOption.all) { option in
                            Text(option.title).tag(option.value)
                        }
                    }
                    .labelsHidden()
                    .tint(GlassTheme.accent)
                }
            }
        }
    }

    // MARK: - 订阅

    private var subscriptionSection: some View {
        GlassCard(
            title: "订阅链接",
            footer: "开启后会给出 Clash/Mihomo、Sing-box 和聚合节点的订阅链接。"
        ) {
            VStack(spacing: 10) {
                Toggle("启用订阅链接", isOn: $config.subEnabled)
                    .tint(GlassTheme.accent)
                if config.subEnabled {
                    labeledField("订阅密码") {
                        TextField("留空默认 uuid 路径", text: $config.subid)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeledField("订阅端口") {
                        TextField("留空随机", text: $config.subpt)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
        }
    }

    // MARK: - Argo

    private var argoSection: some View {
        GlassCard(
            title: "Argo 隧道 CDN",
            footer: "双向联动且互斥：Vless-ws-enc / Vmess-ws / Vless-xhttp-enc 三个协议同时只能开一个，来回切换时协议开关跟着切换、另外两个自动关闭；其余协议 Argo 为不开。固定域名和 Token 都留空就是临时隧道，重启后域名会变。"
        ) {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Text("Argo 隧道")
                        .fixedSize()
                    Spacer()
                    Picker("Argo 隧道", selection: argoModeBinding) {
                        Text("不开").tag("")
                        Text("Vmess-ws 走 Argo").tag("vmpt")
                        Text("Vless-ws-enc 走 Argo").tag("vwpt")
                        Text("Vless-xhttp-enc 走 Argo（仅固定隧道）").tag("vxpt")
                    }
                    .labelsHidden()
                    .tint(GlassTheme.accent)
                }
                if !config.argoMode.isEmpty {
                    Toggle("UDP（QUIC）模式", isOn: $config.agqcUDP)
                        .tint(GlassTheme.accent)
                    labeledField("固定域名 agn") {
                        TextField("留空临时隧道", text: $config.agn)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeledField("固定 Token agk") {
                        HStack(spacing: 8) {
                            if showToken {
                                TextField("ey 开头的 Token", text: $config.agk)
                                    .multilineTextAlignment(.trailing)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            } else {
                                SecureField("ey 开头的 Token", text: $config.agk)
                                    .multilineTextAlignment(.trailing)
                            }
                            Button {
                                showToken.toggle()
                            } label: {
                                Image(systemName: showToken ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel(showToken ? "隐藏 Token" : "显示 Token（可用第三方输入法）")
                        }
                    }
                }
            }
        }
    }

    // MARK: - 高级

    private var advancedSection: some View {
        GlassCard {
            DisclosureGroup {
                VStack(spacing: 10) {
                    labeledField("CDN 优选 cfip", enabled: cfipEnabled) {
                        TextField("留空默认优选域名", text: $config.cfip)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeledField("CF 解析域名 cdnym", enabled: cdnymEnabled) {
                        TextField("回源 CDN 时用", text: $config.cdnym)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Toggle("域名 IP 证书 TLS（alns）", isOn: alnsBinding)
                        .tint(GlassTheme.accent)
                    labeledField("HY2 端口跳跃 hyjpt", enabled: hyjptEnabled) {
                        TextField("如 20000:30000", text: $config.hyjpt)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    HStack(spacing: 12) {
                        Text("配置导出 ippz")
                            .fixedSize()
                        Spacer()
                        Picker("配置导出 ippz", selection: $config.ippz) {
                            Text("自动").tag("")
                            Text("导出 IPv4").tag("4")
                            Text("导出 IPv6").tag("6")
                        }
                        .labelsHidden()
                        .tint(GlassTheme.accent)
                    }
                    Toggle("开放所有端口（oap）", isOn: $config.oap)
                        .tint(GlassTheme.accent)
                    if config.oap {
                        Text("警告：oap 会清空服务器的防火墙规则、开放全部端口。只在端口连不上时开一次，开完记得关掉这个开关。")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 10)
            } label: {
                Text("高级选项")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
            .tint(.primary)
        }
    }

    // MARK: - 命令预览 + 部署

    private var previewSection: some View {
        GlassCard(
            title: "部署命令预览",
            footer: "命令可滑动选择复制；也可以把生成器或别处的一键命令粘贴进来，点「解析并应用」，上面的协议开关和参数会按命令自动打开并保存。点部署后 App 会 SSH 连上服务器执行这条命令。"
        ) {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Text("命令类型")
                        .fixedSize()
                    Spacer()
                    Picker("命令类型", selection: commandTypeBinding) {
                        Text("curl").tag("curl")
                        Text("wget").tag("wget")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 170)
                    Button(role: .destructive) {
                        confirmResetParams = true
                    } label: {
                        Label("重置", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.glass)
                    .tint(.orange)
                }
                TextField("部署命令", text: $commandDraft, axis: .vertical)
                    .font(.system(.footnote, design: .monospaced))
                    .lineLimit(3...10)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black.opacity(0.28))
                    )
                    .foregroundStyle(Color.white.opacity(0.92))
                    .tint(.cyan)

                if commandDraft != effectiveCommand {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                applyPastedCommand()
                            } label: {
                                Label("解析并应用", systemImage: "wand.and.stars")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.glassProminent)
                            .tint(GlassTheme.accent)

                            Button {
                                commandDraft = effectiveCommand
                                parseMessage = nil
                            } label: {
                                Label("恢复生成命令", systemImage: "arrow.uturn.backward")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }

                if let parseMessage {
                    Label(parseMessage, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !problems.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(problems, id: \.self) { problem in
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            UIPasteboard.general.string = effectiveCommand
                            copiedPreview = true
                        } label: {
                            Label(copiedPreview ? "已复制" : "复制命令", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.glass)

                        Button {
                            confirmDeploy = true
                        } label: {
                            Label("一键部署", systemImage: "bolt.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(GlassTheme.accent)
                        .disabled(!problems.isEmpty)
                    }
                }
            }
        }
    }

    // MARK: - 维护

    private var maintenanceSection: some View {
        GlassCard(title: "维护（已装过 argosbx 的服务器）") {
            VStack(spacing: 10) {
                GlassEffectContainer(spacing: 10) {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                        spacing: 10
                    ) {
                        maintenanceButton("查看节点", "list", icon: "list.bullet")
                        maintenanceButton("重启服务", "res", icon: "arrow.clockwise",
                                          confirm: "会重启服务器上的 argosbx 服务，节点会短暂中断几秒。")
                        maintenanceButton("更新 Xray 内核", "upx", icon: "arrow.up.circle",
                                          confirm: "会把服务器上的 Xray 内核更新到最新版，更新时节点会短暂中断。")
                        maintenanceButton("更新 Sing-box 内核", "ups", icon: "arrow.up.circle",
                                          confirm: "会把服务器上的 Sing-box 内核更新到最新版，更新时节点会短暂中断。")
                        maintenanceButton("更新 Argo 内核", "upa", icon: "arrow.up.circle",
                                          confirm: "会把服务器上的 Argo（cloudflared）更新到最新版，临时隧道域名可能会变。")
                        Button {
                            repMode.toggle()
                        } label: {
                            Label(repMode ? "已加 rep（再点取消）" : "调整并更新（rep）", systemImage: "arrow.triangle.2.circlepath")
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.glass)
                        .tint(.orange)
                        .disabled(!problems.isEmpty)
                    }
                }

                Button(role: .destructive) {
                    pendingMaintenance = PendingMaintenance(
                        title: "卸载 argosbx",
                        subcommand: "del",
                        message: "会删掉服务器上的 argosbx 和全部节点，这个操作不可恢复。",
                        destructive: true
                    )
                } label: {
                    Label("卸载 argosbx（del）", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glass)
                .tint(.red)
            }
        }
    }

    private func maintenanceButton(
        _ title: String,
        _ subcommand: String,
        icon: String,
        confirm: String? = nil
    ) -> some View {
        Button {
            if let confirm {
                pendingMaintenance = PendingMaintenance(
                    title: title,
                    subcommand: subcommand,
                    message: confirm,
                    destructive: false
                )
            } else {
                runRequest = RunRequest(
                    title: title,
                    command: CommandBuilder.maintenanceCommand(subcommand, config: config),
                    onRecoveredCommand: subcommand == "list" ? { recovered in
                        applyRecoveredCommand(recovered)
                    } : nil
                )
            }
        } label: {
            Label(title, systemImage: icon)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .buttonStyle(.glass)
    }

    // MARK: - 通用行

    /// 左标签 + 右输入框，输入框带玻璃协调的半透明底。
    private func labeledField<Field: View>(
        _ label: String,
        enabled: Bool = true,
        @ViewBuilder field: () -> Field
    ) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .fixedSize()
            Spacer()
            field()
                .frame(maxWidth: 200)
                .glassField()
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}
