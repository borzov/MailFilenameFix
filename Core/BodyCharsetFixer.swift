import Foundation

/// Fixes missing or lying `charset=` parameters on `text/plain`, `text/html`,
/// and `text/calendar` MIME parts.
///
/// Since macOS 12+, Apple Mail removed the "Message -> Text Encoding" menu,
/// leaving users with no way to read emails whose `Content-Type` omits `charset`
/// or claims `iso-8859-1` / `us-ascii` while carrying UTF-8 (or contradicting
/// HTML's own `<meta charset="...">`).
///
/// Only acts when the true charset is deterministically proven (explicit HTML
/// `<meta charset>` or strict UTF-8 validation of the decoded body). Never
/// modifies the body bytes themselves — only patches `Content-Type`.
enum BodyCharsetFixer {

    private static let maxInspectBytes = 2 * 1024 * 1024
    private static let supportedMediaTypes: Set<String> = [
        "text/plain", "text/html", "text/calendar"
    ]
    private static let suspectCharsets: Set<String> = [
        "us-ascii", "ascii", "iso-8859-1", "iso8859-1", "latin1", "latin-1",
        "windows-1252", "cp1252", "macintosh", "macroman", "x-mac-roman"
    ]

    private static let metaCharsetRegex = try! NSRegularExpression(
        pattern: "<meta[^>]+charset\\s*=\\s*[\"']?([A-Za-z0-9._-]+)",
        options: [.caseInsensitive]
    )

    static func fixPart(_ part: MIMEScanner.Part, data: Data) -> MIMEScanner.Patch? {
        // Default RFC 5322 media type when Content-Type is absent is text/plain
        let mediaType = part.contentType ?? "text/plain"
        guard supportedMediaTypes.contains(mediaType) else { return nil }
        guard part.bodyRange.count > 0 && part.bodyRange.count <= maxInspectBytes else { return nil }

        let ctValue = part.contentTypeHeader?.valueString(in: data)
        let declaredCharset = ctValue.flatMap { extractCharset(from: $0) }
        let normDeclared = declaredCharset.map { EncodedWord.normalizeCharset($0) }

        // Fast skip: if a specific non-suspect charset (e.g. utf-8, windows-1251, koi8-r)
        // is already declared, do not even read the body.
        if let norm = normDeclared, !suspectCharsets.contains(norm) {
            return nil
        }

        let cte = part.contentTransferEncoding ?? "7bit"
        let rawBody = data[part.bodyRange]

        // Fast check for unencoded bodies: pure ASCII needs no charset fix.
        let decodedBytes: Data
        switch cte {
        case "base64":
            guard let b64 = decodeBase64Body(rawBody) else { return nil }
            decodedBytes = b64
        case "quoted-printable":
            decodedBytes = decodeQuotedPrintable(rawBody)
        default:
            // 7bit / 8bit / binary: skip immediately if pure ASCII
            let hasHighByte = rawBody.contains { $0 > 0x7F }
            guard hasHighByte else { return nil }
            decodedBytes = rawBody
        }

        // Pure ASCII after transfer-decoding needs no charset fix.
        guard decodedBytes.contains(where: { $0 > 0x7F }) else { return nil }

        guard let targetCharset = detectDeterministicCharset(
            bytes: decodedBytes,
            mediaType: mediaType,
            declaredCharset: normDeclared
        ) else {
            return nil
        }

        // If target matches declared, nothing to do.
        if let norm = normDeclared, EncodedWord.normalizeCharset(targetCharset) == norm {
            return nil
        }

        return buildContentTypePatch(part: part, ctValue: ctValue, targetCharset: targetCharset, data: data)
    }

    // MARK: - Deterministic charset detection

    private static func detectDeterministicCharset(
        bytes: Data,
        mediaType: String,
        declaredCharset: String?
    ) -> String? {
        // 1. For HTML, honor an explicit <meta charset="..."> when MIME header omitted or lied.
        if mediaType == "text/html", let metaCharset = extractHTMLMetaCharset(from: bytes) {
            let normMeta = EncodedWord.normalizeCharset(metaCharset)
            if !normMeta.isEmpty && !suspectCharsets.contains(normMeta) {
                if normMeta == "utf-8" || normMeta == "utf8" {
                    if String(data: bytes, encoding: .utf8) != nil {
                        return "utf-8"
                    }
                } else {
                    // Explicit non-Latin1 charset like windows-1251, koi8-r, shift_jis, etc.
                    let enc = EncodedWord.encoding(for: normMeta)
                    if String(data: bytes, encoding: enc) != nil {
                        return normMeta
                    }
                }
            }
        }

        // 2. Strict UTF-8 check: every non-ASCII byte in the body must form valid UTF-8.
        if let decoded = String(data: bytes, encoding: .utf8),
           isValidUTF8Body(decoded, declaredCharset: declaredCharset) {
            return "utf-8"
        }

        return nil
    }

    private static func isValidUTF8Body(_ decoded: String, declaredCharset: String?) -> Bool {
        var nonASCIICount = 0
        for scalar in decoded.unicodeScalars {
            let v = scalar.value
            if v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D && v != 0x0C {
                return false
            }
            if v == 0xFFFD || (v >= 0x80 && v <= 0x9F) {
                return false
            }
            if v > 0x7F {
                nonASCIICount += 1
            }
        }
        // When no charset (or us-ascii) was declared, any valid multi-byte UTF-8 proves UTF-8.
        // When iso-8859-1/cp1252 was declared, require >= 2 non-ASCII UTF-8 scalars to make
        // accidental collisions on 2-byte Latin-1 sequences virtually impossible.
        if declaredCharset == nil || declaredCharset == "us-ascii" || declaredCharset == "ascii" {
            return nonASCIICount >= 1
        }
        return nonASCIICount >= 2
    }

    private static func extractHTMLMetaCharset(from bytes: Data) -> String? {
        let sample = bytes.prefix(8192)
        guard let head = String(data: sample, encoding: .isoLatin1) else { return nil }
        let ns = head as NSString
        guard let m = metaCharsetRegex.firstMatch(in: head, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: m.range(at: 1))
    }

    // MARK: - Header patching

    private static func extractCharset(from ctValue: String) -> String? {
        let flat = MIMEScanner.unfoldHeaderValue(ctValue)
        for part in MIMEScanner.splitParameters(flat).dropFirst() {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "charset" {
                let val = MIMEScanner.unquote(String(trimmed[trimmed.index(after: eq)...]))
                return val.isEmpty ? nil : val
            }
        }
        return nil
    }

    private static func buildContentTypePatch(
        part: MIMEScanner.Part,
        ctValue: String?,
        targetCharset: String,
        data: Data
    ) -> MIMEScanner.Patch? {
        if let ctHeader = part.contentTypeHeader, let ctVal = ctValue {
            let flat = MIMEScanner.unfoldHeaderValue(ctVal)
            let params = MIMEScanner.splitParameters(flat)
            var rebuilt: [String] = []
            var replacedCharset = false

            if let first = params.first {
                rebuilt.append(first.trimmingCharacters(in: .whitespaces))
            }
            for rawParam in params.dropFirst() {
                let trimmed = rawParam.trimmingCharacters(in: .whitespaces)
                if let eq = trimmed.firstIndex(of: "="),
                   trimmed[..<eq].trimmingCharacters(in: .whitespaces).lowercased() == "charset" {
                    rebuilt.append("charset=\"\(targetCharset)\"")
                    replacedCharset = true
                } else if !trimmed.isEmpty {
                    rebuilt.append(trimmed)
                }
            }
            if !replacedCharset {
                rebuilt.append("charset=\"\(targetCharset)\"")
            }
            let headerName = ctHeader.nameString(in: data)
            guard let replacement = "\(headerName): \(rebuilt.joined(separator: "; "))".data(using: .isoLatin1) else {
                return nil
            }
            return MIMEScanner.Patch(range: ctHeader.fullRange, replacement: replacement)
        } else {
            // No Content-Type header at all: insert before the blank header/body separator.
            let insertAt: Int
            if let lastHeader = part.headers.last {
                insertAt = lastHeader.fullRange.upperBound
                var insertion = Data()
                insertion.append(part.lineEnding)
                insertion.append(Data("Content-Type: text/plain; charset=\"\(targetCharset)\"".utf8))
                return MIMEScanner.Patch(range: insertAt..<insertAt, replacement: insertion)
            }
            return nil
        }
    }

    // MARK: - Transfer-Encoding decoders

    static func decodeBase64Body(_ raw: Data) -> Data? {
        Data(base64Encoded: raw, options: [.ignoreUnknownCharacters])
    }

    static func decodeQuotedPrintable(_ raw: Data) -> Data {
        var out = Data()
        out.reserveCapacity(raw.count)
        let bytes = Array(raw)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x3D { // '='
                if i + 1 < bytes.count && bytes[i + 1] == 0x0A {
                    // Soft line break =\n
                    i += 2
                    continue
                } else if i + 2 < bytes.count && bytes[i + 1] == 0x0D && bytes[i + 2] == 0x0A {
                    // Soft line break =\r\n
                    i += 3
                    continue
                } else if i + 2 < bytes.count,
                          let hi = hexVal(bytes[i + 1]),
                          let lo = hexVal(bytes[i + 2]) {
                    out.append((hi << 4) | lo)
                    i += 3
                    continue
                }
            }
            out.append(b)
            i += 1
        }
        return out
    }

    private static func hexVal(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30
        case 0x41...0x46: return b - 0x41 + 10
        case 0x61...0x66: return b - 0x61 + 10
        default: return nil
        }
    }
}
