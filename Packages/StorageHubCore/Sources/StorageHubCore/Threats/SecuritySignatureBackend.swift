import CryptoKit
import Foundation
import Security

/// Real code-signature check through Security.framework. Read-only: it never modifies or executes the file.
public struct SecuritySignatureBackend: SignatureBackend {
    /// Unsigned files up to this size get a content hash so they can be trusted by identity.
    public var maxHashBytes: Int64 = 64 << 20

    public init() {}

    public func evaluate(path: String) -> SignatureInfo {
        let url = URL(fileURLWithPath: path) as CFURL
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return SignatureInfo(kind: .unknown)
        }
        let validity = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckNestedCode), nil)
        if validity == errSecCSUnsigned {
            return SignatureInfo(kind: .unsigned, codeIdentity: contentHash(path))
        }
        var infoRef: CFDictionary?
        _ = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef)
        let info = (infoRef as? [String: Any]) ?? [:]
        let teamID = (info[kSecCodeInfoTeamIdentifier as String] as? String).map { String($0.prefix(32)) }
        let cdhash = (info[kSecCodeInfoUnique as String] as? Data).map { $0.map { String(format: "%02x", $0) }.joined() }
        let identifier = (info[kSecCodeInfoIdentifier as String] as? String).map { String($0.prefix(256)) }
        guard validity == errSecSuccess else {
            return SignatureInfo(kind: .invalid, teamID: teamID, codeIdentity: cdhash ?? contentHash(path), identifier: identifier)
        }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let kind: SignatureKind
        if flags & 0x2 != 0 { // kSecCodeSignatureAdhoc
            kind = .adHoc
        } else if satisfies(code, "anchor apple") {
            kind = .apple
        } else if satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9]") {
            kind = .appStore
        } else if satisfies(code, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]") {
            kind = .developerID
        } else {
            kind = .otherCertificate
        }
        return SignatureInfo(kind: kind, teamID: teamID, codeIdentity: cdhash, identifier: identifier)
    }

    private func satisfies(_ code: SecStaticCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private func contentHash(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256(), total: Int64 = 0
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            total += Int64(chunk.count)
            guard total <= maxHashBytes else { return nil }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
