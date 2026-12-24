import XCTest
@testable import ArgoSSH

final class CommandBuilderTests: XCTestCase {

    private func configWith(_ variable: String, port: String = "") -> DeployConfig {
        var config = DeployConfig()
        config.setState(ProtocolState(enabled: true, port: port), for: variable)
        return config
    }

    // MARK: - 转义

    func testShellQuotingEscapesSingleQuote() {
        XCTAssertEqual(CommandBuilder.shellQuoted("a'b"), "'a'\\''b'")
        XCTAssertEqual(CommandBuilder.shellQuoted("plain"), "'plain'")
        XCTAssertEqual(CommandBuilder.shellQuoted(""), "''")
        // 注入尝试必须被单引号包住，不能变成独立命令
        XCTAssertEqual(
            CommandBuilder.shellQuoted("x'; rm -rf /; echo '"),
            "'x'\\''; rm -rf /; echo '\\'''"
        )
    }

    func testUserInputIsQuotedInCommand() {
        var config = configWith("vlpt")
        config.name = "a'; reboot; echo '"
        let command = CommandBuilder.deployCommand(config)
        XCTAssertTrue(command.contains("name='a'\\''; reboot; echo '\\'''"))
        XCTAssertFalse(command.contains("name=a';"))
    }

    // MARK: - 空端口 = 随机

    func testEmptyPortStillEnablesProtocol() {
        let command = CommandBuilder.deployCommand(configWith("vlpt", port: ""))
        XCTAssertTrue(command.hasPrefix("vlpt='' "))
        XCTAssertTrue(command.hasSuffix(CommandBuilder.scriptCommand))
    }

    func testFixedPort() {
        let command = CommandBuilder.deployCommand(configWith("hypt", port: "8443"))
        XCTAssertTrue(command.contains("hypt='8443'"))
    }

    func testPortValidation() {
        XCTAssertTrue(CommandBuilder.isValidPort(""))
        XCTAssertTrue(CommandBuilder.isValidPort("443"))
        XCTAssertTrue(CommandBuilder.isValidPort("65535"))
        XCTAssertFalse(CommandBuilder.isValidPort("0"))
        XCTAssertFalse(CommandBuilder.isValidPort("65536"))
        XCTAssertFalse(CommandBuilder.isValidPort("abc"))
        XCTAssertFalse(CommandBuilder.isValidPort("80;reboot"))
    }

    func testNoProtocolSelectedIsInvalid() {
        let problems = CommandBuilder.validate(DeployConfig())
        XCTAssertFalse(problems.isEmpty)
    }

    // MARK: - Argo 校验

    func testArgoRequiresProtocolEnabled() {
        var config = configWith("vlpt")
        config.argoMode = "vwpt" // vwpt 没启用
        let problems = CommandBuilder.validate(config)
        XCTAssertTrue(problems.contains { $0.contains("Argo") })
    }

    func testArgoOKWhenProtocolEnabled() {
        var config = configWith("vwpt")
        config.argoMode = "vwpt"
        XCTAssertTrue(CommandBuilder.validate(config).isEmpty)
        let command = CommandBuilder.deployCommand(config)
        XCTAssertTrue(command.contains("argo='vwpt'"))
        XCTAssertTrue(command.contains("agqc=''")) // TCP 模式
    }

    func testArgoXhttpRequiresFixedTunnel() {
        var config = configWith("vxpt")
        config.argoMode = "vxpt"
        XCTAssertFalse(CommandBuilder.validate(config).isEmpty)
        config.agn = "argo.example.com"
        config.agk = "eyToken"
        XCTAssertTrue(CommandBuilder.validate(config).isEmpty)
    }

    // MARK: - 维护命令

    func testMaintenanceCommands() {
        let config = DeployConfig()
        XCTAssertEqual(
            CommandBuilder.maintenanceCommand("list", config: config),
            "\(CommandBuilder.scriptCommand) list"
        )
        var v4 = DeployConfig()
        v4.ippz = "4"
        XCTAssertEqual(
            CommandBuilder.maintenanceCommand("list", config: v4),
            "ippz='4' \(CommandBuilder.scriptCommand) list"
        )
        let reset = CommandBuilder.resetCommand(configWith("tupt", port: "9000"))
        XCTAssertTrue(reset.hasSuffix(" rep"))
        XCTAssertTrue(reset.contains("tupt='9000'"))
    }

    // MARK: - 命令反解析

    func testParsePastedCommand() {
        let text = "vlpt=\"\" hypt='8443' uuid='abc-123' argo='vwpt' agqc='' vwpt='' bash <(wget -qO- https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)"
        let result = CommandParser.parse(text)
        XCTAssertNotNil(result)
        let config = result!.config
        XCTAssertTrue(config.state(for: "vlpt").enabled)
        XCTAssertEqual(config.state(for: "hypt").port, "8443")
        XCTAssertTrue(config.state(for: "vwpt").enabled)
        XCTAssertEqual(config.uuid, "abc-123")
        XCTAssertEqual(config.argoMode, "vwpt")
        XCTAssertEqual(config.commandType, "wget")
    }

    func testParseTrioMutualExclusion() {
        let text = "vwpt='' vmpt='' argo='vmpt' bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)"
        let config = CommandParser.parse(text)!.config
        XCTAssertTrue(config.state(for: "vmpt").enabled)
        XCTAssertFalse(config.state(for: "vwpt").enabled)
    }

    // MARK: - 链接提取

    func testLinkExtraction() {
        let output = """
        节点链接：
        vless://uuid@example.com:443?security=reality#node1
        hysteria2://pass@example.com:8443?sni=apple.com#hy2
        订阅：https://example.com:2096/sub/abc
        脚本地址 https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh 不要提取
        重复 vless://uuid@example.com:443?security=reality#node1
        """
        let links = LinkExtractor.extract(from: output)
        XCTAssertEqual(links.count, 3)
        XCTAssertTrue(links[0].hasPrefix("vless://"))
        XCTAssertTrue(links.contains { $0.hasPrefix("hysteria2://") })
        XCTAssertTrue(links.contains { $0.contains("/sub/") })
    }

    func testExtractRecoveredCommand() {
        let log = """
        上次输入的完整脚本：vlpt="443" hypt="" bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)
        Argosbx脚本一键SSH命令生器在线网址：https://yonggekkk.github.io/argosbx/
        """
        let recovered = CommandParser.extractRecoveredCommand(from: log)
        XCTAssertNotNil(recovered)
        XCTAssertTrue(recovered?.contains("vlpt=") == true)
        XCTAssertNil(CommandParser.extractRecoveredCommand(from: "提示：未安装argosbx脚本"))
    }

    func testLinkFilteringAndAnnotation() {
        let output = """
        生成器 https://yonggekkk.github.io/argosbx/
        证书 https://raw.githubusercontent.com/yonggekkk/acme-yg/main/acme.sh
        vless://uuid@host:443?security=reality&type=tcp#vl-reality
        vless://uuid@host:80?type=ws#vl-ws
        http://1.2.3.4:55120/abc/jhsub.txt
        """
        let links = LinkExtractor.extract(from: output)
        XCTAssertEqual(links.count, 3)
        XCTAssertTrue(LinkExtractor.annotate(links[0]).contains("443 端口"))
        XCTAssertTrue(LinkExtractor.annotate(links[1]).contains("80 端口"))
        XCTAssertTrue(LinkExtractor.annotate(links[2]).contains("聚合订阅"))
    }
}
