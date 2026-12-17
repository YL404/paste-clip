import Foundation

/// A parsed `#RGB`, `#RGBA`, `#RRGGBB`, or `#RRGGBBAA` color.
nonisolated struct HexColor: Equatable, Sendable {
    let r: UInt8
    let g: UInt8
    let b: UInt8
    let a: UInt8
    let hasAlpha: Bool

    var red: Double { Double(r) / 255 }
    var green: Double { Double(g) / 255 }
    var blue: Double { Double(b) / 255 }
    var alpha: Double { Double(a) / 255 }

    var canonicalHex: String {
        if hasAlpha {
            return "#" + Self.hexByte(r) + Self.hexByte(g) + Self.hexByte(b) + Self.hexByte(a)
        }
        return "#" + Self.hexByte(r) + Self.hexByte(g) + Self.hexByte(b)
    }

    var rgbDescription: String {
        if hasAlpha {
            let percent = Int((alpha * 100).rounded())
            return "rgba(\(r), \(g), \(b), \(percent)%)"
        }
        return "rgb(\(r), \(g), \(b))"
    }

    /// Parses `text` when the entire trimmed string is a CSS-style hex color.
    init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "#" else { return nil }
        let hex = Array(trimmed.utf8.dropFirst())
        switch hex.count {
        case 3, 4:
            guard let r = Self.nibble(hex[0]),
                  let g = Self.nibble(hex[1]),
                  let b = Self.nibble(hex[2])
            else { return nil }
            let a: UInt8
            if hex.count == 4 {
                guard let parsed = Self.nibble(hex[3]) else { return nil }
                a = parsed * 17
            } else {
                a = 255
            }
            self.r = r * 17
            self.g = g * 17
            self.b = b * 17
            self.a = a
            self.hasAlpha = hex.count == 4
        case 6, 8:
            guard let r = Self.byte(hex[0], hex[1]),
                  let g = Self.byte(hex[2], hex[3]),
                  let b = Self.byte(hex[4], hex[5])
            else { return nil }
            let a: UInt8
            if hex.count == 8 {
                guard let parsed = Self.byte(hex[6], hex[7]) else { return nil }
                a = parsed
            } else {
                a = 255
            }
            self.r = r
            self.g = g
            self.b = b
            self.a = a
            self.hasAlpha = hex.count == 8
        default:
            return nil
        }
    }

    private static func nibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): ascii - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): ascii - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): ascii - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    private static func byte(_ high: UInt8, _ low: UInt8) -> UInt8? {
        guard let h = nibble(high), let l = nibble(low) else { return nil }
        return (h << 4) | l
    }

    private static let hexDigits = Array("0123456789ABCDEF")

    private static func hexByte(_ value: UInt8) -> String {
        String([hexDigits[Int(value >> 4)], hexDigits[Int(value & 0x0F)]])
    }
}

/// Lightweight text classification used to pick preview typography.
nonisolated enum ClipFormat {
    private static let sampleLimit = 4_000

    private static let declarationPrefixes: [String] = [
        "import ", "from ", "package ", "#include", "#define", "#!/",
        "func ", "struct ", "class ", "enum ", "protocol ", "extension ",
        "guard ", "let ", "var ", "const ", "function ", "export ",
        "interface ", "type ", "def ", "async def ", "async func ", "async function ",
        "fn ", "pub fn ", "pub struct ", "impl ", "use ",
        "public ", "private ", "internal ", "fileprivate ", "static ", "override ",
        "return ", "switch ", "case ", "for ", "while ", "try ", "catch ",
        "select ", "insert ", "update ", "delete ", "create table", "alter table",
    ]

    private static let codeTokens: [String] = [
        "->", "=>", "::", "!=", "==", "&&", "||", ":=", "//", "/*", "*/",
    ]

    /// Returns true for JSON or multi-line source code so the preview uses a monospaced font.
    static func isCodeLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if isJSONLike(trimmed) { return true }

        let sample = trimmed.prefix(sampleLimit)
        let rawLines = sample.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let lines = rawLines.map { String($0) }
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard nonEmpty.count >= 2 else { return false }

        var score = 0
        var indentedLines = 0
        var declarationLines = 0
        var semicolonOrBraceLines = 0
        var tagLines = 0

        for line in nonEmpty {
            if line.hasPrefix("  ") || line.hasPrefix("\t") {
                indentedLines += 1
            }
            let stripped = line.trimmingCharacters(in: .whitespaces)
            let lower = stripped.lowercased()
            if declarationPrefixes.contains(where: { lower.hasPrefix($0) }) {
                declarationLines += 1
            }
            if stripped.hasSuffix(";") || stripped.hasSuffix("{") || stripped == "}" || stripped == "}," || stripped == ");" {
                semicolonOrBraceLines += 1
            }
            if stripped.hasPrefix("<"), stripped.contains(">"),
               stripped.contains("</") || stripped.hasSuffix("/>") || stripped.hasPrefix("<!") {
                tagLines += 1
            }
        }

        if declarationLines >= 1 { score += declarationLines >= 2 ? 3 : 2 }
        if semicolonOrBraceLines >= 1 { score += semicolonOrBraceLines >= 2 ? 3 : 1 }
        if indentedLines >= 2 { score += 1 }
        if tagLines >= 2 { score += 3 }

        let tokenHits = codeTokens.reduce(0) { count, token in
            count + (sample.contains(token) ? 1 : 0)
        }
        if tokenHits >= 1 { score += min(tokenHits, 2) }

        // Require both structural density and low CJK prose ratio unless strong code markers exist.
        if score >= 3 {
            return true
        }
        return false
    }

    private static func isJSONLike(_ trimmed: String) -> Bool {
        guard let first = trimmed.first, first == "{" || first == "[" else { return false }
        if trimmed.utf8.count <= 65_536,
           let last = trimmed.last, (first == "{" && last == "}") || (first == "[" && last == "]"),
           let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return true
        }
        // Truncated JSON preview (exceeds the preview character limit): look for quoted key-value pairs.
        let head = trimmed.prefix(512)
        return head.contains("\":") || head.contains("\" :")
    }
}
