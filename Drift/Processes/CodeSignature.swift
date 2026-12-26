import Foundation
import Security

/// Кто подписал программу.
enum CodeSignature: Equatable, Sendable {
    case apple
    case developer(name: String)
    /// Подпись есть, но разработчик в ней не указан или не подтверждён.
    case unverified
    case unsigned

    static func read(path: String) async -> CodeSignature {
        await Task.detached(priority: .utility) { readSynchronously(path: path) }.value
    }

    private static func readSynchronously(path: String) -> CodeSignature {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &code) == errSecSuccess, let code else {
            return .unsigned
        }
        var details: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details)
        let info = details as? [String: Any]
        guard info?[kSecCodeInfoIdentifier as String] != nil else { return .unsigned }

        // Имя в сертификате само по себе ничего не доказывает: проверяем, что он выдан Apple.
        // Содержимое файлов не проверяем, для больших приложений это занимает десятки секунд.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable)
        func satisfies(_ text: String) -> Bool {
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
            return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
        }
        if satisfies("anchor apple") { return .apple }
        guard satisfies("anchor apple generic"),
              let certificates = info?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let summary = certificates.first.flatMap({ SecCertificateCopySubjectSummary($0) }) as String?
        else { return .unverified }
        return .developer(name: name(from: summary))
    }

    /// «Developer ID Application: Example LLC (ABCDE12345)» → «Example LLC».
    /// У программ из App Store подписывает Apple, и сертификат называется «Apple Mac OS Application Signing».
    static func name(from summary: String) -> String {
        guard let colon = summary.firstIndex(of: ":") else { return "App Store" }
        let name = summary[summary.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard name.hasSuffix(")"), let bracket = name.lastIndex(of: "(") else { return name }
        return name[..<bracket].trimmingCharacters(in: .whitespaces)
    }
}
