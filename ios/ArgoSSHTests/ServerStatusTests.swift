import XCTest
@testable import ArgoSSH

final class ServerStatusTests: XCTestCase {

    func testParseProbeOutput() {
        let output = """
        os=Alpine Linux v3.22
        uptime=5270400
        load=0.10 0.20 0.30
        cores=1
        mem=262144 131072
        disk=1048576 524288
        cpu1=cpu  100 0 100 800 0 0 0 0 0 0
        net1=1000000 2000000
        cpu2=cpu  150 0 150 900 0 0 0 0 0 0
        net2=1001024 2002048
        """
        let status = ServerStatus.parse(output)
        XCTAssertEqual(status.osName, "Alpine Linux v3.22")
        XCTAssertEqual(status.cores, 1)
        XCTAssertEqual(status.uptimeSeconds, 5270400)
        XCTAssertEqual(status.load1, 0.10, accuracy: 0.001)
        // 内存用了一半
        XCTAssertEqual(status.memPercent, 50, accuracy: 0.01)
        XCTAssertEqual(status.diskPercent, 50, accuracy: 0.01)
        // CPU: 总增量 200，idle 增量 100 → 50%
        XCTAssertEqual(status.cpuPercent, 50, accuracy: 0.01)
        XCTAssertEqual(status.netRxBytesPerSec, 1024, accuracy: 0.01)
        XCTAssertEqual(status.netTxBytesPerSec, 2048, accuracy: 0.01)
        XCTAssertEqual(status.netRxTotalBytes, 1001024)
    }

    func testParseEmptyOutputDoesNotCrash() {
        let status = ServerStatus.parse("")
        XCTAssertEqual(status.memTotalKB, 0)
        XCTAssertEqual(status.cpuPercent, 0)
    }

    func testFormatBytes() {
        XCTAssertEqual(ServerStatus.formatBytes(512), "512 B")
        XCTAssertEqual(ServerStatus.formatBytes(1536), "1.5 K")
        XCTAssertEqual(ServerStatus.formatBytes(5 * 1024 * 1024), "5.0 M")
    }
}
