import Foundation

/// High-level diagnostic inspection and sample-message generator used by the
/// host app so users can inspect, repair, and extract attachments from `.eml`
/// and `winmail.dat` files directly on macOS.
enum MessageInspector {

    enum ChangeKind: String, Sendable {
        case filename
        case header
        case bodyCharset
        case tnef
    }

    struct Finding: Identifiable, Sendable {
        let id = UUID()
        let kind: ChangeKind
        let field: String
        let before: String
        let after: String
    }

    struct ExtractedAttachment: Identifiable, Sendable {
        let id = UUID()
        let filename: String
        let mimeType: String
        let data: Data
    }

    struct Report: Sendable {
        let sourceName: String
        let isStandaloneTNEF: Bool
        let isProtectedSigned: Bool
        let originalSize: Int
        let fixedData: Data?
        let findings: [Finding]
        let attachments: [ExtractedAttachment]
        let elapsedMs: Double

        var wasFixed: Bool {
            !findings.isEmpty || (isStandaloneTNEF && !attachments.isEmpty)
        }
    }

    /// Inspects either a standalone `winmail.dat` (TNEF) file or an `.eml` message.
    static func inspect(data: Data, sourceName: String) -> Report {
        let start = CFAbsoluteTimeGetCurrent()

        // 1. Standalone binary winmail.dat (TNEF signature 0x223E9F78 LE: 78 9F 3E 22)
        if data.count >= 6,
           data[data.startIndex] == 0x78,
           data[data.startIndex + 1] == 0x9F,
           data[data.startIndex + 2] == 0x3E,
           data[data.startIndex + 3] == 0x22 {
            let parsed = TNEFParser.parseAttachments(from: data)
            let attachments = parsed.map {
                ExtractedAttachment(
                    filename: $0.filename,
                    mimeType: $0.mimeType ?? "application/octet-stream",
                    data: $0.data
                )
            }
            let findings = attachments.map {
                Finding(kind: .tnef, field: "winmail.dat", before: sourceName, after: $0.filename)
            }
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return Report(
                sourceName: sourceName,
                isStandaloneTNEF: true,
                isProtectedSigned: false,
                originalSize: data.count,
                fixedData: nil,
                findings: findings,
                attachments: attachments,
                elapsedMs: elapsed
            )
        }

        // 2. Standard RFC 822 / MIME (.eml)
        let isSafe = MIMEScanner.scan(data) { _ in }
        guard isSafe else {
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return Report(
                sourceName: sourceName,
                isStandaloneTNEF: false,
                isProtectedSigned: true,
                originalSize: data.count,
                fixedData: nil,
                findings: [],
                attachments: [],
                elapsedMs: elapsed
            )
        }

        let fixed = FilenameFixer.fix(data)
        let findings = collectFindings(original: data, fixed: fixed)
        let attachments = extractAttachments(from: fixed ?? data)
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        return Report(
            sourceName: sourceName,
            isStandaloneTNEF: false,
            isProtectedSigned: false,
            originalSize: data.count,
            fixedData: fixed,
            findings: findings,
            attachments: attachments,
            elapsedMs: elapsed
        )
    }

    // MARK: - Findings extraction

    private static func collectFindings(original: Data, fixed: Data?) -> [Finding] {
        guard fixed != nil else { return [] }
        var findings: [Finding] = []

        MIMEScanner.scan(original) { part in
            // TNEF unpacking
            if TNEFParser.isTNEFPart(part, data: original),
               TNEFParser.fixPart(part, data: original) != nil {
                let rawBody = original[part.bodyRange]
                let tnefBytes: Data?
                switch part.contentTransferEncoding {
                case "base64": tnefBytes = BodyCharsetFixer.decodeBase64Body(rawBody)
                case "quoted-printable": tnefBytes = BodyCharsetFixer.decodeQuotedPrintable(rawBody)
                default: tnefBytes = rawBody
                }
                let unpacked = tnefBytes.map { TNEFParser.parseAttachments(from: $0) } ?? []
                let names = unpacked.map(\.filename).joined(separator: ", ")
                findings.append(Finding(
                    kind: .tnef,
                    field: "application/ms-tnef",
                    before: "winmail.dat",
                    after: names.isEmpty ? "Unpacked attachments" : names
                ))
                return
            }

            // Top-level / forwarded headers (Subject, From, To, Cc, Reply-To)
            let headerPatches = HeaderFixer.fixHeaders(in: part, data: original)
            for patch in headerPatches {
                let beforeRaw = String(data: original[patch.range], encoding: .isoLatin1) ?? ""
                let afterRaw = String(data: patch.replacement, encoding: .isoLatin1) ?? ""
                let field = beforeRaw.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "Header"
                let beforeVal = stripHeaderName(beforeRaw)
                let afterVal = decodeVisibleHeader(stripHeaderName(afterRaw))
                findings.append(Finding(kind: .header, field: field, before: beforeVal, after: afterVal))
            }

            // Filename parameters (Content-Disposition / Content-Type)
            let partSlice = Data(original[part.fullRange])
            if let cdHeader = part.contentDispositionHeader,
               let partOut = FilenameFixer.fix(partSlice) {
                var afterCD: String? = nil
                MIMEScanner.scan(partOut) { p in
                    if afterCD == nil { afterCD = p.contentDispositionHeader?.valueString(in: partOut) }
                }
                let beforeCD = MIMEScanner.unfoldHeaderValue(cdHeader.valueString(in: original))
                if let afterCD, MIMEScanner.unfoldHeaderValue(afterCD) != beforeCD {
                    findings.append(Finding(
                        kind: .filename,
                        field: "Content-Disposition",
                        before: extractVisibleParam(beforeCD, keys: ["filename*", "filename*0*", "filename"]) ?? beforeCD,
                        after: decodeVisibleHeader(extractVisibleParam(afterCD, keys: ["filename"]) ?? afterCD)
                    ))
                }
            } else if let ctHeader = part.contentTypeHeader,
                      let partOut = FilenameFixer.fix(partSlice) {
                var afterCT: String? = nil
                MIMEScanner.scan(partOut) { p in
                    if afterCT == nil { afterCT = p.contentTypeHeader?.valueString(in: partOut) }
                }
                let beforeCT = MIMEScanner.unfoldHeaderValue(ctHeader.valueString(in: original))
                if let afterCT, MIMEScanner.unfoldHeaderValue(afterCT) != beforeCT,
                   (beforeCT.lowercased().contains("name") || afterCT.lowercased().contains("name")) {
                    findings.append(Finding(
                        kind: .filename,
                        field: "Content-Type",
                        before: extractVisibleParam(beforeCT, keys: ["name*", "name*0*", "name"]) ?? beforeCT,
                        after: decodeVisibleHeader(extractVisibleParam(afterCT, keys: ["name"]) ?? afterCT)
                    ))
                }
            }

            // Body charset repair
            let isExplicitAttachment = part.contentDispositionHeader?
                .valueString(in: original)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .hasPrefix("attachment") ?? false
            if !isExplicitAttachment, let csPatch = BodyCharsetFixer.fixPart(part, data: original) {
                let beforeCT = part.contentTypeHeader.map {
                    MIMEScanner.unfoldHeaderValue($0.valueString(in: original))
                } ?? "(no Content-Type)"
                let afterCT = stripHeaderName(String(data: csPatch.replacement, encoding: .isoLatin1) ?? "")
                findings.append(Finding(
                    kind: .bodyCharset,
                    field: "Content-Type",
                    before: beforeCT,
                    after: afterCT
                ))
            }
        }

        return findings
    }

    private static func extractAttachments(from data: Data) -> [ExtractedAttachment] {
        var list: [ExtractedAttachment] = []
        MIMEScanner.scan(data) { part in
            guard let mt = part.contentType, !mt.hasPrefix("multipart/") else { return }
            let cd = part.contentDispositionHeader?.valueString(in: data)
            let ct = part.contentTypeHeader?.valueString(in: data)
            let isAttachment = cd?.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased().hasPrefix("attachment") ?? false
            let rawName = cd.flatMap { extractVisibleParam($0, keys: ["filename"]) }
                ?? ct.flatMap { extractVisibleParam($0, keys: ["name"]) }
            guard isAttachment || rawName != nil else { return }
            guard part.bodyRange.count > 0 else { return }

            let name = decodeVisibleHeader(rawName ?? "attachment")
            let rawBody = data[part.bodyRange]
            let payload: Data
            switch part.contentTransferEncoding {
            case "base64":
                payload = BodyCharsetFixer.decodeBase64Body(rawBody) ?? rawBody
            case "quoted-printable":
                payload = BodyCharsetFixer.decodeQuotedPrintable(rawBody)
            default:
                payload = rawBody
            }
            list.append(ExtractedAttachment(filename: name, mimeType: mt, data: payload))
        }
        return list
    }

    private static func stripHeaderName(_ raw: String) -> String {
        guard let colon = raw.firstIndex(of: ":") else { return raw }
        return MIMEScanner.unfoldHeaderValue(String(raw[raw.index(after: colon)...]))
    }

    private static func decodeVisibleHeader(_ raw: String) -> String {
        let unquoted = MIMEScanner.unquote(raw)
        return EncodedWord.decode(unquoted) ?? unquoted
    }

    private static func extractVisibleParam(_ headerValue: String, keys: [String]) -> String? {
        let flat = MIMEScanner.unfoldHeaderValue(headerValue)
        let params = MIMEScanner.splitParameters(flat)
        for targetKey in keys {
            for p in params.dropFirst() {
                let t = p.trimmingCharacters(in: .whitespaces)
                guard let eq = t.firstIndex(of: "=") else { continue }
                let k = t[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                if k == targetKey {
                    return MIMEScanner.unquote(String(t[t.index(after: eq)...]))
                }
            }
        }
        return nil
    }

    // MARK: - Built-in sample emails (for live demo & App Review testing)

    enum Sample: String, CaseIterable, Identifiable {
        case brokenFilenames
        case outlookWinmail
        case garbledHeaderAndBody

        var id: String { rawValue }

        var filename: String {
            switch self {
            case .brokenFilenames: return "sample-broken-filenames.eml"
            case .outlookWinmail: return "sample-outlook-winmail.eml"
            case .garbledHeaderAndBody: return "sample-garbled-encoding.eml"
            }
        }

        func makeData() -> Data {
            switch self {
            case .brokenFilenames:
                let mojCP1251 = String(data: Data("Счёт_апрель.pdf".utf8), encoding: .windowsCP1251)!
                let mojB64 = Data(mojCP1251.utf8).base64EncodedString()
                let samplePDF = Data("%PDF-1.4\n% Sample document\n".utf8).base64EncodedString()
                return Data("""
                From: Billing <billing@example.com>\r
                To: User <user@example.com>\r
                Subject: Monthly documents\r
                MIME-Version: 1.0\r
                Content-Type: multipart/mixed; boundary="----=_Sample_Files"\r
                \r
                ------=_Sample_Files\r
                Content-Type: text/plain; charset="utf-8"\r
                \r
                Please find the attached documents.\r
                ------=_Sample_Files\r
                Content-Type: application/pdf; name="????.pdf";\r
                 name*=utf-8''%D0%93%D1%80%D0%B0%D1%84%D0%B8%D0%BA%D0%B0-2026.pdf\r
                Content-Disposition: attachment; filename="????.pdf";\r
                 filename*=utf-8''%D0%93%D1%80%D0%B0%D1%84%D0%B8%D0%BA%D0%B0-2026.pdf\r
                Content-Transfer-Encoding: base64\r
                \r
                \(samplePDF)\r
                ------=_Sample_Files\r
                Content-Type: application/pdf;\r
                 name="=?utf-8?B?\(mojB64)?="\r
                Content-Disposition: attachment;\r
                 filename="=?utf-8?B?\(mojB64)?="\r
                Content-Transfer-Encoding: base64\r
                \r
                \(samplePDF)\r
                ------=_Sample_Files--\r
                """.utf8)

            case .outlookWinmail:
                let tnef = makeSampleTNEF()
                let tnefB64 = tnef.base64EncodedString(options: [
                    .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed
                ])
                return Data("""
                From: Outlook Colleague <colleague@corp.example>\r
                To: User <user@example.com>\r
                Subject: Contract and notes (Outlook RTF)\r
                MIME-Version: 1.0\r
                Content-Type: multipart/mixed; boundary="----=_Sample_TNEF"\r
                \r
                ------=_Sample_TNEF\r
                Content-Type: text/plain; charset="utf-8"\r
                \r
                Sent from Microsoft Outlook in Rich Text format.\r
                ------=_Sample_TNEF\r
                Content-Type: application/ms-tnef; name="winmail.dat"\r
                Content-Disposition: attachment; filename="winmail.dat"\r
                Content-Transfer-Encoding: base64\r
                \r
                \(tnefB64)\r
                ------=_Sample_TNEF--\r
                """.utf8)

            case .garbledHeaderAndBody:
                let rawSubject = String(data: Data("Срочный отчёт за квартал".utf8), encoding: .isoLatin1)!
                let rawFrom = String(data: Data("Иван Петров".utf8), encoding: .isoLatin1)!
                var d = Data()
                d.append(("From: \(rawFrom) <ivan@example.com>\r\n" +
                          "To: User <user@example.com>\r\n" +
                          "Subject: \(rawSubject)\r\n" +
                          "MIME-Version: 1.0\r\n" +
                          "Content-Type: text/html; charset=iso-8859-1\r\n\r\n").data(using: .isoLatin1)!)
                d.append(Data("<html><body><p>Добрый день! Отправляем квартальный отчёт во вложении.</p></body></html>\r\n".utf8))
                return d
            }
        }

        private func makeSampleTNEF() -> Data {
            func appendU16(_ d: inout Data, _ v: UInt16) {
                d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
            }
            func appendU32(_ d: inout Data, _ v: UInt32) {
                d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
                d.append(UInt8((v >> 16) & 0xFF)); d.append(UInt8((v >> 24) & 0xFF))
            }
            func appendAttr(_ d: inout Data, level: UInt8, id: UInt32, val: Data) {
                d.append(level); appendU32(&d, id); appendU32(&d, UInt32(val.count))
                d.append(val)
                var sum: UInt32 = 0
                for b in val { sum &+= UInt32(b) }
                appendU16(&d, UInt16(sum & 0xFFFF))
            }
            func mapiStr(type: UInt16, id: UInt16, raw: Data) -> Data {
                var p = Data()
                appendU16(&p, type); appendU16(&p, id)
                appendU32(&p, 1); appendU32(&p, UInt32(raw.count))
                p.append(raw)
                let pad = (4 - (raw.count % 4)) % 4
                if pad > 0 { p.append(Data(repeating: 0, count: pad)) }
                return p
            }

            var tnef = Data()
            appendU32(&tnef, 0x223E9F78)
            appendU16(&tnef, 0x0001)

            var cp = Data()
            appendU32(&cp, 1251); appendU32(&cp, 0)
            appendAttr(&tnef, level: 0x01, id: 0x00060006, val: cp)

            appendAttr(&tnef, level: 0x02, id: 0x00069002, val: Data(repeating: 0, count: 14))
            appendAttr(&tnef, level: 0x02, id: 0x00018010, val: Data("DOGOVO~1.PDF\0".utf8))
            appendAttr(&tnef, level: 0x02, id: 0x0006800F, val: Data("%PDF-1.4\n% Sample contract unpacked from winmail.dat\n".utf8))

            var mapi = Data()
            appendU32(&mapi, 2)
            var longName = "Договор 2026.pdf".data(using: .utf16LittleEndian)!
            longName.append(contentsOf: [0, 0])
            mapi.append(mapiStr(type: 0x001F, id: 0x3707, raw: longName))
            mapi.append(mapiStr(type: 0x001E, id: 0x370E, raw: Data("application/pdf\0".utf8)))
            appendAttr(&tnef, level: 0x02, id: 0x00069005, val: mapi)

            appendAttr(&tnef, level: 0x02, id: 0x00069002, val: Data(repeating: 0, count: 14))
            appendAttr(&tnef, level: 0x02, id: 0x00018010, val: Data("notes.txt\0".utf8))
            appendAttr(&tnef, level: 0x02, id: 0x0006800F, val: Data("Meeting notes extracted from Outlook winmail.dat.\n".utf8))

            return tnef
        }
    }
}
