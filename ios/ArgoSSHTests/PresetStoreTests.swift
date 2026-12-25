import XCTest
@testable import ArgoSSH

final class PresetStoreTests: XCTestCase {

    /// 每台服务器一份预设：存 A 不影响 B，读回来各是各的。
    func testPresetsAreIsolatedPerServer() {
        let a = UUID(), b = UUID()
        defer { PresetStore.delete(serverID: a); PresetStore.delete(serverID: b) }

        var configA = DeployConfig(); configA.name = "大阪"
        var configB = DeployConfig(); configB.name = "洛杉矶"
        PresetStore.save(configA, serverID: a)
        PresetStore.save(configB, serverID: b)

        XCTAssertEqual(PresetStore.load(serverID: a).name, "大阪")
        XCTAssertEqual(PresetStore.load(serverID: b).name, "洛杉矶")

        // 改 A 不串到 B
        configA.name = "大阪改"
        PresetStore.save(configA, serverID: a)
        XCTAssertEqual(PresetStore.load(serverID: b).name, "洛杉矶")
    }

    /// 删一台的预设不影响另一台。
    func testDeleteOnlyOwnPreset() {
        let a = UUID(), b = UUID()
        defer { PresetStore.delete(serverID: a); PresetStore.delete(serverID: b) }
        var configB = DeployConfig(); configB.name = "凤凰城"
        PresetStore.save(configB, serverID: b)
        PresetStore.delete(serverID: a)
        XCTAssertEqual(PresetStore.load(serverID: b).name, "凤凰城")
    }
}

extension PresetStoreTests {
    func testNewServerDoesNotInheritLegacyPreset() {
        // 旧版全局预设里存着置顶服务器的命令，新服务器绝不能继承它
        var legacy = DeployConfig()
        legacy.name = "置顶机"
        var vl = legacy.state(for: "vlpt"); vl.enabled = true
        legacy.setState(vl, for: "vlpt")
        let data = try! JSONEncoder().encode(legacy)
        UserDefaults.standard.set(data, forKey: "deployPreset.v1")
        let fresh = ServerProfile(name: "新机", host: "203.0.113.9", port: 22, username: "root")
        defer { PresetStore.delete(serverID: fresh.id) }
        let loaded = PresetStore.load(server: fresh)
        XCTAssertTrue(loaded.enabledVariables.isEmpty, "新服务器串到了旧全局预设")
        XCTAssertNil(UserDefaults.standard.data(forKey: "deployPreset.v1"), "旧全局预设应被清掉")
    }
}
