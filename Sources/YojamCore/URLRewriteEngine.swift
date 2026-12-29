import Foundation

public enum URLRewriteEngine {
    public static func apply(_ rules: [URLRewriteRule], to url: URL) -> URL {
        var urlString = url.absoluteString
        for rule in rules where rule.enabled {
            let input = rule.urlNormalization.normalize(urlString)
            let output: String
            if rule.isRegex {
                output = RegexMatcher.replaceMatches(
                    in: input,
                    pattern: rule.matchPattern,
                    replacement: rule.replacement
                )
            } else {
                output = input.replacingOccurrences(
                    of: rule.matchPattern,
                    with: rule.replacement
                )
            }
            urlString = rule.urlNormalization.normalize(output)
        }
        if let valid = URL(string: urlString, encodingInvalidCharacters: false) { return valid }
        // Foundation's lenient parser would also escape the `%` of escapes the
        // link already has, so escape the invalid characters here first.
        return URL(string: escapingInvalidCharacters(urlString)) ?? url
    }

    /// Escapes what follows the authority. The host is left to Foundation,
    /// which converts Unicode names to punycode.
    private static func escapingInvalidCharacters(_ string: String) -> String {
        guard let colon = string.firstIndex(of: ":") else { return string }
        var start = string.index(after: colon)
        if string[start...].hasPrefix("//") {
            start = string.index(start, offsetBy: 2)
            start = string[start...].firstIndex { "/?#".contains($0) } ?? string.endIndex
        }
        let bytes = Array(string[start...].utf8)
        var result = String(string[..<start])
        var inFragment = false
        for (index, byte) in bytes.enumerated() {
            let character = Character(UnicodeScalar(byte))
            let isEscape = byte == UInt8(ascii: "%") && index + 2 < bytes.count
                && Character(UnicodeScalar(bytes[index + 1])).isHexDigit
                && Character(UnicodeScalar(bytes[index + 2])).isHexDigit
            let isAllowed = byte < 128
                && (character.isLetter || character.isNumber
                    || "-._~!$&'()*+,;=:@/?".contains(character)
                    || (character == "#" && !inFragment))
            if character == "#" { inFragment = true }
            result += isEscape || isAllowed ? String(character) : String(format: "%%%02X", byte)
        }
        return result
    }
}
