import Foundation

/// RFC 2047 encoded-words ("=?utf-8?B?0J8=?=") with RFC 2231 language tag
/// support ("=?utf-8*ru?B?...?="), byte-level joining of adjacent same-charset
/// words (fixing mid-UTF-8-character splits), and shared charset lookup.
enum EncodedWord {

    struct DecodeResult {
        let text: String
        let wordCount: Int
        /// True when adjacent encoded-words split a multi-byte character across
        /// word boundaries (strict per-word decoding failed, joined decoding succeeded).
        let hadSplitMultibyte: Bool
        /// True when at least one encoded-word carried an RFC 2231 `*lang` tag.
        let hadLanguageTag: Bool
    }

    private static let wordRegex = try! NSRegularExpression(
        pattern: "=\\?([^?]+)\\?([BbQq])\\?([^?]*)\\?=",
        options: []
    )

    /// Number of encoded-words in `s`. Mail.app renders at most one per
    /// filename parameter; a name split across several shows garbage after the first.
    static func wordCount(_ s: String) -> Int {
        wordRegex.numberOfMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    /// Decodes every encoded-word in `s`. Returns nil when there is none, so
    /// callers can tell "nothing to decode" from "decoded to the same text".
    static func decode(_ s: String) -> String? {
        decodeWithInfo(s)?.text
    }

    /// Decodes every encoded-word in `s`, joining raw bytes of adjacent words
    /// that share the same charset before decoding so mid-character UTF-8 splits
    /// are reconstructed cleanly.
    static func decodeWithInfo(_ s: String) -> DecodeResult? {
        let ns = s as NSString
        let matches = wordRegex.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }

        var out = ""
        var cursor = 0
        var previousWasWord = false
        var hadSplitMultibyte = false
        var hadLanguageTag = false

        // Buffered bytes for a contiguous run of same-charset encoded-words.
        var pendingCharset: String? = nil
        var pendingBytes = Data()
        var pendingWordsCount = 0
        var pendingAnyWordFailedStrict = false

        func flushPending() {
            guard let cs = pendingCharset else { return }
            let enc = encoding(for: cs)
            if let decoded = String(data: pendingBytes, encoding: enc) {
                if pendingWordsCount > 1 && pendingAnyWordFailedStrict {
                    hadSplitMultibyte = true
                }
                out += decoded
            } else if let fallback = String(data: pendingBytes, encoding: .isoLatin1) {
                out += fallback
            }
            pendingCharset = nil
            pendingBytes.removeAll(keepingCapacity: true)
            pendingWordsCount = 0
            pendingAnyWordFailedStrict = false
        }

        for m in matches {
            let gap = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            let gapIsWhitespaceOnly = gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            let rawCharset = ns.substring(with: m.range(at: 1))
            if rawCharset.contains("*") { hadLanguageTag = true }
            let normCharset = normalizeCharset(rawCharset)
            let kind = ns.substring(with: m.range(at: 2)).lowercased()
            let payload = ns.substring(with: m.range(at: 3))

            guard let bytes = (kind == "b" ? base64Decode(payload) : qDecode(payload)) else {
                // Undecodable word: flush pending, keep raw gap + raw word verbatim
                flushPending()
                if !(previousWasWord && gapIsWhitespaceOnly) {
                    out += gap
                }
                out += ns.substring(with: m.range)
                cursor = m.range.location + m.range.length
                previousWasWord = false
                continue
            }

            if previousWasWord && gapIsWhitespaceOnly {
                if pendingCharset == normCharset {
                    // Same charset run: accumulate raw bytes
                    if String(data: bytes, encoding: encoding(for: normCharset)) == nil {
                        pendingAnyWordFailedStrict = true
                    }
                    pendingBytes.append(bytes)
                    pendingWordsCount += 1
                } else {
                    flushPending()
                    pendingCharset = normCharset
                    pendingBytes.append(bytes)
                    pendingWordsCount = 1
                    pendingAnyWordFailedStrict = String(data: bytes, encoding: encoding(for: normCharset)) == nil
                }
            } else {
                flushPending()
                out += gap
                pendingCharset = normCharset
                pendingBytes.append(bytes)
                pendingWordsCount = 1
                pendingAnyWordFailedStrict = String(data: bytes, encoding: encoding(for: normCharset)) == nil
            }

            cursor = m.range.location + m.range.length
            previousWasWord = true
        }

        flushPending()
        out += ns.substring(from: cursor)

        return DecodeResult(
            text: out,
            wordCount: matches.count,
            hadSplitMultibyte: hadSplitMultibyte,
            hadLanguageTag: hadLanguageTag
        )
    }

    /// Single encoded-word form Mail.app requires inside filename="..." parameters.
    static func encode(_ text: String) -> String {
        "=?utf-8?B?" + Data(text.utf8).base64EncodedString() + "?="
    }

    /// Encodes a header text value (such as Subject or a display name) into
    /// RFC 2047 UTF-8 Base64 encoded-word(s) split safely on scalar boundaries.
    static func encodeHeader(_ text: String, lineEnding: String = "\r\n") -> String {
        if text.allSatisfy({ $0.isASCII }) { return text }
        // Max ~45 UTF-8 bytes per chunk keeps each encoded-word <= 72 chars.
        let maxChunkBytes = 45
        var chunks: [String] = []
        var current = Data()
        current.reserveCapacity(maxChunkBytes)

        for scalar in text.unicodeScalars {
            let scalarBytes = Array(String(scalar).utf8)
            if !current.isEmpty && current.count + scalarBytes.count > maxChunkBytes {
                chunks.append("=?utf-8?B?" + current.base64EncodedString() + "?=")
                current.removeAll(keepingCapacity: true)
            }
            current.append(contentsOf: scalarBytes)
        }
        if !current.isEmpty {
            chunks.append("=?utf-8?B?" + current.base64EncodedString() + "?=")
        }
        return chunks.joined(separator: lineEnding + " ")
    }

    /// Strips RFC 2231 `*language` suffix and normalizes charset name.
    static func normalizeCharset(_ charset: String) -> String {
        let base = charset.split(separator: "*", maxSplits: 1).first.map(String.init) ?? charset
        return base.trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func encoding(for charset: String) -> String.Encoding {
        let norm = normalizeCharset(charset)
        switch norm {
        case "utf-8", "utf8", "utf_8", "": return .utf8
        case "windows-1251", "cp1251", "cp-1251", "win-1251", "win1251": return .windowsCP1251
        case "windows-1252", "cp1252", "cp-1252": return .windowsCP1252
        case "koi8-r", "koi8_r", "koi8r":
            let cf = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.KOI8_R.rawValue))
            return String.Encoding(rawValue: cf)
        case "koi8-u", "koi8_u", "koi8u":
            let cf = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.KOI8_U.rawValue))
            return String.Encoding(rawValue: cf)
        case "iso-8859-1", "iso8859-1", "latin-1", "latin1": return .isoLatin1
        case "iso-8859-5", "iso8859-5":
            let cf = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.isoLatinCyrillic.rawValue))
            return String.Encoding(rawValue: cf)
        case "maccyrillic", "x-mac-cyrillic":
            let cf = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.macCyrillic.rawValue))
            return String.Encoding(rawValue: cf)
        case "ibm866", "cp866", "866":
            let cf = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.dosCyrillic.rawValue))
            return String.Encoding(rawValue: cf)
        default:
            let cf = CFStringConvertIANACharSetNameToEncoding(norm as CFString)
            if cf != kCFStringEncodingInvalidId {
                return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
            }
            return .utf8
        }
    }

    // MARK: - payload decoding

    private static func base64Decode(_ s: String) -> Data? {
        let compact = s.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
        // Senders sometimes drop the padding
        let padding = (4 - compact.count % 4) % 4
        return Data(base64Encoded: compact + String(repeating: "=", count: padding))
    }

    private static func qDecode(_ s: String) -> Data? {
        var out = Data()
        var iter = s.makeIterator()
        while let ch = iter.next() {
            switch ch {
            case "_":
                out.append(0x20)
            case "=":
                guard let h1 = iter.next(), let h2 = iter.next(),
                      let byte = UInt8(String([h1, h2]), radix: 16) else { return nil }
                out.append(byte)
            default:
                guard let bytes = String(ch).data(using: .isoLatin1) else { return nil }
                out.append(bytes)
            }
        }
        return out
    }
}
