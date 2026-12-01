import Foundation

/// Parser and MIME expander for Microsoft Outlook TNEF (`winmail.dat`,
/// `application/ms-tnef`) containers per `[MS-OXTNEF]`.
///
/// Extracts attached files—including full Unicode (UTF-16LE) filenames and MIME
/// types stored inside MAPI `attAttachment` property streams—and rewrites the
/// opaque `winmail.dat` MIME part into standard MIME attachments that Apple Mail
/// displays natively.
enum TNEFParser {

    struct Attachment {
        var filename: String
        var mimeType: String?
        var data: Data
    }

    private static let tnefSignature: UInt32 = 0x223E9F78
    private static let lvlMessage: UInt8 = 0x01
    private static let lvlAttachment: UInt8 = 0x02

    // TNEF attribute IDs: (type << 16) | id
    private static let attOemCodepage: UInt32 = 0x00060006
    private static let attAttachData: UInt32 = 0x0006800F
    private static let attAttachTitle: UInt32 = 0x00018010
    private static let attAttachRenddata: UInt32 = 0x00069002
    private static let attAttachment: UInt32 = 0x00069005

    // MAPI property tags (IDs)
    private static let prDisplayName: UInt16 = 0x3001
    private static let prAttachDataBin: UInt16 = 0x3701
    private static let prAttachFilename: UInt16 = 0x3704
    private static let prAttachLongFilename: UInt16 = 0x3707
    private static let prAttachMimeTag: UInt16 = 0x370E

    private static let maxAttachments = 100
    private static let maxTotalUnpackedBytes = 50 * 1024 * 1024

    /// Returns true when the MIME part is a Microsoft TNEF (`winmail.dat`) container.
    static func isTNEFPart(_ part: MIMEScanner.Part, data: Data) -> Bool {
        if let mt = part.contentType,
           mt == "application/ms-tnef" || mt == "application/vnd.ms-tnef" {
            return true
        }
        // Some gateways mark winmail.dat as application/octet-stream
        if let cd = part.contentDispositionHeader?.valueString(in: data),
           cd.range(of: "winmail.dat", options: .caseInsensitive) != nil {
            return true
        }
        if let ct = part.contentTypeHeader?.valueString(in: data),
           ct.range(of: "winmail.dat", options: .caseInsensitive) != nil {
            return true
        }
        return false
    }

    /// Expands a TNEF MIME part into standard MIME attachments.
    /// Returns a surgical patch replacing the `winmail.dat` part, or `nil` if
    /// the container has no extractable attachments or is malformed.
    static func fixPart(_ part: MIMEScanner.Part, data: Data) -> MIMEScanner.Patch? {
        guard isTNEFPart(part, data: data) else { return nil }
        guard part.bodyRange.count > 16 else { return nil }

        let rawBody = data[part.bodyRange]
        let tnefBytes: Data
        switch part.contentTransferEncoding {
        case "base64":
            guard let decoded = BodyCharsetFixer.decodeBase64Body(rawBody) else { return nil }
            tnefBytes = decoded
        case "quoted-printable":
            tnefBytes = BodyCharsetFixer.decodeQuotedPrintable(rawBody)
        default:
            tnefBytes = rawBody
        }

        let attachments = parseAttachments(from: tnefBytes)
        guard !attachments.isEmpty else { return nil }

        let le = part.lineEnding
        if let parentBoundary = part.parentBoundary {
            // Replace the single winmail.dat part with N sibling parts inside the
            // enclosing multipart container.
            var replacement = Data()
            for (idx, att) in attachments.enumerated() {
                if idx > 0 {
                    replacement.append(le)
                    replacement.append(Data([0x2D, 0x2D])) // "--"
                    replacement.append(parentBoundary)
                    replacement.append(le)
                }
                replacement.append(renderMIMEPart(att, lineEnding: le))
            }
            return MIMEScanner.Patch(range: part.fullRange, replacement: replacement)
        } else if part.isTopLevel {
            // Rare case: the entire message is top-level application/ms-tnef.
            // Convert it to multipart/mixed while keeping all original top headers.
            guard let ctHeader = part.contentTypeHeader else { return nil }
            let boundary = "----=_TNEF_Unpacked_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            var rebuilt = Data()
            // Copy original headers up to Content-Type, replace Content-Type, copy rest
            let headerEnd = part.bodyRange.lowerBound
            rebuilt.append(data[part.fullRange.lowerBound..<ctHeader.fullRange.lowerBound])
            rebuilt.append(Data("Content-Type: multipart/mixed; boundary=\"\(boundary)\"".utf8))
            // Keep remaining headers (skip Content-Transfer-Encoding on top-level multipart)
            let afterCT = ctHeader.fullRange.upperBound
            if afterCT < headerEnd {
                let tailStr = String(data: data[afterCT..<headerEnd], encoding: .isoLatin1) ?? ""
                let filtered = tailStr.components(separatedBy: "\n").filter { line in
                    !line.lowercased().hasPrefix("content-transfer-encoding:")
                        && !line.lowercased().hasPrefix("content-disposition:")
                }.joined(separator: "\n")
                rebuilt.append(Data(filtered.utf8))
            }
            for att in attachments {
                rebuilt.append(Data([0x2D, 0x2D]))
                rebuilt.append(Data(boundary.utf8))
                rebuilt.append(le)
                rebuilt.append(renderMIMEPart(att, lineEnding: le))
                rebuilt.append(le)
            }
            rebuilt.append(Data([0x2D, 0x2D]))
            rebuilt.append(Data(boundary.utf8))
            rebuilt.append(Data([0x2D, 0x2D]))
            rebuilt.append(le)
            return MIMEScanner.Patch(range: part.fullRange, replacement: rebuilt)
        }

        return nil
    }

    // MARK: - Binary TNEF parser ([MS-OXTNEF])

    static func parseAttachments(from data: Data) -> [Attachment] {
        guard data.count >= 6 else { return [] }
        let bytes = Array(data)
        guard readUInt32LE(bytes, at: 0) == tnefSignature else { return [] }

        var pos = 6 // skip 4-byte signature + 2-byte legacy key
        var ansiEncoding: String.Encoding = .windowsCP1252

        var attachments: [Attachment] = []
        var totalUnpacked = 0

        var inAttachment = false
        var currentTitle: String? = nil
        var currentLongName: String? = nil
        var currentDisplayName: String? = nil
        var currentMimeTag: String? = nil
        var currentData: Data? = nil

        func flushCurrentAttachment() {
            guard inAttachment, let payload = currentData, !payload.isEmpty else {
                resetCurrent()
                return
            }
            guard attachments.count < maxAttachments,
                  totalUnpacked + payload.count <= maxTotalUnpackedBytes else {
                resetCurrent()
                return
            }
            var rawName = currentLongName ?? currentTitle ?? currentDisplayName ?? "attachment_\(attachments.count + 1)"
            if let repaired = MojibakeRepair.repair(rawName) {
                rawName = repaired
            }
            rawName = sanitizeFilename(rawName)
            if rawName.isEmpty {
                rawName = "attachment_\(attachments.count + 1)"
            }
            attachments.append(Attachment(
                filename: rawName,
                mimeType: currentMimeTag,
                data: payload
            ))
            totalUnpacked += payload.count
            resetCurrent()
        }

        func resetCurrent() {
            inAttachment = false
            currentTitle = nil
            currentLongName = nil
            currentDisplayName = nil
            currentMimeTag = nil
            currentData = nil
        }

        while pos + 9 <= bytes.count {
            let level = bytes[pos]
            guard level == lvlMessage || level == lvlAttachment else { break }
            guard let attrID = readUInt32LE(bytes, at: pos + 1),
                  let lengthU32 = readUInt32LE(bytes, at: pos + 5) else { break }
            let length = Int(lengthU32)
            let valueStart = pos + 9
            let checksumPos = valueStart + length
            guard length >= 0, checksumPos + 2 <= bytes.count else { break }

            // Verify 16-bit TNEF attribute checksum
            guard let expectedChecksum = readUInt16LE(bytes, at: checksumPos) else { break }
            var sum: UInt32 = 0
            for i in valueStart..<checksumPos {
                sum &+= UInt32(bytes[i])
            }
            guard UInt16(sum & 0xFFFF) == expectedChecksum else { break }

            let slice = Array(bytes[valueStart..<checksumPos])

            if level == lvlMessage {
                if attrID == attOemCodepage, let cp = readUInt32LE(slice, at: 0) {
                    ansiEncoding = encodingForWindowsCodepage(cp)
                }
            } else if level == lvlAttachment {
                switch attrID {
                case attAttachRenddata:
                    flushCurrentAttachment()
                    inAttachment = true
                case attAttachTitle:
                    if !inAttachment { inAttachment = true }
                    if let title = decodeNullTerminatedANSI(slice, encoding: ansiEncoding), !title.isEmpty {
                        currentTitle = title
                    }
                case attAttachData:
                    if !inAttachment { inAttachment = true }
                    currentData = Data(slice)
                case attAttachment:
                    if !inAttachment { inAttachment = true }
                    parseAttachmentMAPIProperties(
                        slice,
                        ansiEncoding: ansiEncoding,
                        longName: &currentLongName,
                        shortName: &currentTitle,
                        displayName: &currentDisplayName,
                        mimeTag: &currentMimeTag,
                        binaryData: &currentData
                    )
                default:
                    break
                }
            }

            pos = checksumPos + 2
        }

        flushCurrentAttachment()
        return attachments
    }

    // MARK: - MAPI property stream parser (for Unicode filenames & MIME tags)

    private static func parseAttachmentMAPIProperties(
        _ bytes: [UInt8],
        ansiEncoding: String.Encoding,
        longName: inout String?,
        shortName: inout String?,
        displayName: inout String?,
        mimeTag: inout String?,
        binaryData: inout Data?
    ) {
        guard let propCount = readUInt32LE(bytes, at: 0) else { return }
        var pos = 4
        let limit = min(Int(propCount), 512)

        for _ in 0..<limit {
            guard pos + 4 <= bytes.count,
                  let propType = readUInt16LE(bytes, at: pos),
                  let propID = readUInt16LE(bytes, at: pos + 2) else { return }
            pos += 4

            // Named property header (propID >= 0x8000)
            if propID >= 0x8000 {
                guard pos + 20 <= bytes.count else { return }
                pos += 16 // GUID
                guard let kind = readUInt32LE(bytes, at: pos) else { return }
                pos += 4
                if kind == 0 {
                    guard pos + 4 <= bytes.count else { return }
                    pos += 4
                } else if kind == 1 {
                    guard let nameLen = readUInt32LE(bytes, at: pos) else { return }
                    pos += 4
                    let padded = align4(Int(nameLen))
                    guard padded >= 0, pos + padded <= bytes.count else { return }
                    pos += padded
                } else {
                    return
                }
            }

            let isMulti = (propType & 0x1000) != 0
            let baseType = propType & 0x0FFF

            switch baseType {
            case 0x0002, 0x000B, 0x0003, 0x0004, 0x000A: // 4-byte padded fixed types
                if isMulti {
                    guard let count = readUInt32LE(bytes, at: pos) else { return }
                    pos += 4
                    let step = (baseType == 0x0002 || baseType == 0x000B) ? 2 : 4
                    let total = align4(Int(count) * step)
                    guard total >= 0, pos + total <= bytes.count else { return }
                    pos += total
                } else {
                    guard pos + 4 <= bytes.count else { return }
                    pos += 4
                }
            case 0x0005, 0x0006, 0x0007, 0x0014, 0x0040: // 8-byte fixed types
                if isMulti {
                    guard let count = readUInt32LE(bytes, at: pos) else { return }
                    pos += 4
                    let total = Int(count) * 8
                    guard total >= 0, pos + total <= bytes.count else { return }
                    pos += total
                } else {
                    guard pos + 8 <= bytes.count else { return }
                    pos += 8
                }
            case 0x0048: // CLSID (16 bytes)
                if isMulti {
                    guard let count = readUInt32LE(bytes, at: pos) else { return }
                    pos += 4
                    let total = Int(count) * 16
                    guard total >= 0, pos + total <= bytes.count else { return }
                    pos += total
                } else {
                    guard pos + 16 <= bytes.count else { return }
                    pos += 16
                }
            case 0x001E, 0x001F, 0x0102, 0x000D: // Variable-length: STRING8, UNICODE, BINARY, OBJECT
                guard let count = readUInt32LE(bytes, at: pos) else { return }
                pos += 4
                let itemCount = min(Int(count), 64)
                for itemIdx in 0..<itemCount {
                    guard let lenU32 = readUInt32LE(bytes, at: pos) else { return }
                    pos += 4
                    let len = Int(lenU32)
                    let padded = align4(len)
                    guard len >= 0, padded >= len, pos + padded <= bytes.count else { return }

                    if itemIdx == 0 && len > 0 {
                        let valSlice = Array(bytes[pos..<(pos + len)])
                        if baseType == 0x001F { // PT_UNICODE (UTF-16LE)
                            if let str = decodeNullTerminatedUTF16LE(valSlice), !str.isEmpty {
                                assignMAPIString(propID: propID, value: str,
                                                 longName: &longName, shortName: &shortName,
                                                 displayName: &displayName, mimeTag: &mimeTag)
                            }
                        } else if baseType == 0x001E { // PT_STRING8
                            if let str = decodeNullTerminatedANSI(valSlice, encoding: ansiEncoding), !str.isEmpty {
                                assignMAPIString(propID: propID, value: str,
                                                 longName: &longName, shortName: &shortName,
                                                 displayName: &displayName, mimeTag: &mimeTag)
                            }
                        } else if baseType == 0x0102 && propID == prAttachDataBin && binaryData == nil {
                            binaryData = Data(valSlice)
                        }
                    }

                    pos += padded
                }
            default:
                // Unknown MAPI type: stop reading remaining properties safely.
                return
            }
        }
    }

    private static func assignMAPIString(
        propID: UInt16,
        value: String,
        longName: inout String?,
        shortName: inout String?,
        displayName: inout String?,
        mimeTag: inout String?
    ) {
        switch propID {
        case prAttachLongFilename: longName = value
        case prAttachFilename: if shortName == nil { shortName = value }
        case prDisplayName: if displayName == nil { displayName = value }
        case prAttachMimeTag: mimeTag = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        default: break
        }
    }

    // MARK: - MIME rendering

    private static func renderMIMEPart(_ att: Attachment, lineEnding: Data) -> Data {
        let le = String(data: lineEnding, encoding: .isoLatin1) ?? "\r\n"
        let mime = att.mimeType ?? inferMIMEType(for: att.filename)
        let encodedName: String
        if att.filename.allSatisfy({ $0.isASCII }) {
            let escaped = att.filename
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            encodedName = "\"\(escaped)\""
        } else {
            encodedName = "\"\(EncodedWord.encode(att.filename))\""
        }

        var out = Data()
        let headers =
            "Content-Type: \(mime); name=\(encodedName)\(le)" +
            "Content-Disposition: attachment; filename=\(encodedName)\(le)" +
            "Content-Transfer-Encoding: base64\(le)\(le)"
        out.append(Data(headers.utf8))
        let b64 = att.data.base64EncodedData(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        if le == "\r\n" {
            out.append(b64)
        } else {
            out.append(Data(b64.filter { $0 != 0x0D }))
        }
        return out
    }

    private static func inferMIMEType(for filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "application/pdf"
        case "doc": return "application/msword"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls": return "application/vnd.ms-excel"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "ppt": return "application/vnd.ms-powerpoint"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "txt": return "text/plain"
        case "csv": return "text/csv"
        case "html", "htm": return "text/html"
        case "xml": return "application/xml"
        case "json": return "application/json"
        case "zip": return "application/zip"
        case "rar": return "application/vnd.rar"
        case "7z": return "application/x-7z-compressed"
        case "ics": return "text/calendar"
        case "vcf": return "text/vcard"
        case "mp3": return "audio/mpeg"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        default: return "application/octet-stream"
        }
    }

    // MARK: - Helpers

    private static func sanitizeFilename(_ name: String) -> String {
        var s = name.precomposedStringWithCanonicalMapping
        // Strip Windows drive/directory paths if present
        if let lastBackslash = s.lastIndex(of: "\\"), s.contains(":") || s.hasPrefix("\\\\") {
            s = String(s[s.index(after: lastBackslash)...])
        }
        s = s.replacingOccurrences(of: "/", with: ":")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s
    }

    private static func align4(_ n: Int) -> Int {
        (n + 3) & ~3
    }

    private static func readUInt16LE(_ b: [UInt8], at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= b.count else { return nil }
        return UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ b: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= b.count else { return nil }
        return UInt32(b[offset])
            | (UInt32(b[offset + 1]) << 8)
            | (UInt32(b[offset + 2]) << 16)
            | (UInt32(b[offset + 3]) << 24)
    }

    private static func decodeNullTerminatedANSI(_ bytes: [UInt8], encoding: String.Encoding) -> String? {
        let trimmed = bytes.prefix { $0 != 0 }
        guard !trimmed.isEmpty else { return nil }
        return String(data: Data(trimmed), encoding: encoding)
            ?? String(data: Data(trimmed), encoding: .utf8)
            ?? String(data: Data(trimmed), encoding: .isoLatin1)
    }

    private static func decodeNullTerminatedUTF16LE(_ bytes: [UInt8]) -> String? {
        var end = bytes.count - (bytes.count % 2)
        var i = 0
        while i + 1 < end {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                end = i
                break
            }
            i += 2
        }
        guard end > 0 else { return nil }
        return String(data: Data(bytes[0..<end]), encoding: .utf16LittleEndian)
    }

    private static func encodingForWindowsCodepage(_ cp: UInt32) -> String.Encoding {
        switch cp {
        case 65001: return .utf8
        case 1251: return .windowsCP1251
        case 1252: return .windowsCP1252
        case 1250: return .windowsCP1250
        case 1253: return .windowsCP1253
        case 1254: return .windowsCP1254
        case 20866: return EncodedWord.encoding(for: "koi8-r")
        case 21866: return EncodedWord.encoding(for: "koi8-u")
        case 866: return EncodedWord.encoding(for: "cp866")
        default:
            let cf = CFStringConvertWindowsCodepageToEncoding(cp)
            if cf != kCFStringEncodingInvalidId {
                return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
            }
            return .windowsCP1252
        }
    }
}
