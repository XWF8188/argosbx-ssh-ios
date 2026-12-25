import Foundation
import CryptoKit
import NIOCore
import NIOSSH
import BigInt

/// rsa-sha2-256 / rsa-sha2-512 主机密钥支持。
/// Citadel 自带的 RSA 只支持老的 ssh-rsa（SHA-1），现代 OpenSSH 服务器
/// 只提供 rsa-sha2-256/512；只有 RSA 主机密钥的服务器因此协商失败
/// （keyExchangeNegotiationFailure）。这里补上 SHA-2 变体，注册后
/// 这类服务器不用再手动补 ed25519/ecdsa 主机密钥也能直连。
/// 验签走 RSASSA-PKCS1-v1_5：m = s^e mod n，核对填充与 DigestInfo。

private enum RSASHA2Core {
    struct KeyMaterial {
        var exponent: BigUInt
        var modulus: BigUInt
        var exponentBytes: [UInt8]
        var modulusBytes: [UInt8]
    }

    static func readKey(from buffer: inout ByteBuffer) throws -> KeyMaterial {
        guard let e = readSSHBytes(&buffer), let n = readSSHBytes(&buffer) else {
            throw RSAError.invalidFormat
        }
        return KeyMaterial(
            exponent: BigUInt(Data(e)),
            modulus: BigUInt(Data(n)),
            exponentBytes: e,
            modulusBytes: n
        )
    }

    static func writeKey(_ key: KeyMaterial, to buffer: inout ByteBuffer) -> Int {
        var written = 0
        written += writeSSHBytes(key.exponentBytes, to: &buffer)
        written += writeSSHBytes(key.modulusBytes, to: &buffer)
        return written
    }

    static func rawRepresentation(_ key: KeyMaterial) -> Data {
        var buffer = ByteBuffer()
        _ = writeKey(key, to: &buffer)
        return Data(buffer.readBytes(length: buffer.readableBytes) ?? [])
    }

    static func readSSHBytes(_ buffer: inout ByteBuffer) -> [UInt8]? {
        guard let length = buffer.readInteger(as: UInt32.self),
              let bytes = buffer.readBytes(length: Int(length)) else {
            return nil
        }
        return bytes
    }

    static func writeSSHBytes(_ bytes: [UInt8], to buffer: inout ByteBuffer) -> Int {
        var written = buffer.writeInteger(UInt32(bytes.count))
        written += buffer.writeBytes(bytes)
        return written
    }

    /// PKCS#1 v1.5 验签。digestInfoPrefix 是对应哈希的 DigestInfo 前缀。
    static func verify(
        key: KeyMaterial,
        signature: Data,
        data: Data,
        digest: Data,
        digestInfoPrefix: [UInt8]
    ) -> Bool {
        let modulusByteCount = (key.modulus.bitWidth + 7) / 8
        guard signature.count == modulusByteCount, key.modulus > 0 else { return false }
        let m = BigUInt(signature).power(key.exponent, modulus: key.modulus)
        var encoded = Array(m.serialize())
        guard encoded.count <= modulusByteCount else { return false }
        encoded = [UInt8](repeating: 0, count: modulusByteCount - encoded.count) + encoded

        let tail = digestInfoPrefix + Array(digest)
        guard encoded.count >= tail.count + 11 else { return false }
        guard encoded[0] == 0x00, encoded[1] == 0x01 else { return false }
        let separatorIndex = encoded.count - tail.count - 1
        guard encoded[separatorIndex] == 0x00 else { return false }
        guard encoded[2..<separatorIndex].allSatisfy({ $0 == 0xFF }) else { return false }
        return Array(encoded[(separatorIndex + 1)...]) == tail
    }

    enum RSAError: Error {
        case invalidFormat
    }
}

// MARK: - rsa-sha2-256

struct RSASHA256Signature: NIOSSHSignatureProtocol {
    static let signaturePrefix = "rsa-sha2-256"
    let rawRepresentation: Data

    init(rawRepresentation: Data) {
        self.rawRepresentation = rawRepresentation
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        RSASHA2Core.writeSSHBytes(Array(rawRepresentation), to: &buffer)
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSASHA256Signature {
        guard let bytes = RSASHA2Core.readSSHBytes(&buffer) else {
            throw RSASHA2Core.RSAError.invalidFormat
        }
        return RSASHA256Signature(rawRepresentation: Data(bytes))
    }
}

struct RSASHA256PublicKey: NIOSSHPublicKeyProtocol {
    static let publicKeyPrefix = "rsa-sha2-256"
    private let key: RSASHA2Core.KeyMaterial

    private init(key: RSASHA2Core.KeyMaterial) {
        self.key = key
    }

    var rawRepresentation: Data {
        RSASHA2Core.rawRepresentation(key)
    }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        guard let signature = signature as? RSASHA256Signature else { return false }
        let digest = Data(SHA256.hash(data: Data(data)))
        return RSASHA2Core.verify(
            key: key,
            signature: signature.rawRepresentation,
            data: Data(data),
            digest: digest,
            digestInfoPrefix: [0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20]
        )
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        RSASHA2Core.writeKey(key, to: &buffer)
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSASHA256PublicKey {
        RSASHA256PublicKey(key: try RSASHA2Core.readKey(from: &buffer))
    }
}

// MARK: - rsa-sha2-512

struct RSASHA512Signature: NIOSSHSignatureProtocol {
    static let signaturePrefix = "rsa-sha2-512"
    let rawRepresentation: Data

    init(rawRepresentation: Data) {
        self.rawRepresentation = rawRepresentation
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        RSASHA2Core.writeSSHBytes(Array(rawRepresentation), to: &buffer)
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSASHA512Signature {
        guard let bytes = RSASHA2Core.readSSHBytes(&buffer) else {
            throw RSASHA2Core.RSAError.invalidFormat
        }
        return RSASHA512Signature(rawRepresentation: Data(bytes))
    }
}

struct RSASHA512PublicKey: NIOSSHPublicKeyProtocol {
    static let publicKeyPrefix = "rsa-sha2-512"
    private let key: RSASHA2Core.KeyMaterial

    private init(key: RSASHA2Core.KeyMaterial) {
        self.key = key
    }

    var rawRepresentation: Data {
        RSASHA2Core.rawRepresentation(key)
    }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        guard let signature = signature as? RSASHA512Signature else { return false }
        let digest = Data(SHA512.hash(data: Data(data)))
        return RSASHA2Core.verify(
            key: key,
            signature: signature.rawRepresentation,
            data: Data(data),
            digest: digest,
            digestInfoPrefix: [0x30, 0x51, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03, 0x05, 0x00, 0x04, 0x40]
        )
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        RSASHA2Core.writeKey(key, to: &buffer)
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSASHA512PublicKey {
        RSASHA512PublicKey(key: try RSASHA2Core.readKey(from: &buffer))
    }
}
