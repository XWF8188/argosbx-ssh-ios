import Foundation
import CryptoKit
import Citadel
import NIOCore
import NIOSSH

/// host key 的本地记录（TOFU：首次连接记下，之后不一致就拒绝）。
enum HostKeyStore {
    private static func key(host: String, port: Int) -> String {
        "hostkey.\(host.lowercased()):\(port)"
    }

    static func storedKey(host: String, port: Int) -> String? {
        UserDefaults.standard.string(forKey: key(host: host, port: port))
    }

    static func store(_ publicKey: String, host: String, port: Int) {
        UserDefaults.standard.set(publicKey, forKey: key(host: host, port: port))
    }

    static func forget(host: String, port: Int) {
        UserDefaults.standard.removeObject(forKey: key(host: host, port: port))
    }

    /// OpenSSH 风格指纹：SHA256:<base64>（去掉末尾 =）。
    static func fingerprint(ofOpenSSHPublicKey publicKey: String) -> String {
        let parts = publicKey.split(separator: " ")
        guard parts.count >= 2, let data = Data(base64Encoded: String(parts[1])) else {
            return publicKey
        }
        let digest = SHA256.hash(data: data)
        let base64 = Data(digest).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(base64)"
    }
}

struct HostKeyMismatchError: Error {}

/// Citadel 的 .custom 委托入口：把服务器出示的 host key 和本地记录比对。
final class TOFUHostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    enum Outcome {
        case firstSeen(fingerprint: String)
        case matched(fingerprint: String)
        case mismatched(storedFingerprint: String, presentedFingerprint: String)
    }

    private let host: String
    private let port: Int
    private let lock = NSLock()
    private var _outcome: Outcome?

    var outcome: Outcome? {
        lock.lock()
        defer { lock.unlock() }
        return _outcome
    }

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = String(openSSHPublicKey: hostKey)
        let fingerprint = HostKeyStore.fingerprint(ofOpenSSHPublicKey: presented)

        if let stored = HostKeyStore.storedKey(host: host, port: port) {
            if stored == presented {
                setOutcome(.matched(fingerprint: fingerprint))
                validationCompletePromise.succeed(())
            } else {
                setOutcome(.mismatched(
                    storedFingerprint: HostKeyStore.fingerprint(ofOpenSSHPublicKey: stored),
                    presentedFingerprint: fingerprint
                ))
                validationCompletePromise.fail(HostKeyMismatchError())
            }
        } else {
            HostKeyStore.store(presented, host: host, port: port)
            setOutcome(.firstSeen(fingerprint: fingerprint))
            validationCompletePromise.succeed(())
        }
    }

    private func setOutcome(_ outcome: Outcome) {
        lock.lock()
        _outcome = outcome
        lock.unlock()
    }
}

/// SSH 执行过程抛给界面的事件。
enum SSHRunEvent {
    case log(String)          // 一段原始输出（可能不以换行结尾）
    case notice(String)       // App 自己的提示，如 host key 指纹
    case finished             // 命令正常结束（退出码 0）
    case failed(String)       // 中文大白话错误
}

enum SSHService {
    /// 连接服务器并流式执行命令。取消订阅（界面点断开）会断开 SSH。
    /// 命令统一用 bash -c 包一层，保证 <(curl ...) 进程替换在任何登录 shell 下都能跑。
    static func run(server: ServerProfile, password: String, command: String) -> AsyncStream<SSHRunEvent> {
        AsyncStream { continuation in
            let task = Task {
                let delegate = TOFUHostKeyDelegate(host: server.host, port: server.port)
                var settings = SSHClientSettings(
                    host: server.host,
                    port: server.port,
                    authenticationMethod: {
                        .passwordBased(username: server.username, password: password)
                    },
                    hostKeyValidator: .custom(delegate)
                )
                settings.connectTimeout = .seconds(20)
                // 启用全部算法（含 AES-CTR、DH group14、RSA 主机密钥等兼容项）：
                // 有些服务器 SSH 配置只提供这些，默认集会 keyExchangeNegotiationFailure。
                // 协商优先选现代算法，兼容项只在服务器别无选择时才用上。
                var algorithms = SSHAlgorithms.all
                // .all 只带老的 ssh-rsa（SHA-1）；再补 rsa-sha2-256/512，
                // 只有 RSA 主机密钥的服务器也能直连，不用手动补 ed25519。
                algorithms.publicKeyAlgorihtms = .add([
                    (Insecure.RSA.PublicKey.self, Insecure.RSA.Signature.self),
                    (RSASHA256PublicKey.self, RSASHA256Signature.self),
                    (RSASHA512PublicKey.self, RSASHA512Signature.self),
                ])
                settings.algorithms = algorithms

                var client: SSHClient?
                do {
                    continuation.yield(.notice("正在连接 \(server.host):\(server.port) …"))
                    let connected = try await SSHClient.connect(to: settings)
                    client = connected

                    switch delegate.outcome {
                    case .firstSeen(let fingerprint):
                        continuation.yield(.notice("首次连接，已记录服务器指纹 \(fingerprint)，以后指纹变了会拒绝连接。"))
                    case .matched(let fingerprint):
                        continuation.yield(.notice("服务器指纹核对通过 \(fingerprint)"))
                    case .mismatched, .none:
                        break
                    }

                    continuation.yield(.notice("已连接，开始执行…"))
                    let wrapped = "bash -c \(CommandBuilder.shellQuoted(command))"
                    let stream = try await connected.executeCommandStream(wrapped)
                    for try await event in stream {
                        try Task.checkCancellation()
                        switch event {
                        case .stdout(let buffer), .stderr(let buffer):
                            let text = String(decoding: buffer.readableBytesView, as: UTF8.self)
                            if !text.isEmpty {
                                continuation.yield(.log(text))
                            }
                        }
                    }
                    continuation.yield(.finished)
                } catch is CancellationError {
                    continuation.yield(.failed("已断开。注意：服务器上的脚本可能还在继续跑，断开只是关掉这边的连接。"))
                } catch {
                    continuation.yield(.failed(friendlyMessage(for: error, delegate: delegate, server: server)))
                }

                if let client {
                    try? await client.close()
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    struct StatusError: Error {
        let message: String
    }

    /// 拉一台服务器的实时状态（CPU/内存/硬盘/网速/负载/运行时间）。
    static func fetchStatus(server: ServerProfile, password: String) async throws -> ServerStatus {
        var output = ""
        for await event in run(server: server, password: password, command: ServerStatus.probeCommand) {
            switch event {
            case .log(let text):
                output += text
            case .failed(let message):
                throw StatusError(message: message)
            case .notice, .finished:
                break
            }
        }
        let status = ServerStatus.parse(output)
        if status.memTotalKB == 0, status.osName.isEmpty {
            throw StatusError(message: "没读到服务器状态，可能是系统不支持 /proc（只支持 Linux）。")
        }
        return status
    }

    /// 把英文错误翻成大白话，并给出下一步怎么办。
    static func friendlyMessage(for error: Error, delegate: TOFUHostKeyDelegate, server: ServerProfile) -> String {
        if case .mismatched(let stored, let presented) = delegate.outcome {
            return """
            服务器指纹变了，已拒绝连接。
            之前记录的指纹：\(stored)
            这次出示的指纹：\(presented)
            如果是你重装了系统或换了机器，这是正常的：在服务器列表里删掉这台重新添加，就会重新记录指纹。如果不是你操作的，先别连，检查一下 IP 是不是填错或服务器被动过。
            """
        }
        if error is HostKeyMismatchError {
            return "服务器指纹和之前记录的不一致，已拒绝连接。确认是重装系统后，在服务器列表删掉重加即可重新记录。"
        }
        if let failed = error as? SSHClient.CommandFailed {
            return "命令执行完了，但脚本返回了错误码 \(failed.exitCode)。看上面的日志最后几行，一般会写明原因（比如端口被占用、下载失败）。"
        }

        let text = String(describing: error).lowercased()
        if text.contains("allauthentication") || text.contains("authentication") {
            return "登录失败：用户名或密码不对，或者服务器不允许密码登录。检查一下密码，服务器若只开密钥登录，这个版本还不支持（私钥认证后续版本再加）。"
        }
        if text.contains("connecttimeout") || text.contains("timed out") || text.contains("timeout") {
            return "连接超时：20 秒没连上。检查 IP 和 SSH 端口对不对、服务器开没开机、防火墙有没有放行这个端口。"
        }
        if text.contains("connection refused") || text.contains("econnrefused") {
            return "连接被拒绝：这个端口上没有 SSH 服务。检查 SSH 端口填对没有（不一定是 22）。"
        }
        if text.contains("unknown host") || text.contains("nodename") || text.contains("dns") || text.contains("name resolution") {
            return "域名解析失败：主机名写错了，或者手机当前网络解析不了。换成 IP 试试。"
        }
        if text.contains("invalidhostkey") {
            return "服务器指纹校验没通过，已拒绝连接。确认是重装系统后，在服务器列表删掉重加即可重新记录。"
        }
        if text.contains("channel") {
            return "SSH 通道打开失败，可能是服务器限制了会话数或算法不兼容。稍等一会儿重试，还不行把日志截图发我看。"
        }
        return "连接或执行失败：\(String(reflecting: error))。检查网络和服务器状态后重试。"
    }
}
