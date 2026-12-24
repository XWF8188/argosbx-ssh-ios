import Foundation

/// 把部署参数拼成 argosbx 的一键命令。
///
/// 格式与官方生成器一致：环境变量组在前，后接脚本地址。
/// 例：vlpt='' uuid='...' bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)
/// 协议变量只要出现就启用，值为空表示端口随机（脚本用 ${vlpt+x} 判断是否存在）。
enum CommandBuilder {
    static let scriptCommand = "bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)"
    static let scriptCommandWget = "bash <(wget -qO- https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)"

    /// 按命令类型选择 curl / wget 版脚本命令（与官方生成器一致）。
    static func scriptCommand(_ config: DeployConfig) -> String {
        config.commandType == "wget" ? scriptCommandWget : scriptCommand
    }

    /// shell 单引号转义：值里的单引号换成 '\''，其余字符在单引号内都是字面量。
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 端口校验：空 = 随机；否则必须是 1-65535 的纯数字。
    static func isValidPort(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return true }
        guard trimmed.allSatisfy(\.isNumber), let value = Int(trimmed) else { return false }
        return (1...65535).contains(value)
    }

    /// 参数校验，返回中文问题清单；空数组 = 可以部署。
    static func validate(_ config: DeployConfig) -> [String] {
        var problems: [String] = []

        if config.enabledVariables.isEmpty {
            problems.append("至少选一个协议才能部署。")
        }
        for variable in config.enabledVariables {
            let port = config.state(for: variable).port
            if !isValidPort(port) {
                let title = ProtocolCatalog.all.first { $0.variable == variable }?.title ?? variable
                problems.append("\(title) 的端口不对：留空是随机端口，填就填 1-65535 的数字。")
            }
        }
        if config.subEnabled && !isValidPort(config.subpt) {
            problems.append("订阅端口不对：留空是随机端口，填就填 1-65535 的数字。")
        }
        if !config.argoMode.isEmpty && !config.state(for: config.argoMode).enabled {
            let title = ProtocolCatalog.all.first { $0.variable == config.argoMode }?.title ?? config.argoMode
            problems.append("Argo 隧道选的是 \(title)，但这个协议还没启用，先把上面的 \(title) 开关打开。")
        }
        if config.argoMode == "vxpt" && (config.agn.trimmingCharacters(in: .whitespaces).isEmpty
            || config.agk.trimmingCharacters(in: .whitespaces).isEmpty) {
            problems.append("Vless-xhttp-enc 的 Argo 隧道只支持固定隧道，固定域名（agn）和 Token（agk）都要填。")
        }
        return problems
    }

    /// 变量组（不含脚本部分），部署和 rep 重置共用。
    static func variableAssignments(_ config: DeployConfig) -> String {
        var pairs: [(String, String)] = []

        for variable in config.enabledVariables {
            let port = config.state(for: variable).port.trimmingCharacters(in: .whitespaces)
            pairs.append((variable, port))
        }

        func addIfNotEmpty(_ key: String, _ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { pairs.append((key, trimmed)) }
        }

        addIfNotEmpty("warp", config.warp)
        addIfNotEmpty("uuid", config.uuid)
        // reym 只在 Reality 相关协议启用时有意义，但带上无害；和官方生成器一样按需出现
        let realityEnabled = ["vlpt", "xhpt", "arpt"].contains { config.state(for: $0).enabled }
        if realityEnabled { addIfNotEmpty("reym", config.reym) }
        // cfip 只在 Vmess-ws / Vless-xhttp-tls-TCP/UDP / Vless-ws-enc / Vless-xhttp-enc 时带上
        if ["vmpt", "xcpt", "vwpt", "vxpt"].contains(where: { config.state(for: $0).enabled }) {
            addIfNotEmpty("cfip", config.cfip)
        }
        if config.alns { pairs.append(("alns", "y")) }
        if config.state(for: "hypt").enabled { addIfNotEmpty("hyjpt", config.hyjpt) }
        // cdnym 只在 Vmess-ws / Vless-ws-enc / Vless-xhttp-enc 时带上
        if ["vmpt", "vwpt", "vxpt"].contains(where: { config.state(for: $0).enabled }) {
            addIfNotEmpty("cdnym", config.cdnym)
        }
        addIfNotEmpty("name", config.name)
        addIfNotEmpty("ippz", config.ippz)

        if config.subEnabled {
            pairs.append(("sub", "y"))
            addIfNotEmpty("subid", config.subid)
            addIfNotEmpty("subpt", config.subpt)
        }

        if !config.argoMode.isEmpty {
            pairs.append(("argo", config.argoMode))
            // agqc 和官方生成器一致：开 Argo 时总是带上，空 = TCP，y = UDP
            pairs.append(("agqc", config.agqcUDP ? "y" : ""))
            addIfNotEmpty("agn", config.agn)
            addIfNotEmpty("agk", config.agk)
        }

        if config.oap { pairs.append(("oap", "y")) }

        return pairs.map { "\($0.0)=\(shellQuoted($0.1))" }.joined(separator: " ")
    }

    /// 完整部署命令。
    static func deployCommand(_ config: DeployConfig) -> String {
        let vars = variableAssignments(config)
        let script = scriptCommand(config)
        return vars.isEmpty ? script : "\(vars) \(script)"
    }

    /// 重置命令：变量组 + 脚本 rep（和官方生成器的 rep 快捷方式一致）。
    static func resetCommand(_ config: DeployConfig) -> String {
        let vars = variableAssignments(config)
        let script = scriptCommand(config)
        return vars.isEmpty ? "\(script) rep" : "\(vars) \(script) rep"
    }

    /// 维护子命令：list / res / upx / ups / upa / del。
    /// 官方生成器的做法是脚本地址后面直接跟子命令，不是 agsbx 命令。
    static func maintenanceCommand(_ subcommand: String, config: DeployConfig) -> String {
        if subcommand == "list" && (config.ippz == "4" || config.ippz == "6") {
            return "ippz=\(shellQuoted(config.ippz)) \(scriptCommand(config)) list"
        }
        return "\(scriptCommand(config)) \(subcommand)"
    }
}

/// 把粘贴回来的一键命令反解析成部署参数（协议开关/端口/全局参数/Argo/命令类型）。
/// 支持官方生成器与本 App 的格式：变量组在前，值可单引号、双引号或裸写，空值 = 随机。
enum CommandParser {
    struct Result {
        var config: DeployConfig
        var recognized: Int
        var notes: [String]
    }

    /// 从「查看节点」输出里提取上次完整命令。
    /// argosbx 把上次部署命令存在 ~/agsbx/sh.txt，list 输出会打印
    /// 「上次输入的完整脚本：<完整命令>」；没装过的服务器没有这一行，返回 nil。
    static func extractRecoveredCommand(from log: String) -> String? {
        for line in log.split(separator: "\n") {
            guard let range = line.range(of: "上次输入的完整脚本：") else { continue }
            let command = String(line[range.upperBound...])
                .trimmingCharacters(in: .whitespaces)
            guard command.contains("argosbx.sh"), parse(command) != nil else { continue }
            return command
        }
        return nil
    }

    static func parse(_ text: String) -> Result? {
        // 只解析脚本部分之前的变量组，避免误认 URL 里的等号
        var head = text
        if let range = text.range(of: "bash <(") {
            head = String(text[..<range.lowerBound])
        }
        let pattern = #"([A-Za-z_][A-Za-z0-9_]*)=('(?:[^']|'\\'')*'|"[^"]*"|[^\s]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsHead = head as NSString
        var vars: [(String, String)] = []
        for match in regex.matches(in: head, range: NSRange(location: 0, length: nsHead.length)) {
            let key = nsHead.substring(with: match.range(at: 1))
            var value = nsHead.substring(with: match.range(at: 2))
            if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
                value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
            } else if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            vars.append((key, value))
        }
        let known: Set<String> = Set(ProtocolCatalog.all.map(\.variable)).union([
            "warp", "uuid", "reym", "cfip", "alns", "hyjpt", "cdnym", "name", "ippz",
            "sub", "subid", "subpt", "argo", "agqc", "agn", "agk", "oap",
        ])
        let recognizedVars = vars.filter { known.contains($0.0) }
        guard !recognizedVars.isEmpty else { return nil }

        var config = DeployConfig()
        var notes: [String] = []
        if text.contains("wget -qO-") {
            config.commandType = "wget"
        } else if text.contains("curl -Ls") {
            config.commandType = "curl"
        }
        for (key, value) in recognizedVars {
            if ProtocolCatalog.all.contains(where: { $0.variable == key }) {
                config.setState(ProtocolState(enabled: true, port: value), for: key)
                continue
            }
            switch key {
            case "warp": config.warp = value
            case "uuid": config.uuid = value
            case "reym": config.reym = value
            case "cfip": config.cfip = value
            case "alns": config.alns = !value.isEmpty
            case "hyjpt": config.hyjpt = value
            case "cdnym": config.cdnym = value
            case "name": config.name = value
            case "ippz": config.ippz = value
            case "sub": config.subEnabled = true
            case "subid": config.subid = value; config.subEnabled = true
            case "subpt": config.subpt = value; config.subEnabled = true
            case "argo": config.argoMode = value
            case "agqc": config.agqcUDP = value == "y"
            case "agn": config.agn = value
            case "agk": config.agk = value
            case "oap": config.oap = !value.isEmpty
            default: break
            }
        }
        // 三个隧道协议互斥：优先保留 Argo 指定的那个，否则保留命令里第一个
        let trio = ["vwpt", "vmpt", "vxpt"].filter { config.state(for: $0).enabled }
        if trio.count > 1 {
            let keep = trio.contains(config.argoMode) ? config.argoMode : trio[0]
            for variable in trio where variable != keep {
                config.setState(ProtocolState(enabled: false, port: ""), for: variable)
            }
            let title = ProtocolCatalog.all.first { $0.variable == keep }?.title ?? keep
            notes.append("三个隧道协议互斥，已只保留 \(title)。")
            if config.argoMode.isEmpty { config.argoMode = keep }
        }
        if !config.argoMode.isEmpty, !config.state(for: config.argoMode).enabled,
           ProtocolCatalog.all.contains(where: { $0.variable == config.argoMode }) {
            var state = config.state(for: config.argoMode)
            state.enabled = true
            config.setState(state, for: config.argoMode)
        }
        return Result(config: config, recognized: recognizedVars.count, notes: notes)
    }
}

/// 从脚本输出里提取节点链接和订阅链接。
enum LinkExtractor {
    private static let schemes = [
        "vless", "vmess", "hysteria2", "hy2", "tuic", "anytls",
        "ss", "socks5", "socks", "snell", "naive+https", "trojan",
    ]

    static func extract(from text: String) -> [String] {
        var found: [String] = []
        var seen = Set<String>()

        let schemePattern = schemes.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        // 节点链接 + http(s) 订阅链接；链接里不含空白和引号类字符
        let pattern = "(?:\(schemePattern))://[^\\s\"'<>\\[\\]{}|]+|https?://[^\\s\"'<>\\[\\]{}|]+"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let matchRange = Range(match.range, in: text) else { continue }
            var link = String(text[matchRange])
            // 去掉句尾标点误吞
            while let last = link.last, "，。；、,.);".contains(last) {
                link.removeLast()
            }
            // 脚本/生成器/证书脚本等说明链接不是节点，过滤掉
            if link.contains("raw.githubusercontent.com") { continue }
            if link.contains("yonggekkk.github.io") { continue }
            if link.contains("github.com/yonggekkk") { continue }
            if link.hasSuffix(".sh") { continue }
            // http(s) 只保留订阅类链接（含 sub 或 txt/json/yaml 结尾）
            if link.hasPrefix("http://") || link.hasPrefix("https://") {
                let lower = link.lowercased()
                let isSubscription = lower.contains("sub")
                    || lower.hasSuffix(".txt") || lower.hasSuffix(".json")
                    || lower.hasSuffix(".yaml") || lower.hasSuffix(".yml")
                if !isSubscription { continue }
            }
            if seen.insert(link).inserted {
                found.append(link)
            }
        }
        return found
    }

    /// 给链接生成注释：协议 · 端口（443/80/自定义）· 传输/安全 · 节点名；订阅标文件名。
    static func annotate(_ link: String) -> String {
        if link.hasPrefix("http://") || link.hasPrefix("https://") {
            let components = URLComponents(string: link)
            let file = components?.path.split(separator: "/").last.map(String.init) ?? ""
            let kind: String
            switch file.lowercased() {
            case "jhsub.txt": kind = "聚合订阅"
            case "sbox.json": kind = "Sing-box 订阅"
            case "clash.yaml", "clash.yml": kind = "Clash 订阅"
            default: kind = "订阅链接"
            }
            var parts = [kind]
            if let port = components?.port { parts.append("端口 \(port)") }
            if !file.isEmpty { parts.append(file) }
            return parts.joined(separator: " · ")
        }

        let scheme = link.components(separatedBy: "://").first?.lowercased() ?? ""
        let protocolNames = [
            "vless": "VLESS", "vmess": "VMess", "hysteria2": "Hysteria2", "hy2": "Hysteria2",
            "tuic": "TUIC", "anytls": "AnyTLS", "ss": "Shadowsocks", "socks5": "Socks5",
            "socks": "Socks5", "snell": "Snell", "naive+https": "NaiveProxy", "trojan": "Trojan",
        ]
        var parts = [protocolNames[scheme] ?? scheme.uppercased()]

        if scheme == "vmess" {
            // vmess 是 base64 JSON，端口和名称在里面
            let payload = String(link.dropFirst("vmess://".count))
            if let data = Data(base64Encoded: payload),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let port = json["port"] { parts.append("端口 \(port)") }
                if let net = json["net"] as? String, !net.isEmpty { parts.append(net) }
                if let host = json["host"] as? String,
                   host.contains("trycloudflare") || host.contains("cfargotunnel") {
                    parts.append("Argo 隧道")
                }
                if let ps = json["ps"] as? String, !ps.isEmpty { parts.append(ps) }
            }
            return parts.joined(separator: " · ")
        }

        let components = URLComponents(string: link)
        if let port = components?.port {
            parts.append(port == 443 || port == 80 ? "\(port) 端口" : "端口 \(port)")
        }
        let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).compactMap { item in
            item.value.map { (item.name.lowercased(), $0) }
        })
        if let type = query["type"], !type.isEmpty { parts.append(type) }
        if let security = query["security"], !security.isEmpty { parts.append(security) }
        let hostText = [components?.host ?? "", query["host"] ?? "", query["sni"] ?? ""].joined(separator: " ")
        if hostText.contains("trycloudflare") || hostText.contains("cfargotunnel") {
            parts.append("Argo 隧道")
        }
        if let fragment = components?.fragment, !fragment.isEmpty {
            parts.append(fragment.removingPercentEncoding ?? fragment)
        }
        return parts.joined(separator: " · ")
    }
}
