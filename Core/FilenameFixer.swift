import Foundation

/// Orchestrates byte-surgical repair of incoming RFC 822 / MIME messages
/// for Apple Mail on macOS:
///
///  - Attachment filenames (`Content-Disposition` / `Content-Type`):
///    - RFC 2231/5987 extended parameters (`filename*=utf-8''...`, continuations
///      `filename*0*`/`filename*1*`, hybrid RFC 2231 + RFC 2047 continuations),
///      preferring strictly decoded extended names over ASCII fallbacks (`????.pdf`);
///    - Deterministic mojibake repair (UTF-8 misread as Latin-1/CP1252 or CP1251),
///      including lied charsets and double-encoded words;
///    - Multi-word encoded filenames split across adjacent encoded-words
///      (including mid-character UTF-8 splits) and RFC 2231 `*lang` tags;
///    - Cross-header sync between `Content-Type` (`name`) and `Content-Disposition`
///      (`filename`) when one is missing (`Unnamed Attachment`) or `????` placeholder;
///    - Windows drive/UNC path stripping and NFC Unicode normalization.
///  - Top-level & forwarded headers (`Subject`, `From`, `To`, `Cc`, `Reply-To`):
///    raw UTF-8, deterministic mojibake, mid-character UTF-8 splits, `*lang` tags.
///  - Body & calendar charset repair (`text/plain`, `text/html`, `text/calendar`):
///    missing or lying `charset=` headers proved by `<meta charset>` or strict UTF-8.
///  - Microsoft Outlook `winmail.dat` (`application/ms-tnef`) unpacking into
///    native MIME attachments with full Unicode filenames.
///
/// Cryptographically signed/encrypted messages and subtrees (`multipart/signed`,
/// `multipart/encrypted`, `application/pkcs7-mime`) are never modified.
enum FilenameFixer {

    /// A single parameter key: filename, filename*, filename*0, filename*1*, name...
    private static let keyRegex = try! NSRegularExpression(
        pattern: "^((?:file)?name)(?:\\*(\\d+))?(\\*)?$",
        options: [.caseInsensitive]
    )

    private static let windowsPathRegex = try! NSRegularExpression(
        pattern: "^(?:[A-Za-z]:\\\\|\\\\\\\\[^\\\\]+\\\\)",
        options: []
    )

    /// Returns fixed RFC 822 data, or nil if the message needs no fix.
    static func fix(_ input: Data) -> Data? {
        let data = input.startIndex == 0 ? input : Data(input)
        var patches: [MIMEScanner.Patch] = []

        let safe = MIMEScanner.scan(data) { part in
            // 1. Expand Microsoft Outlook winmail.dat (application/ms-tnef)
            if let tnefPatch = TNEFParser.fixPart(part, data: data) {
                patches.append(tnefPatch)
                return
            }

            // 2. Fix top-level / forwarded message headers (Subject, From, To, Cc, Reply-To)
            let headerPatches = HeaderFixer.fixHeaders(in: part, data: data)
            if !headerPatches.isEmpty {
                patches.append(contentsOf: headerPatches)
            }

            // 3. Fix attachment filename parameters (Content-Type & Content-Disposition)
            let (ctPatch, cdPatch) = fixPartFilenames(part, data: data)
            if let cdPatch {
                patches.append(cdPatch)
            }

            // 4. Fix missing/lying charset on text/plain, text/html, text/calendar bodies
            //    (skipping explicit file attachments so downloads stay byte-identical).
            let isExplicitAttachment = part.contentDispositionHeader?
                .valueString(in: data)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .hasPrefix("attachment") ?? false

            if !isExplicitAttachment, let charsetPatch = BodyCharsetFixer.fixPart(part, data: data) {
                if let ctPatch, ctPatch.range == charsetPatch.range {
                    // Merge charset fix into the already-rebuilt Content-Type header
                    if let merged = mergeCharset(from: charsetPatch.replacement, into: ctPatch.replacement) {
                        patches.append(MIMEScanner.Patch(range: ctPatch.range, replacement: merged))
                    } else {
                        patches.append(ctPatch)
                    }
                } else {
                    if let ctPatch { patches.append(ctPatch) }
                    patches.append(charsetPatch)
                }
            } else if let ctPatch {
                patches.append(ctPatch)
            }
        }

        guard safe else { return nil }
        return MIMEScanner.apply(patches, to: data)
    }

    // MARK: - Part-level filename repair (with Content-Type <-> Content-Disposition sync)

    private struct HeaderFixOutcome {
        let rebuiltValue: String?
        /// Best decoded human-readable filename found in this header (even if the header itself needed no rewrite).
        let bestDecodedName: String?
        /// True when the header currently has a placeholder name like "????.pdf".
        let hasPlaceholderName: Bool
        /// True when the header has no filename/name parameter at all.
        let missingNameParam: Bool
    }

    private static func fixPartFilenames(
        _ part: MIMEScanner.Part,
        data: Data
    ) -> (ctPatch: MIMEScanner.Patch?, cdPatch: MIMEScanner.Patch?) {
        let ctRaw = part.contentTypeHeader?.valueString(in: data)
        let cdRaw = part.contentDispositionHeader?.valueString(in: data)

        var ctOutcome = ctRaw.map { analyzeAndRebuildHeader(value: $0, expectedKey: "name") }
        var cdOutcome = cdRaw.map { analyzeAndRebuildHeader(value: $0, expectedKey: "filename") }

        // Cross-header sync:
        // Case A: Content-Disposition is "attachment" with missing filename ("Unnamed Attachment")
        //         or placeholder ("????.pdf"), while Content-Type has a valid real name.
        if let cdRaw, let cd = cdOutcome,
           let ctName = ctOutcome?.bestDecodedName, !isPlaceholderName(ctName),
           (cd.missingNameParam && isAttachmentDisposition(cdRaw)) || cd.hasPlaceholderName {
            if let synced = injectOrReplaceName(in: cd.rebuiltValue ?? cdRaw, key: "filename", decodedName: ctName) {
                cdOutcome = HeaderFixOutcome(
                    rebuiltValue: synced,
                    bestDecodedName: ctName,
                    hasPlaceholderName: false,
                    missingNameParam: false
                )
            }
        }

        // Case B: Content-Type has placeholder name ("????.pdf"), while Content-Disposition has real filename.
        if let ctRaw, let ct = ctOutcome,
           let cdName = cdOutcome?.bestDecodedName, !isPlaceholderName(cdName),
           ct.hasPlaceholderName {
            if let synced = injectOrReplaceName(in: ct.rebuiltValue ?? ctRaw, key: "name", decodedName: cdName) {
                ctOutcome = HeaderFixOutcome(
                    rebuiltValue: synced,
                    bestDecodedName: cdName,
                    hasPlaceholderName: false,
                    missingNameParam: false
                )
            }
        }

        var ctPatch: MIMEScanner.Patch? = nil
        if let ctHeader = part.contentTypeHeader, let rebuilt = ctOutcome?.rebuiltValue {
            let name = ctHeader.nameString(in: data)
            if let replacement = "\(name): \(rebuilt)".data(using: .isoLatin1) {
                ctPatch = MIMEScanner.Patch(range: ctHeader.fullRange, replacement: replacement)
            }
        }

        var cdPatch: MIMEScanner.Patch? = nil
        if let cdHeader = part.contentDispositionHeader, let rebuilt = cdOutcome?.rebuiltValue {
            let name = cdHeader.nameString(in: data)
            if let replacement = "\(name): \(rebuilt)".data(using: .isoLatin1) {
                cdPatch = MIMEScanner.Patch(range: cdHeader.fullRange, replacement: replacement)
            }
        }

        return (ctPatch, cdPatch)
    }

    // MARK: - Header value parsing & rebuilding

    private struct Param {
        let key: String
        let value: String
    }

    private struct Segment {
        let index: Int
        let extended: Bool
        let raw: String
    }

    private static func analyzeAndRebuildHeader(value: String, expectedKey: String) -> HeaderFixOutcome {
        let flat = MIMEScanner.unfoldHeaderValue(value)
        let rawParts = MIMEScanner.splitParameters(flat)
        guard !rawParts.isEmpty else {
            return HeaderFixOutcome(rebuiltValue: nil, bestDecodedName: nil, hasPlaceholderName: false, missingNameParam: true)
        }
        let mainValue = rawParts[0].trimmingCharacters(in: .whitespaces)
        guard rawParts.count > 1 else {
            return HeaderFixOutcome(rebuiltValue: nil, bestDecodedName: nil, hasPlaceholderName: false, missingNameParam: true)
        }

        var segments: [String: [Segment]] = [:]
        var charsets: [String: String] = [:]
        var plain: [Param] = []
        var others: [String] = [] // preserved verbatim!
        var order: [String] = []

        for part in rawParts.dropFirst() {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard let eq = trimmed.firstIndex(of: "=") else {
                others.append(trimmed)
                continue
            }
            let rawKey = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(trimmed[trimmed.index(after: eq)...])
            let lower = rawKey.lowercased()
            let lowerNS = lower as NSString
            let keyMatch = keyRegex.firstMatch(
                in: lower, range: NSRange(location: 0, length: lowerNS.length))

            if let m = keyMatch,
               m.range(at: 2).location != NSNotFound || m.range(at: 3).location != NSNotFound {
                let base = lowerNS.substring(with: m.range(at: 1))
                let index = m.range(at: 2).location != NSNotFound
                    ? Int(lowerNS.substring(with: m.range(at: 2))) ?? 0 : 0
                let extended = m.range(at: 3).location != NSNotFound
                var payload = MIMEScanner.unquote(rawValue)
                if extended && index == 0 {
                    // charset'lang'data
                    let pieces = payload.split(separator: "'", maxSplits: 2,
                                               omittingEmptySubsequences: false)
                    if pieces.count == 3 {
                        charsets[base] = String(pieces[0])
                        payload = String(pieces[2])
                    }
                }
                if segments[base] == nil { order.append(base) }
                segments[base, default: []].append(
                    Segment(index: index, extended: extended, raw: payload))
            } else if keyMatch != nil {
                plain.append(Param(key: lower, value: MIMEScanner.unquote(rawValue)))
            } else {
                others.append(trimmed)
            }
        }

        guard !segments.isEmpty || !plain.isEmpty else {
            return HeaderFixOutcome(rebuiltValue: nil, bestDecodedName: nil, hasPlaceholderName: false, missingNameParam: true)
        }

        var rebuilt: [String] = [mainValue]
        rebuilt.append(contentsOf: others)

        let plainKeys = Set(plain.map(\.key))
        var decodedExtended: [String: String] = [:]
        for base in order {
            guard let segs = segments[base] else { continue }
            if let text = decodeExtended(segs: segs, charset: charsets[base], strict: true) {
                decodedExtended[base] = text
            } else if !plainKeys.contains(base),
                      let text = decodeExtended(segs: segs, charset: charsets[base], strict: false) {
                decodedExtended[base] = text
            }
        }

        var converted = false
        var bestName: String? = decodedExtended[expectedKey] ?? decodedExtended.values.first
        var hasPlaceholder = false

        for p in plain {
            if decodedExtended[p.key] != nil { continue }
            if let repaired = repairedName(p.value) {
                rebuilt.append(emitName(p.key, repaired))
                converted = true
                if bestName == nil || p.key == expectedKey {
                    bestName = repaired
                }
            } else {
                rebuilt.append("\(p.key)=\(quoted(p.value))")
                let visible = EncodedWord.decode(p.value) ?? p.value
                if p.key == expectedKey {
                    if isPlaceholderName(visible) { hasPlaceholder = true }
                    if bestName == nil { bestName = visible }
                }
            }
        }

        for base in order {
            guard let decoded = decodedExtended[base] else { continue }
            rebuilt.append(emitName(base, decoded))
            converted = true
        }

        return HeaderFixOutcome(
            rebuiltValue: converted ? rebuilt.joined(separator: "; ") : nil,
            bestDecodedName: bestName,
            hasPlaceholderName: hasPlaceholder && decodedExtended[expectedKey] == nil,
            missingNameParam: false
        )
    }

    private static func decodeExtended(
        segs: [Segment],
        charset: String?,
        strict: Bool
    ) -> String? {
        var bytes = Data()
        let hasAnyExtended = segs.contains { $0.extended }

        for seg in segs.sorted(by: { $0.index < $1.index }) {
            if seg.extended {
                if strict {
                    guard let part = strictPercentDecode(seg.raw) else { return nil }
                    bytes.append(part)
                } else {
                    bytes.append(percentDecode(seg.raw))
                }
            } else if let part = seg.raw.data(using: .isoLatin1) {
                bytes.append(part)
            } else {
                return nil
            }
        }

        let encoding = EncodedWord.encoding(for: charset ?? "utf-8")
        let decoded = String(data: bytes, encoding: encoding)
            ?? (strict ? nil : String(data: bytes, encoding: .isoLatin1))
        guard var text = decoded else { return nil }

        // Handle hybrid RFC 2231 non-extended continuations containing RFC 2047 encoded-words:
        // e.g. filename*0="=?utf-8?B?...?="; filename*1="=?utf-8?B?...?="
        if !hasAnyExtended && text.contains("=?"), let wordDecoded = EncodedWord.decode(text) {
            text = wordDecoded
        }

        if let repaired = MojibakeRepair.repair(text) { text = repaired }
        text = sanitizeFilename(text)
        guard !text.isEmpty else { return nil }
        if !isPlausibleName(text) { return nil }
        return text
    }

    /// Decodes a plain filename parameter and repairs it if it is mojibake,
    /// split across several encoded-words, carries an RFC 2231 `*lang` tag,
    /// or contains a Windows drive/UNC path.
    /// Returns nil when the name is already displayed correctly by Mail.
    private static func repairedName(_ raw: String) -> String? {
        let info = EncodedWord.decodeWithInfo(raw)
        let candidate = info?.text ?? raw

        if let repaired = MojibakeRepair.repair(candidate) {
            let clean = sanitizeFilename(repaired)
            return (!clean.isEmpty && isPlausibleName(clean)) ? clean : nil
        }

        if let stripped = stripWindowsPathIfPresent(candidate) {
            let clean = sanitizeFilename(stripped)
            return (!clean.isEmpty && isPlausibleName(clean)) ? clean : nil
        }

        if let info, info.wordCount > 1 || info.hadSplitMultibyte || info.hadLanguageTag {
            let clean = sanitizeFilename(info.text)
            return (!clean.isEmpty && isPlausibleName(clean)) ? clean : nil
        }

        return nil
    }

    // MARK: - Helpers

    private static func emitName(_ base: String, _ decoded: String) -> String {
        let paramValue = decoded.allSatisfy { $0.isASCII }
            ? quoted(decoded) : quoted(EncodedWord.encode(decoded))
        return "\(base)=\(paramValue)"
    }

    private static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func sanitizeFilename(_ s: String) -> String {
        let base = stripWindowsPathIfPresent(s) ?? s
        return base.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "/", with: ":")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripWindowsPathIfPresent(_ s: String) -> String? {
        let ns = s as NSString
        guard windowsPathRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) != nil,
              let lastSlash = s.lastIndex(of: "\\") else { return nil }
        let leaf = String(s[s.index(after: lastSlash)...])
        return leaf.isEmpty ? nil : leaf
    }

    private static func isPlausibleName(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        for scalar in s.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
        }
        return true
    }

    private static func isPlaceholderName(_ name: String) -> Bool {
        let stem: String
        if let dot = name.lastIndex(of: ".") {
            stem = String(name[..<dot])
        } else {
            stem = name
        }
        let nonSep = stem.filter { $0 != "_" && $0 != "-" && $0 != " " }
        guard nonSep.count >= 2 else { return false }
        return nonSep.allSatisfy { $0 == "?" }
    }

    private static func isAttachmentDisposition(_ cdRaw: String) -> Bool {
        let flat = MIMEScanner.unfoldHeaderValue(cdRaw)
        let main = MIMEScanner.splitParameters(flat).first?
            .trimmingCharacters(in: .whitespaces)
            .lowercased() ?? ""
        return main == "attachment"
    }

    private static func injectOrReplaceName(in rawValue: String, key: String, decodedName: String) -> String? {
        let flat = MIMEScanner.unfoldHeaderValue(rawValue)
        let parts = MIMEScanner.splitParameters(flat)
        guard let main = parts.first?.trimmingCharacters(in: .whitespaces), !main.isEmpty else { return nil }

        var rebuilt: [String] = [main]
        var replaced = false
        for rawParam in parts.dropFirst() {
            let trimmed = rawParam.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if let eq = trimmed.firstIndex(of: "=") {
                let k = trimmed[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                if k == key {
                    rebuilt.append(emitName(key, decodedName))
                    replaced = true
                    continue
                }
            }
            rebuilt.append(trimmed)
        }
        if !replaced {
            rebuilt.append(emitName(key, decodedName))
        }
        return rebuilt.joined(separator: "; ")
    }

    private static func mergeCharset(from charsetHeaderData: Data, into ctHeaderData: Data) -> Data? {
        guard let charsetStr = String(data: charsetHeaderData, encoding: .isoLatin1),
              let ctStr = String(data: ctHeaderData, encoding: .isoLatin1),
              let colonA = charsetStr.firstIndex(of: ":"),
              let colonB = ctStr.firstIndex(of: ":") else { return nil }

        let charsetVal = String(charsetStr[charsetStr.index(after: colonA)...])
        var targetCharset: String? = nil
        for p in MIMEScanner.splitParameters(charsetVal).dropFirst() {
            let t = p.trimmingCharacters(in: .whitespaces)
            if let eq = t.firstIndex(of: "="),
               t[..<eq].trimmingCharacters(in: .whitespaces).lowercased() == "charset" {
                targetCharset = t
                break
            }
        }
        guard let targetCharset else { return nil }

        let headerName = String(ctStr[..<colonB])
        let ctVal = String(ctStr[ctStr.index(after: colonB)...])
        let parts = MIMEScanner.splitParameters(ctVal)
        guard let main = parts.first?.trimmingCharacters(in: .whitespaces) else { return nil }
        var rebuilt = [main]
        var replaced = false
        for p in parts.dropFirst() {
            let t = p.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            if let eq = t.firstIndex(of: "="),
               t[..<eq].trimmingCharacters(in: .whitespaces).lowercased() == "charset" {
                rebuilt.append(targetCharset)
                replaced = true
            } else {
                rebuilt.append(t)
            }
        }
        if !replaced { rebuilt.append(targetCharset) }
        return "\(headerName): \(rebuilt.joined(separator: "; "))".data(using: .isoLatin1)
    }

    private static func percentDecode(_ s: String) -> Data {
        var out = Data()
        var iter = s.makeIterator()
        while let ch = iter.next() {
            if ch == "%", let h1 = iter.next(), let h2 = iter.next(),
               let byte = UInt8(String([h1, h2]), radix: 16) {
                out.append(byte)
            } else {
                out.append(contentsOf: String(ch).data(using: .isoLatin1) ?? Data())
            }
        }
        return out
    }

    /// Like percentDecode, but a stray "%" or a non-hex pair is malformed.
    /// Used only when deciding whether filename* may replace filename.
    private static func strictPercentDecode(_ s: String) -> Data? {
        var out = Data()
        var iter = s.makeIterator()
        while let ch = iter.next() {
            if ch == "%" {
                guard let h1 = iter.next(), let h2 = iter.next(),
                      let byte = UInt8(String([h1, h2]), radix: 16) else { return nil }
                out.append(byte)
            } else {
                guard let bytes = String(ch).data(using: .isoLatin1) else { return nil }
                out.append(bytes)
            }
        }
        return out
    }
}
