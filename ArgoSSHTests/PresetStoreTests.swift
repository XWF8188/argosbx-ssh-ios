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
