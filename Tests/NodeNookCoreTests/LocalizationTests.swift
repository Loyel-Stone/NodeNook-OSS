import Foundation
import Testing
@testable import NodeNookCore

@Suite("Native localization", .serialized)
struct LocalizationTests {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private func table(_ language: String) throws -> [String: String] {
        let file = root.appendingPathComponent("Sources/NodeNookCore/Resources/\(language).lproj/Localizable.strings")
        return try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: String])
    }
    private func placeholders(_ value: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: #"%(?:\d+\$)?(?:lld|ld|d|@|\.\d+f|f)"#)
        let text = value as NSString
        return regex.matches(in: value, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range) }
    }
    @Test func catalogsCoverSourceKeysAndPreserveFormatArguments() throws {
        let english = try table("en"), chinese = try table("zh-Hans")
        #expect(Set(english.keys) == Set(chinese.keys))
        #expect(!english.isEmpty)
        for (key, translation) in english {
            #expect(!translation.isEmpty)
            #expect(try placeholders(key) == placeholders(translation))
        }
        let regex = try NSRegularExpression(pattern: #"L10n\.(?:text|format)\("((?:[^"\\]|\\.)*)""#)
        for folder in ["Sources/NodeNook", "Sources/NodeNookCore"] {
            let urls = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
            for url in urls {
                let content = try String(contentsOf: url, encoding: .utf8), ns = content as NSString
                for match in regex.matches(in: content, range: NSRange(location: 0, length: ns.length)) {
                    let literal = ns.substring(with: match.range(at: 1))
                    guard literal.range(of: #"\p{Han}"#, options: .regularExpression) != nil else { continue }
                    let key = try JSONDecoder().decode(String.self, from: Data(("\"" + literal + "\"").utf8))
                    #expect(english[key] != nil, "Missing localization in \(url.lastPathComponent): \(key)")
                }
            }
        }
    }
    @Test func languageSwitchAndMissingKeysArePredictable() {
        let previous = L10n.language; defer { L10n.language = previous }
        L10n.language = "en"
        #expect(L10n.resolvedLanguage == "en")
        #expect(L10n.text("尚未查询") == "Not queried")
        #expect(L10n.text("unknown-protocol-token") == "unknown-protocol-token")
        L10n.language = "zh-Hans"
        #expect(L10n.text("尚未查询") == "尚未查询")
        L10n.language = "unsupported-language"
        #expect(L10n.language == "system")
        #expect(["en", "zh-Hans"].contains(L10n.resolvedLanguage))
    }
    @Test func computedErrorsAndTemplatesUseSelectedLanguage() {
        let previous = L10n.language; defer { L10n.language = previous }
        L10n.language = "en"
        #expect(MaintenanceError.outcomeUnknown.localizedDescription.contains("unknown"))
        #expect(NodeNookError.configuration("SSH 端口无效。").localizedDescription == "The SSH port is invalid.")
        #expect(NodeNookError.credentialStore(-50).localizedDescription == "Credentials could not be saved (-50). Check Keychain permissions.")
        #expect(IPCheckError.rateLimited(1200).localizedDescription.contains("1200 seconds"))
        #expect(MaintenanceAction.initialize.title == "Run initialization plan")
        #expect(L10n.format("%d 台服务器", 2) == "Servers: 2")
        L10n.language = "zh-Hans"
        #expect(IPCheckError.rateLimited(1200).localizedDescription == "服务限制了查询频率，请至少等待 1200 秒后再试。")
        #expect(MaintenanceAction.initialize.title == "执行初始化方案")
    }
    @Test func localizationLeavesProtocolIdentifiersAndCommandsUnchanged() {
        let previous = L10n.language; defer { L10n.language = previous }
        L10n.language = "zh-Hans"
        let maintenance = PublicServerMaintenance.readCommand
        let inventory = PublicNetworkDiagnostics.inventoryCommand
        L10n.language = "en"
        #expect(PublicServerMaintenance.readCommand == maintenance)
        #expect(PublicNetworkDiagnostics.inventoryCommand == inventory)
        #expect(MaintenanceAction.initialize.rawValue == "initialize")
        #expect(IPQueryState.failed.rawValue == "查询失败")
        #expect(SSHConnectionMethod.Kind.jumpHost.rawValue == "SSH 跳板机")
    }
}
