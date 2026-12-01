import Foundation

/// Repairs broken top-level message headers:
///  - `Subject:` with raw 8-bit UTF-8 bytes, deterministic mojibake (Latin-1/CP1252
///    or CP1251), mid-character UTF-8 splits across adjacent encoded-words, or
///    RFC 2231 `*lang` charset tags;
///  - `From:`, `To:`, `Cc:`, `Reply-To:` display names (strictly outside `<addr>`),
///    never modifying email addresses.
enum HeaderFixer {

    private static let subjectName: [UInt8] = Array("subject".utf8)
    private static let addressHeaderNames: [[UInt8]] = [
        Array("from".utf8),
        Array("to".utf8),
        Array("cc".utf8),
        Array("reply-to".utf8),
    ]

    /// Inspects top-level (or `message/rfc822`) headers and returns byte patches
    /// for any broken Subject or address display names.
    static func fixHeaders(in part: MIMEScanner.Part, data: Data) -> [MIMEScanner.Patch] {
        var patches: [MIMEScanner.Patch] = []
        let lineEndingStr = String(data: part.lineEnding, encoding: .isoLatin1) ?? "\r\n"

        data.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            for h in part.headers {
                if h.nameMatches(subjectName, in: bytes) {
                    if let fixedValue = fixTextHeader(h.valueString(in: data), lineEnding: lineEndingStr) {
                        let headerName = h.nameString(in: data)
                        if let replacement = "\(headerName): \(fixedValue)".data(using: .isoLatin1) {
                            patches.append(MIMEScanner.Patch(range: h.fullRange, replacement: replacement))
                        }
                    }
                } else if addressHeaderNames.contains(where: { h.nameMatches($0, in: bytes) }) {
                    if let fixedValue = fixAddressHeader(h.valueString(in: data), lineEnding: lineEndingStr) {
                        let headerName = h.nameString(in: data)
                        if let replacement = "\(headerName): \(fixedValue)".data(using: .isoLatin1) {
                            patches.append(MIMEScanner.Patch(range: h.fullRange, replacement: replacement))
                        }
                    }
                }
            }
        }
        return patches
    }

    // MARK: - Subject / unstructured text header

    static func fixTextHeader(_ rawValue: String, lineEnding: String) -> String? {
        let flat = MIMEScanner.unfoldHeaderValue(rawValue)
        guard !flat.isEmpty else { return nil }
        let hasEncodedWord = flat.contains("=?")
        let hasNonASCII = flat.unicodeScalars.contains { $0.value > 0x7F }
        guard hasEncodedWord || hasNonASCII else { return nil }

        if hasEncodedWord, let info = EncodedWord.decodeWithInfo(flat) {
            if let repaired = MojibakeRepair.repair(info.text) {
                return EncodedWord.encodeHeader(repaired.precomposedStringWithCanonicalMapping, lineEnding: lineEnding)
            }
            if info.hadSplitMultibyte || info.hadLanguageTag {
                return EncodedWord.encodeHeader(info.text.precomposedStringWithCanonicalMapping, lineEnding: lineEnding)
            }
            return nil
        }

        // No encoded-words, raw 8-bit bytes present (raw UTF-8 read as Latin-1 -> MojibakeRepair)
        if let repaired = MojibakeRepair.repair(flat) {
            return EncodedWord.encodeHeader(repaired.precomposedStringWithCanonicalMapping, lineEnding: lineEnding)
        }
        return nil
    }

    // MARK: - Address headers (From, To, Cc, Reply-To)

    static func fixAddressHeader(_ rawValue: String, lineEnding: String) -> String? {
        let flat = MIMEScanner.unfoldHeaderValue(rawValue)
        guard !flat.isEmpty else { return nil }
        let hasEncodedWord = flat.contains("=?")
        let hasNonASCII = flat.unicodeScalars.contains { $0.value > 0x7F }
        guard hasEncodedWord || hasNonASCII else { return nil }

        let entries = splitAddresses(flat)
        var rebuilt: [String] = []
        var changed = false

        for entry in entries {
            let trimmed = entry.trimmingCharacters(in: .whitespaces)
            guard let lt = findAngleBracketStart(in: trimmed) else {
                // Bare address without display name — never modify
                rebuilt.append(trimmed)
                continue
            }
            let displayRaw = String(trimmed[..<lt]).trimmingCharacters(in: .whitespaces)
            let addrPart = String(trimmed[lt...])
            guard !displayRaw.isEmpty else {
                rebuilt.append(trimmed)
                continue
            }

            let unquotedDisplay = MIMEScanner.unquote(displayRaw)
            if let repairedDisplay = repairDisplayName(unquotedDisplay, lineEnding: lineEnding) {
                rebuilt.append("\(repairedDisplay) \(addrPart)")
                changed = true
            } else {
                rebuilt.append(trimmed)
            }
        }

        guard changed else { return nil }
        return rebuilt.joined(separator: ", ")
    }

    private static func repairDisplayName(_ display: String, lineEnding: String) -> String? {
        let hasEncodedWord = display.contains("=?")
        let hasNonASCII = display.unicodeScalars.contains { $0.value > 0x7F }
        guard hasEncodedWord || hasNonASCII else { return nil }

        let fixedText: String?
        if hasEncodedWord, let info = EncodedWord.decodeWithInfo(display) {
            if let repaired = MojibakeRepair.repair(info.text) {
                fixedText = repaired
            } else if info.hadSplitMultibyte || info.hadLanguageTag {
                fixedText = info.text
            } else {
                fixedText = nil
            }
        } else {
            fixedText = MojibakeRepair.repair(display)
        }

        guard let text = fixedText?.precomposedStringWithCanonicalMapping, !text.isEmpty else {
            return nil
        }
        if text.allSatisfy({ $0.isASCII }) {
            let escaped = text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return EncodedWord.encodeHeader(text, lineEnding: lineEnding)
    }

    /// Splits a comma-separated address list, ignoring commas inside `"..."` or `<...>`.
    private static func splitAddresses(_ s: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        var angleDepth = 0

        for ch in s {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inQuotes {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
                continue
            }
            if !inQuotes {
                if ch == "<" { angleDepth += 1 }
                else if ch == ">" && angleDepth > 0 { angleDepth -= 1 }
                else if ch == "," && angleDepth == 0 {
                    result.append(current)
                    current = ""
                    continue
                }
            }
            current.append(ch)
        }
        result.append(current)
        return result
    }

    /// Finds the `<` starting the angle-addr outside quotes.
    private static func findAngleBracketStart(in s: String) -> String.Index? {
        var inQuotes = false
        var escaped = false
        var idx = s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" && inQuotes {
                escaped = true
            } else if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "<" && !inQuotes {
                return idx
            }
            idx = s.index(after: idx)
        }
        return nil
    }
}
