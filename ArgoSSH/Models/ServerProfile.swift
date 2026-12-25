import Foundation

/// 一台 VPS 的 SSH 连接信息。密码不放在这里，单独存 Keychain（见 KeychainStore）。
struct ServerProfile: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String = ""
    var host: String = ""
    var port: Int = 22
    var username: String = "root"

    var displayName: String {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? host : name
    }

    /// 表单校验，返回中文错误提示；nil 表示没问题。
    var validationError: String? {
        if host.trimmingCharacters(in: .whitespaces).isEmpty {
            return "主机不能为空，填 VPS 的 IP 或域名。"
        }
        if username.trimmingCharacters(in: .whitespaces).isEmpty {
            return "用户名不能为空，一般是 root。"
        }
        if !(1...65535).contains(port) {
            return "SSH 端口要在 1-65535 之间。"
        }
        return nil
    }
}

/// 服务器列表的本地存储：UserDefaults 里存 Codable JSON，不含密码。
@MainActor
final class ServerStore: ObservableObject {
    @Published private(set) var servers: [ServerProfile] = []

    private let defaultsKey = "servers.v1"

    init() {
        load()
    }

    func add(_ server: ServerProfile) {
        servers.append(server)
        save()
    }

    func update(_ server: ServerProfile) {
        guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return }
        servers[index] = server
        save()
    }

    /// 主页排序：把服务器上移/下移一位并持久化
    func move(_ server: ServerProfile, by offset: Int) {
        guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return }
        let target = index + offset
        guard servers.indices.contains(target) else { return }
        servers.swapAt(index, target)
        save()
    }

    func delete(_ server: ServerProfile) {
        servers.removeAll { $0.id == server.id }
        KeychainStore.deletePassword(for: server.id)
        HostKeyStore.forget(host: server.host, port: server.port)
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([ServerProfile].self, from: data) else {
            return
        }
        servers = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(servers) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
