import Foundation

/// Resolves localized strings from the app bundle (`.app`) or SwiftPM resource
/// bundle (`swift run`), automatically following the macOS system language with
/// English (`en`) as fallback.
enum L10n {
    private static let resourceBundle: Bundle = {
        if Bundle.main.path(forResource: "Localizable", ofType: "strings") != nil
            || Bundle.main.path(
                forResource: "Localizable",
                ofType: "strings",
                inDirectory: nil,
                forLocalization: "en"
            ) != nil {
            return .main
        }
        return .module
    }()

    static func string(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: resourceBundle, value: key, comment: "")
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        let format = string(key)
        return String(format: format, locale: .current, arguments: args)
    }
}
