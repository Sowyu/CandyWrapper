import CommonCrypto
import CryptoKit
import Foundation

/// `unlockOpenDocument` (6360 apps/web/src/components/files/openDocumentEncryption.ts): a password-protected ODT, ODS
/// or ODP lists its encrypted parts in META-INF/manifest.xml. Each part is AES-CBC with a PBKDF2-SHA1 key from the
/// SHA-1 or SHA-256 of the password, checked by the hash of its first 1 KB, then raw deflate. The password lives only
/// for this call; nothing stores or logs it.
enum OdfEncryption {
    enum Failure: Error, Equatable {
        case passwordRequired, passwordIncorrect, unsupported, invalid, decryptionLimit, tooLargeExpanded

        var message: String {
            switch self {
            case .passwordRequired: "This file requires a password."
            case .passwordIncorrect: "Incorrect password. Try again."
            case .unsupported: "This file uses encryption that the preview cannot open."
            case .invalid: "This file is damaged or is not a valid Office document."
            case .decryptionLimit: "This document requires too much work to decrypt in the preview."
            case .tooLargeExpanded: "The expanded document is too large to preview safely."
            }
        }
    }

    struct Part {
        var path: String, size: Int, iterations: Int, keyBytes: Int
        var iv: Data, salt: Data, expected: Data
        var sha256Start: Bool, sha256Checksum: Bool
    }

    /// The encrypted parts the manifest lists; empty when the file is not encrypted.
    static func parts(_ archive: Archive) throws(Odf.Failure) -> [Part] {
        guard let source = try? archive.entry("META-INF/manifest.xml"), !source.isEmpty else { return [] }
        let manifest: XNode
        do throws(XNode.Failure) { manifest = try XNode.parse(source) } catch { throw Odf.Failure(error) }
        let ns = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#"
        var parts: [Part] = []
        for entry in manifest.find("manifest:file-entry") {
            guard let encryption = entry.find("manifest:encryption-data").first else { continue }
            let key = encryption.find("manifest:key-derivation").first?.attrs
            let algorithm = encryption.find("manifest:algorithm").first?.attrs
            let start = encryption.find("manifest:start-key-generation").first?.attrs
            let cipher = algorithm?["manifest:algorithm-name"] ?? ""
            let keyBits = ["128", "192", "256"].first { cipher == "http://www.w3.org/2001/04/xmlenc#aes\($0)-cbc" }
            let derivation = key?["manifest:key-derivation-name"]
            let startName = start?["manifest:start-key-generation-name"]
            let check = encryption.attrs["manifest:checksum-type"]
            guard let key, let algorithm, let keyBits, derivation == "PBKDF2" || derivation == ns + "pbkdf2",
                  startName.map({ $0.isEmpty || ["SHA1", "http://www.w3.org/2000/09/xmldsig#sha1", "http://www.w3.org/2000/09/xmldsig#sha256",
                                                  "http://www.w3.org/2001/04/xmlenc#sha256"].contains($0) }) ?? true,
                  let check, ["SHA1/1K", ns + "sha1-1k", ns + "sha256-1k"].contains(check) else {
                throw .encryption(.unsupported)
            }
            guard let iterations = Odf.safeInteger(key["manifest:iteration-count"]), iterations >= 1,
                  let path = entry.attrs["manifest:full-path"], !path.isEmpty,
                  let size = Odf.safeInteger(entry.attrs["manifest:size"]), size >= 0 else { throw .encryption(.invalid) }
            func decode(_ value: String?) throws(Odf.Failure) -> Data {
                guard let value, !value.isEmpty,
                      let data = Data(base64Encoded: value.filter { !" \t\n\r\u{c}".contains($0) }) else { throw .encryption(.invalid) }
                return data
            }
            parts.append(Part(path: path, size: size, iterations: iterations, keyBytes: Int(keyBits)! / 8,
                              iv: try decode(algorithm["manifest:initialisation-vector"]), salt: try decode(key["manifest:salt"]),
                              expected: try decode(encryption.attrs["manifest:checksum"]),
                              sha256Start: startName?.hasSuffix("sha256") == true, sha256Checksum: check.hasSuffix("sha256-1k")))
        }
        return parts
    }

    /// The decrypted parts by path, or none when the file is not encrypted.
    static func unlock(_ archive: Archive, password: String?) throws(Odf.Failure) -> [String: Data] {
        let parts = try parts(archive)
        guard !parts.isEmpty else { return [:] }
        if parts.contains(where: { $0.path == "encrypted-package" }) { throw .encryption(.unsupported) }
        guard let password else { throw .encryption(.passwordRequired) }
        // Each limit is checked before the sums, so nothing here can overflow.
        guard parts.allSatisfy({ $0.iterations <= 1_000_000 && $0.size <= Archive.maxBytes }) else { throw .encryption(.decryptionLimit) }
        let rounds = parts.reduce(0) { $0 + $1.iterations * (($1.keyBytes + 19) / 20) }
        guard rounds <= 4_000_000 else { throw .encryption(.decryptionLimit) }
        let total = parts.reduce(0) { $0 + $1.size }
        guard total <= Archive.maxBytes, !parts.contains(where: { $0.path.lowercased().hasSuffix(".xml") && $0.size > 8 * 1024 * 1024 }) else {
            throw .encryption(.tooLargeExpanded)
        }
        let utf8 = Data(password.utf8)
        var out: [String: Data] = [:]
        for part in parts {
            guard let encrypted = try? archive.entry(part.path), !encrypted.isEmpty, encrypted.count % 16 == 0, part.iv.count == 16,
                  part.salt.count <= 64 else { throw .encryption(.invalid) }
            let start = part.sha256Start ? Data(SHA256.hash(data: utf8)) : Data(Insecure.SHA1.hash(data: utf8))
            guard let key = pbkdf2SHA1(start, salt: part.salt, rounds: part.iterations, length: part.keyBytes),
                  let padded = aesCBCDecrypt(encrypted, key: key, iv: part.iv), let padding = padded.last.map(Int.init),
                  padding >= 1, padding <= 16 else { throw .encryption(.passwordIncorrect) }
            let compressed = padded.prefix(padded.count - padding)
            let head = compressed.prefix(1024)
            let hash = part.sha256Checksum ? Data(SHA256.hash(data: head)) : Data(Insecure.SHA1.hash(data: head))
            guard hash == part.expected else { throw .encryption(.passwordIncorrect) }
            let inflated: Data
            do throws(Archive.Failure) { inflated = try Archive.inflate(Data(compressed), limit: part.size) } catch { throw .encryption(.invalid) }
            guard inflated.count == part.size else { throw .encryption(.invalid) }
            out[part.path] = inflated
        }
        return out
    }

    static func pbkdf2SHA1(_ password: Data, salt: Data, rounds: Int, length: Int) -> Data? {
        guard rounds > 0, rounds <= Int(UInt32.max) else { return nil }
        var key = Data(count: length)
        let status = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), UInt32(rounds),
                                         keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), length)
                }
            }
        }
        return status == kCCSuccess ? key : nil
    }

    /// AES-CBC without padding removal; the caller checks the padding.
    static func aesCBCDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        var out = Data(count: data.count)
        var moved = 0
        let status = out.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { dataBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                dataBytes.baseAddress, data.count, outBytes.baseAddress, data.count, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess, moved == data.count else { return nil }
        return out
    }
}
