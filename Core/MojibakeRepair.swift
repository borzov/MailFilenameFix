import Foundation

/// Repairs "mojibake" — text whose UTF-8 bytes were once decoded as a
/// single-byte charset, turning "изображение" into:
///  - "Ð¸Ð·Ð¾Ð±ÑÐ°Ð¶ÐµÐ½Ð¸Ðµ" (UTF-8 misread as Latin-1 / Windows-1252)
///  - "РёР·РѕР±СЂР°Р¶РµРЅРёРµ" (UTF-8 misread as Windows-1251)
///
/// The detector is deterministic, not statistical: the string is mapped back
/// to the bytes it came from and decoded as strict UTF-8. Strict decoding
/// fails on anything that was not UTF-8 to begin with, so genuine European
/// ("Résumé.pdf", "Grüße.pdf") and Russian ("Привет.pdf", "Счёт.pdf",
/// "Рё.pdf") names are never mangled.
enum MojibakeRepair {

    /// Repairs `s`, or returns nil when it is not (or no longer) mojibake.
    static func repair(_ s: String, allowNewlines: Bool = false) -> String? {
        var current = s
        var bestRepaired: String? = nil
        // Relays can double-encode the same string; intermediate rounds of
        // double-mojibake may temporarily hold C1 bytes (0x80..0x9F) from
        // Latin-1 before the next round decodes them into clean UTF-8, so we
        // validate plausibility on each candidate and return the deepest valid one.
        for _ in 0..<3 {
            guard let (next, isFinalPlausible) = unwrapOnce(current, allowNewlines: allowNewlines) else {
                break
            }
            if isFinalPlausible {
                bestRepaired = next
            }
            current = next
        }
        return bestRepaired
    }

    // MARK: - single round

    private static func unwrapOnce(_ s: String, allowNewlines: Bool) -> (text: String, plausible: Bool)? {
        // Pure ASCII cannot be mojibake
        guard s.unicodeScalars.contains(where: { $0.value > 0x7F }) else { return nil }

        // 1. UTF-8 misread as Latin-1 / Windows-1252 ("Ð¸Ð·Ð¾Ð±...")
        if let bytes = latin1OrCP1252Encode(s), bytes.count >= 2,
           let decoded = String(data: bytes, encoding: .utf8),
           decoded != s,
           isStructuralCandidate(decoded, allowNewlines: allowNewlines) {
            return (decoded, isPlausibleText(decoded, allowNewlines: allowNewlines))
        }

        // 2. UTF-8 misread as Windows-1251 ("РёР·РѕР±СЂР°Р¶РµРЅРёРµ")
        if let decoded = repairCP1251Mojibake(s, allowNewlines: allowNewlines) {
            return (decoded, isPlausibleText(decoded, allowNewlines: allowNewlines))
        }

        return nil
    }

    /// Maps each scalar back to the byte it was decoded from in Latin-1/CP1252,
    /// or nil if some scalar cannot come from a single byte.
    private static func latin1OrCP1252Encode(_ s: String) -> Data? {
        var out = Data()
        out.reserveCapacity(s.utf8.count)
        for scalar in s.unicodeScalars {
            if scalar.value <= 0xFF {
                out.append(UInt8(scalar.value))
            } else if let byte = cp1252Extras[scalar] {
                out.append(byte)
            } else {
                return nil
            }
        }
        return out
    }

    /// Reverses UTF-8 bytes that were misinterpreted as Windows-1251.
    /// Requires strict UTF-8 validity plus a guard against 2-character Russian
    /// edge cases like "Рё.pdf" (0xD0 0xB8) or "Пё.pdf" (0xCF 0xB8 -> 'ϸ').
    private static func repairCP1251Mojibake(_ s: String, allowNewlines: Bool) -> String? {
        // Must contain at least one Cyrillic/CP1251 scalar above 0xFF (otherwise Latin-1 handled it).
        guard s.unicodeScalars.contains(where: { $0.value > 0xFF }) else { return nil }
        guard let bytes = s.data(using: .windowsCP1251), bytes.count >= 2 else { return nil }
        guard let decoded = String(data: bytes, encoding: .utf8), decoded != s else { return nil }
        guard isStructuralCandidate(decoded, allowNewlines: allowNewlines) else { return nil }

        let recoveredNonASCII = decoded.unicodeScalars.filter { $0.value > 0x7F }.count
        guard recoveredNonASCII >= 1 else { return nil }
        if recoveredNonASCII == 1 {
            // Single 2-byte sequence: only accept if the input contained a CP1251
            // continuation byte that never occurs in normal Russian text (e.g. 'ђ' = 0x90).
            let hasRareMarker = bytes.contains { b in
                b >= 0x80 && b <= 0xBF && !commonRussianCP1251Punctuation.contains(b)
            }
            guard hasRareMarker else { return nil }
        }
        return decoded
    }

    /// Rejects non-characters, PUA, replacement chars, and C0 controls (allows C1
    /// controls temporarily so intermediate double-mojibake rounds can continue).
    private static func isStructuralCandidate(_ s: String, allowNewlines: Bool) -> Bool {
        guard !s.isEmpty else { return false }
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0A, 0x0D:
                if !allowNewlines { return false }
            case 0..<0x20, 0x7F:        return false    // C0 control characters
            case 0xFFFD:                return false    // replacement character
            case 0xE000...0xF8FF:       return false    // private use area
            case 0xFFFE, 0xFFFF:        return false    // non-characters
            default:                    continue
            }
        }
        return true
    }

    /// Final plausibility check: also rejects C1 control characters (0x80..0x9F).
    private static func isPlausibleText(_ s: String, allowNewlines: Bool) -> Bool {
        guard isStructuralCandidate(s, allowNewlines: allowNewlines) else { return false }
        for scalar in s.unicodeScalars {
            if scalar.value >= 0x80 && scalar.value <= 0x9F { return false }
        }
        return true
    }

    /// Bytes in 0x80..0xBF that appear in genuine Russian CP1251 text
    /// (ё, Ё, «, », №, dashes, quotes, ellipsis, nbsp, copyright, degree, etc.).
    private static let commonRussianCP1251Punctuation: Set<UInt8> = [
        0x84, 0x85, 0x88, 0x93, 0x94, 0x96, 0x97, 0x99,
        0xA0, 0xA7, 0xA8, 0xA9, 0xAB, 0xAE, 0xB0, 0xB1, 0xB8, 0xB9, 0xBB
    ]

    /// CP1252 fills 0x80–0x9F, where Latin-1 has control characters. A client
    /// decoding UTF-8 as CP1252 therefore produces these scalars, and they map
    /// back to exactly one byte each.
    private static let cp1252Extras: [Unicode.Scalar: UInt8] = [
        "\u{20AC}": 0x80, "\u{201A}": 0x82, "\u{0192}": 0x83, "\u{201E}": 0x84,
        "\u{2026}": 0x85, "\u{2020}": 0x86, "\u{2021}": 0x87, "\u{02C6}": 0x88,
        "\u{2030}": 0x89, "\u{0160}": 0x8A, "\u{2039}": 0x8B, "\u{0152}": 0x8C,
        "\u{017D}": 0x8E, "\u{2018}": 0x91, "\u{2019}": 0x92, "\u{201C}": 0x93,
        "\u{201D}": 0x94, "\u{2022}": 0x95, "\u{2013}": 0x96, "\u{2014}": 0x97,
        "\u{02DC}": 0x98, "\u{2122}": 0x99, "\u{0161}": 0x9A, "\u{203A}": 0x9B,
        "\u{0153}": 0x9C, "\u{017E}": 0x9E, "\u{0178}": 0x9F,
    ]
}
