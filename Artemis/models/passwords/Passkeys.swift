// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import Foundation
import Security

/// The CBOR WebAuthn needs: maps, integers, byte and text strings.
/// Maps encode in the order given, so callers list keys in CTAP2 canonical order.
nonisolated indirect enum CBOR {
    case int(Int)
    case bytes(Data)
    case text(String)
    case map([(CBOR, CBOR)])

    var encoded: Data {
        switch self {
        case .int(let n): n >= 0 ? Self.head(0, UInt64(n)) : Self.head(1, UInt64(-1 - n))
        case .bytes(let data): Self.head(2, UInt64(data.count)) + data
        case .text(let text): Self.head(3, UInt64(text.utf8.count)) + Data(text.utf8)
        case .map(let pairs):
            pairs.reduce(Self.head(5, UInt64(pairs.count))) { $0 + $1.0.encoded + $1.1.encoded }
        }
    }

    private static func head(_ major: UInt8, _ value: UInt64) -> Data {
        let type = major << 5
        switch value {
        case ..<24: return Data([type | UInt8(value)])
        case ..<0x100: return Data([type | 24, UInt8(value)])
        case ..<0x10000: return Data([type | 25]) + bigEndian(value, 2)
        case ..<0x1_0000_0000: return Data([type | 26]) + bigEndian(value, 4)
        default: return Data([type | 27]) + bigEndian(value, 8)
        }
    }

    static func bigEndian(_ value: UInt64, _ bytes: Int) -> Data {
        Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) })
    }
}

/// A software/enclave platform authenticator: ES256 (-7) and RS256 (-257), "none" attestation, sign count 0.
nonisolated enum Passkeys {
    static let es256 = -7
    static let rs256 = -257
    /// identifies Artemis to relying parties that map authenticator models
    static let aaguid = Data([
        0x7a, 0x1d, 0x3e, 0x52, 0x9b, 0x04, 0x4c, 0x61, 0xa8, 0x2f, 0x5e, 0x13, 0xc6, 0x90, 0x47, 0xd8,
    ])
    static let userPresent: UInt8 = 0x01
    static let userVerified: UInt8 = 0x04
    static let attestedData: UInt8 = 0x40

    /// An rpId (lowercase) is the caller's host or a registrable suffix of it: never a public
    /// suffix, never an IP address.
    static func isValid(rpID: String, for host: String) -> Bool {
        let host = host.lowercased()
        guard !PasswordStore.isIPAddress(rpID), !PasswordStore.isIPAddress(host) else { return false }
        return rpID == host || (host.hasSuffix("." + rpID) && PasswordStore.registrableDomain(rpID) != nil)
    }

    /// serialised in the spec's field order, which relying parties may match byte for byte
    static func clientDataJSON(
        type: String, challenge: String, origin: String, crossOrigin: Bool = false, topOrigin: String? = nil
    ) -> Data {
        func quoted(_ text: String) -> String {
            let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        }
        let top = crossOrigin ? topOrigin.map { ",\"topOrigin\":\(quoted($0))" } ?? "" : ""
        return Data(
            "{\"type\":\(quoted(type)),\"challenge\":\(quoted(challenge)),\"origin\":\(quoted(origin)),\"crossOrigin\":\(crossOrigin)\(top)}"
                .utf8)
    }

    /// `x || y`, 32 bytes each, as `P256...PublicKey.rawRepresentation` gives them
    static func coseKey(_ raw: Data) -> Data {
        CBOR.map([
            (.int(1), .int(2)), (.int(3), .int(-7)), (.int(-1), .int(1)),
            (.int(-2), .bytes(raw.prefix(32))), (.int(-3), .bytes(raw.suffix(32))),
        ]).encoded
    }

    /// COSE RSA key (kty=3, alg=-257) with unsigned big-endian modulus and exponent
    static func coseRSAKey(modulus: Data, exponent: Data) -> Data {
        CBOR.map([
            (.int(1), .int(3)), (.int(3), .int(rs256)),
            (.int(-1), .bytes(modulus)), (.int(-2), .bytes(exponent)),
        ]).encoded
    }

    /// `SHA256(rpId) || flags || signCount(4) [|| AAGUID || credIdLen(2) || credId || COSE key]`
    static func authenticatorData(
        rpID: String, verified: Bool, credential: (id: Data, publicKey: Data)? = nil, coseKey: Data? = nil
    ) -> Data {
        var flags = userPresent | (verified ? userVerified : 0)
        if credential != nil { flags |= attestedData }
        var data = Data(SHA256.hash(data: Data(rpID.utf8))) + [flags] + CBOR.bigEndian(0, 4)
        if let credential {
            let encodedKey = coseKey ?? self.coseKey(credential.publicKey)
            data += aaguid + CBOR.bigEndian(UInt64(credential.id.count), 2) + credential.id + encodedKey
        }
        return data
    }

    static func attestationObject(_ authData: Data) -> Data {
        CBOR.map([
            (.text("fmt"), .text("none")), (.text("attStmt"), .map([])), (.text("authData"), .bytes(authData)),
        ]).encoded
    }

    /// a new ES256 key: the Secure Enclave's when it will make one, else software
    static func makeKey() -> (blob: Data, enclave: Bool, publicKey: P256.Signing.PublicKey) {
        if SecureEnclave.isAvailable, let key = try? SecureEnclave.P256.Signing.PrivateKey() {
            return (key.dataRepresentation, true, key.publicKey)
        }
        let key = P256.Signing.PrivateKey()
        return (key.rawRepresentation, false, key.publicKey)
    }

    /// a new 2048-bit RSA software key for relying parties that require RS256 (-257)
    static func makeRSAKey() -> (blob: Data, cose: Data, spki: Data)? {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
            let privateData = SecKeyCopyExternalRepresentation(key, nil) as Data?,
            let pub = SecKeyCopyPublicKey(key),
            let pkcs1 = SecKeyCopyExternalRepresentation(pub, nil) as Data?,
            let (modulus, exponent) = parsePKCS1RSAPublicKey(pkcs1)
        else { return nil }
        return (privateData, coseRSAKey(modulus: modulus, exponent: exponent), rsaSPKI(pkcs1))
    }

    static func publicKey(blob: Data, enclave: Bool) throws -> P256.Signing.PublicKey {
        enclave
            ? try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).publicKey
            : try P256.Signing.PrivateKey(rawRepresentation: blob).publicKey
    }

    /// DER ECDSA (ES256) or PKCS#1 v1.5 SHA-256 (RS256) over `authData || SHA256(clientDataJSON)`
    static func sign(
        authData: Data, clientData: Data, blob: Data, enclave: Bool, algorithm: Int = es256
    ) throws -> Data {
        let message = authData + Data(SHA256.hash(data: clientData))
        if algorithm == rs256 {
            let attributes: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            ]
            var keyError: Unmanaged<CFError>?
            guard let key = SecKeyCreateWithData(blob as CFData, attributes as CFDictionary, &keyError) else {
                throw keyError?.takeRetainedValue() ?? NSError(domain: "Artemis.Passkeys", code: -1)
            }
            var signError: Unmanaged<CFError>?
            guard let sig = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, &signError) as Data?
            else {
                throw signError?.takeRetainedValue() ?? NSError(domain: "Artemis.Passkeys", code: -1)
            }
            return sig
        }
        return enclave
            ? try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).signature(for: message)
                .derRepresentation
            : try P256.Signing.PrivateKey(rawRepresentation: blob).signature(for: message).derRepresentation
    }

    /// parses PKCS#1 `SEQUENCE { INTEGER n, INTEGER e }` and strips leading sign zeros
    private static func parsePKCS1RSAPublicKey(_ der: Data) -> (modulus: Data, exponent: Data)? {
        let bytes = [UInt8](der)
        var i = 0
        func readLength() -> Int? {
            guard i < bytes.count else { return nil }
            let first = bytes[i]
            i += 1
            if first & 0x80 == 0 { return Int(first) }
            let count = Int(first & 0x7f)
            guard count > 0, count <= 4, count <= bytes.count - i else { return nil }
            var length = 0
            for _ in 0..<count {
                length = (length << 8) | Int(bytes[i])
                i += 1
            }
            return length
        }
        func readInteger() -> Data? {
            guard i < bytes.count, bytes[i] == 0x02 else { return nil }
            i += 1
            guard let length = readLength(), length <= bytes.count - i else { return nil }
            var slice = bytes[i..<(i + length)]
            i += length
            while slice.count > 1, slice.first == 0 { slice = slice.dropFirst() }
            return Data(slice)
        }
        guard i < bytes.count, bytes[i] == 0x30 else { return nil }
        i += 1
        guard let seqLen = readLength(), seqLen <= bytes.count - i,
            let n = readInteger(), let e = readInteger()
        else { return nil }
        return (n, e)
    }

    private static func rsaSPKI(_ pkcs1: Data) -> Data {
        func derLength(_ count: Int) -> Data {
            if count < 0x80 { return Data([UInt8(count)]) }
            var value = count
            var encoded: [UInt8] = []
            while value > 0 {
                encoded.insert(UInt8(value & 0xff), at: 0)
                value >>= 8
            }
            return Data([0x80 | UInt8(encoded.count)] + encoded)
        }
        // RFC 8017 rsaEncryption OID + NULL parameters
        let algID = Data([
            0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00,
        ])
        let bitString = Data([0x03]) + derLength(pkcs1.count + 1) + Data([0x00]) + pkcs1
        let body = algID + bitString
        return Data([0x30]) + derLength(body.count) + body
    }
}

extension Data {
    nonisolated var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated init?(base64URL text: String) {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        self.init(base64Encoded: base)
    }
}
