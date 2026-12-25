import Foundation

/// 一个可选协议：变量名就是 argosbx 脚本认的环境变量名。
struct ProtocolOption: Identifiable, Hashable {
    let variable: String   // 如 vlpt
    let title: String      // 如 Vless-tcp-reality-enc
    let group: Group

    var id: String { variable }

    enum Group: String, CaseIterable {
        case xray = "Xray 协议"
        case singbox = "Sing-box 协议"
    }
}

/// 15 个协议的目录，顺序和官方生成器一致。
enum ProtocolCatalog {
    static let all: [ProtocolOption] = [
        // Xray
        .init(variable: "vlpt", title: "Vless-tcp-reality-enc", group: .xray),
        .init(variable: "xhpt", title: "Vless-xhttp-reality-enc", group: .xray),
        .init(variable: "vxpt", title: "Vless-xhttp-enc", group: .xray),
        .init(variable: "vwpt", title: "Vless-ws-enc", group: .xray),
        .init(variable: "xupt", title: "Vless-xhttp-tls-UDP", group: .xray),
        .init(variable: "xcpt", title: "Vless-xhttp-tls-TCP/UDP", group: .xray),
        // Sing-box
        .init(variable: "vmpt", title: "Vmess-ws", group: .singbox),
        .init(variable: "hypt", title: "Hysteria2", group: .singbox),
        .init(variable: "tupt", title: "Tuic", group: .singbox),
        .init(variable: "anpt", title: "AnyTLS", group: .singbox),
        .init(variable: "snpt", title: "Snell-v6", group: .singbox),
        .init(variable: "nvpt", title: "Naiveproxy", group: .singbox),
        .init(variable: "arpt", title: "Any-reality", group: .singbox),
        .init(variable: "sspt", title: "Shadowsocks-2022", group: .singbox),
        .init(variable: "sopt", title: "Socks5", group: .singbox),
    ]

    static func options(in group: ProtocolOption.Group) -> [ProtocolOption] {
        all.filter { $0.group == group }
    }
}

/// 单个协议的开关 + 端口（端口留空 = 脚本随机分配）。
struct ProtocolState: Codable, Equatable {
    var enabled: Bool = false
    var port: String = ""
}

/// WARP 出站组合，取值与官方生成器一致，空字符串 = 不套 WARP。
struct WarpOption: Identifiable, Hashable {
    let value: String
    let title: String
    var id: String { value.isEmpty ? "none" : value }

    static let all: [WarpOption] = [
        .init(value: "", title: "不套 WARP（服务器本地 IP 出站）"),
        .init(value: "s", title: "Sing-box 套 WARP IPv4+IPv6，Xray 本地 IP"),
        .init(value: "s4", title: "Sing-box 套 WARP IPv4，Xray 本地 IP"),
        .init(value: "s6", title: "Sing-box 套 WARP IPv6，Xray 本地 IP"),
        .init(value: "x", title: "Sing-box 本地 IP，Xray 套 WARP IPv4+IPv6"),
        .init(value: "x4", title: "Sing-box 本地 IP，Xray 套 WARP IPv4"),
        .init(value: "x6", title: "Sing-box 本地 IP，Xray 套 WARP IPv6"),
        .init(value: "s4x4", title: "Sing-box + Xray 同时套 WARP IPv4"),
        .init(value: "s4x6", title: "Sing-box 套 WARP IPv4，Xray 套 WARP IPv6"),
        .init(value: "s6x4", title: "Sing-box 套 WARP IPv6，Xray 套 WARP IPv4"),
        .init(value: "s6x6", title: "Sing-box + Xray 同时套 WARP IPv6"),
        .init(value: "sx4", title: "Sing-box 套 WARP IPv4+IPv6，Xray 套 WARP IPv4"),
        .init(value: "sx6", title: "Sing-box 套 WARP IPv4+IPv6，Xray 套 WARP IPv6"),
        .init(value: "s4x", title: "Sing-box 套 WARP IPv4，Xray 套 WARP IPv4+IPv6"),
        .init(value: "s6x", title: "Sing-box 套 WARP IPv6，Xray 套 WARP IPv4+IPv6"),
        .init(value: "sx", title: "Sing-box + Xray 同时套 WARP IPv4+IPv6"),
    ]
}

/// 部署参数全集，可 Codable 存本地当预设，下次打开沿用。
struct DeployConfig: Codable, Equatable {
    var protocols: [String: ProtocolState] = [:]

    // 全局参数
    var uuid: String = ""                 // 留空脚本随机生成
    var reym: String = "apple.com"        // Reality 域名
    var name: String = ""                 // 节点名称前缀，留空用协议名
    var warp: String = ""                 // WarpOption.value

    // 订阅
    var subEnabled: Bool = false
    var subid: String = ""                // 订阅密码，留空默认用 uuid 路径
    var subpt: String = ""                // 订阅端口，留空随机

    // Argo 隧道
    var argoMode: String = ""             // "" 不开 / vmpt / vwpt / vxpt
    var agn: String = ""                  // 固定隧道 CF 域名，留空临时隧道
    var agk: String = ""                  // 固定隧道 Token
    var agqcUDP: Bool = false             // true = UDP(QUIC) 模式，false = TCP

    // 高级
    var cfip: String = ""                 // CDN 优选 IP/域名，留空默认
    var cdnym: String = ""                // CF 解析 IP 的域名
    var alns: Bool = false                // 域名 IP 证书 TLS
    var hyjpt: String = ""                // Hysteria2 端口跳跃，如 20000:30000
    var ippz: String = ""                 // "" 自动 / "4" / "6"
    var oap: Bool = false                 // 开放所有端口（清防火墙）

    // 命令类型（可选字段，兼容旧预设）：nil/"curl" 用 curl，"wget" 用 wget
    var commandType: String? = nil

    func state(for variable: String) -> ProtocolState {
        protocols[variable] ?? ProtocolState()
    }

    mutating func setState(_ state: ProtocolState, for variable: String) {
        protocols[variable] = state
    }

    var enabledVariables: [String] {
        ProtocolCatalog.all.map(\.variable).filter { state(for: $0).enabled }
    }
}

/// 预设的本地存取：每台服务器一份，各管各的。
enum PresetStore {
    private static let legacyKey = "deployPreset.v1"
    private static func key(for serverID: UUID) -> String { "deployPreset.v2.\(serverID.uuidString)" }

    static func load(serverID: UUID) -> DeployConfig {
        // 只认本机专属预设。旧的全局预设会让新服务器串到置顶那台的命令，已废弃并清掉
        UserDefaults.standard.removeObject(forKey: legacyKey)
        for k in [key(for: serverID)] {
            if let data = UserDefaults.standard.data(forKey: k),
               let config = try? JSONDecoder().decode(DeployConfig.self, from: data) {
                return config
            }
        }
        return DeployConfig()
    }

    static func save(_ config: DeployConfig, serverID: UUID) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: key(for: serverID))
    }

    // 按主机地址再存一份兜底：服务器条目重建/ID 变化时预设不丢
    private static func hostKey(for server: ServerProfile) -> String {
        "deployPreset.v3.\(server.host):\(server.port)"
    }

    static func load(server: ServerProfile) -> DeployConfig {
        for k in [key(for: server.id), hostKey(for: server)] {
            if let data = UserDefaults.standard.data(forKey: k),
               let config = try? JSONDecoder().decode(DeployConfig.self, from: data),
               !config.enabledVariables.isEmpty {
                return config
            }
        }
        return load(serverID: server.id)
    }

    static func save(_ config: DeployConfig, server: ServerProfile) {
        save(config, serverID: server.id)
        guard !config.enabledVariables.isEmpty,
              let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: hostKey(for: server))
    }

    static func delete(serverID: UUID) {
        UserDefaults.standard.removeObject(forKey: key(for: serverID))
    }
}
