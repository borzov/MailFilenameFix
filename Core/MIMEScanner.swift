import Foundation
import Darwin

/// Zero-copy, byte-level RFC 5322 / MIME structure scanner and surgical patcher.
///
/// Scans only header blocks and MIME boundaries (jumping across base64/binary
/// bodies with Darwin `memmem`), avoiding full-message `String` conversions,
/// regex scans over message bodies, and redundant allocations.
enum MIMEScanner {

    struct Header {
        /// Exact byte range of the header name (before ':').
        let nameRange: Range<Int>
        /// Exact byte range of the raw value (after ':', including folded continuations,
        /// excluding the trailing CRLF/LF).
        let valueRange: Range<Int>
        /// Byte range from start of header name through end of value (excluding trailing CRLF/LF).
        let fullRange: Range<Int>

        func nameMatches(_ asciiLowercased: [UInt8], in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            guard nameRange.count == asciiLowercased.count else { return false }
            var i = nameRange.lowerBound
            for expected in asciiLowercased {
                var b = bytes[i]
                if b >= 0x41 && b <= 0x5A { b &+= 0x20 } // ASCII toLower
                if b != expected { return false }
                i += 1
            }
            return true
        }

        func nameString(in data: Data) -> String {
            let base = data.startIndex
            return String(data: data[(base + nameRange.lowerBound)..<(base + nameRange.upperBound)], encoding: .isoLatin1) ?? ""
        }

        func valueString(in data: Data) -> String {
            let base = data.startIndex
            return String(data: data[(base + valueRange.lowerBound)..<(base + valueRange.upperBound)], encoding: .isoLatin1) ?? ""
        }
    }

    struct Part {
        let headers: [Header]
        let headerBlockRange: Range<Int>
        let bodyRange: Range<Int>
        let fullRange: Range<Int>
        let isTopLevel: Bool
        let lineEnding: Data
        let parentBoundary: Data?
        let contentType: String?
        let contentTypeHeader: Header?
        let contentDispositionHeader: Header?
        let contentTransferEncoding: String?
    }

    struct Patch {
        let range: Range<Int>
        let replacement: Data
    }

    private static let maxDepth = 16
    private static let ctName: [UInt8] = Array("content-type".utf8)
    private static let cdName: [UInt8] = Array("content-disposition".utf8)
    private static let cteName: [UInt8] = Array("content-transfer-encoding".utf8)

    /// Walks all non-signed/non-encrypted MIME parts in `data`.
    /// Returns `false` if the top-level message is cryptographically signed or encrypted
    /// (in which case the caller must leave the message completely untouched).
    @discardableResult
    static func scan(_ data: Data, visitor: (Part) -> Void) -> Bool {
        data.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard bytes.count > 0 else { return true }
            return scanPart(
                data: data,
                bytes: bytes,
                range: 0..<bytes.count,
                isTopLevel: true,
                parentBoundary: nil,
                depth: 0,
                visitor: visitor
            )
        }
    }

    /// Applies non-overlapping byte patches to `data` in a single output allocation.
    static func apply(_ patches: [Patch], to data: Data) -> Data? {
        guard !patches.isEmpty else { return nil }
        let sorted = patches.sorted { $0.range.lowerBound < $1.range.lowerBound }
        // Guard against overlapping patches (defensive).
        var clean: [Patch] = []
        clean.reserveCapacity(sorted.count)
        var lastEnd = 0
        for p in sorted {
            guard p.range.lowerBound >= lastEnd, p.range.lowerBound <= p.range.upperBound,
                  p.range.upperBound <= data.count else { continue }
            clean.append(p)
            lastEnd = p.range.upperBound
        }
        guard !clean.isEmpty else { return nil }

        var newLength = data.count
        for p in clean {
            newLength += p.replacement.count - p.range.count
        }
        var out = Data()
        out.reserveCapacity(max(newLength, 0))
        let base = data.startIndex
        var cursor = 0
        for p in clean {
            if p.range.lowerBound > cursor {
                out.append(data[(base + cursor)..<(base + p.range.lowerBound)])
            }
            out.append(p.replacement)
            cursor = p.range.upperBound
        }
        if cursor < data.count {
            out.append(data[(base + cursor)..<(base + data.count)])
        }
        return out
    }

    // MARK: - Recursive part scanner

    private static func scanPart(
        data: Data,
        bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        isTopLevel: Bool,
        parentBoundary: Data?,
        depth: Int,
        visitor: (Part) -> Void
    ) -> Bool {
        guard depth < maxDepth, range.lowerBound < range.upperBound else { return true }

        let (headers, bodyStart, lineEnding) = parseHeaders(bytes: bytes, range: range)
        let headerBlockRange = range.lowerBound..<bodyStart
        let bodyRange = bodyStart..<range.upperBound

        var ctHeader: Header? = nil
        var cdHeader: Header? = nil
        var cteHeader: Header? = nil
        for h in headers {
            if ctHeader == nil && h.nameMatches(ctName, in: bytes) {
                ctHeader = h
            } else if cdHeader == nil && h.nameMatches(cdName, in: bytes) {
                cdHeader = h
            } else if cteHeader == nil && h.nameMatches(cteName, in: bytes) {
                cteHeader = h
            }
        }

        let ctValue = ctHeader?.valueString(in: data)
        let mediaType = ctValue.flatMap { parseMediaType($0) }
        let cteValue = cteHeader?.valueString(in: data)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        // Never touch cryptographically signed or encrypted messages/subtrees.
        if let mt = mediaType, isProtectedMediaType(mt) {
            return !isTopLevel
        }

        let part = Part(
            headers: headers,
            headerBlockRange: headerBlockRange,
            bodyRange: bodyRange,
            fullRange: range,
            isTopLevel: isTopLevel,
            lineEnding: lineEnding,
            parentBoundary: parentBoundary,
            contentType: mediaType,
            contentTypeHeader: ctHeader,
            contentDispositionHeader: cdHeader,
            contentTransferEncoding: cteValue
        )

        visitor(part)

        // Recurse into multipart children.
        if let mt = mediaType, mt.hasPrefix("multipart/"), let ctVal = ctValue,
           let boundaryStr = extractBoundary(from: ctVal), !boundaryStr.isEmpty {
            let boundaryData = Data(boundaryStr.utf8)
            let childRanges = splitMultipartBody(bytes: bytes, bodyRange: bodyRange, boundary: boundaryData)
            for childRange in childRanges {
                _ = scanPart(
                    data: data,
                    bytes: bytes,
                    range: childRange,
                    isTopLevel: false,
                    parentBoundary: boundaryData,
                    depth: depth + 1,
                    visitor: visitor
                )
            }
        } else if mediaType == "message/rfc822" && bodyRange.count > 0 {
            // Also fix forwarded emails inside message/rfc822 parts.
            _ = scanPart(
                data: data,
                bytes: bytes,
                range: bodyRange,
                isTopLevel: false,
                parentBoundary: nil,
                depth: depth + 1,
                visitor: visitor
            )
        }

        return true
    }

    private static func isProtectedMediaType(_ lowerMediaType: String) -> Bool {
        lowerMediaType == "multipart/signed"
            || lowerMediaType == "multipart/encrypted"
            || lowerMediaType == "application/pkcs7-mime"
            || lowerMediaType == "application/x-pkcs7-mime"
    }

    // MARK: - Header block parsing

    private static func parseHeaders(
        bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>
    ) -> (headers: [Header], bodyStart: Int, lineEnding: Data) {
        var headers: [Header] = []
        var pos = range.lowerBound
        let end = range.upperBound
        var detectedCRLF: Bool? = nil

        var currentNameRange: Range<Int>? = nil
        var currentValueStart: Int = 0
        var currentValueEnd: Int = 0

        func flushCurrent() {
            if let nr = currentNameRange {
                headers.append(Header(
                    nameRange: nr,
                    valueRange: currentValueStart..<currentValueEnd,
                    fullRange: nr.lowerBound..<currentValueEnd
                ))
                currentNameRange = nil
            }
        }

        while pos < end {
            // Find end of current line using memchr for '\n'
            let lineStart = pos
            let remaining = end - pos
            let nlPtr = memchr(bytes.baseAddress! + pos, Int32(0x0A), remaining)
            let lineEndExclusive: Int
            let nextPos: Int
            if let ptr = nlPtr {
                let nlOffset = UnsafeRawPointer(ptr) - UnsafeRawPointer(bytes.baseAddress!)
                if nlOffset > lineStart && bytes[nlOffset - 1] == 0x0D {
                    lineEndExclusive = nlOffset - 1
                    if detectedCRLF == nil { detectedCRLF = true }
                } else {
                    lineEndExclusive = nlOffset
                    if detectedCRLF == nil { detectedCRLF = false }
                }
                nextPos = nlOffset + 1
            } else {
                lineEndExclusive = end
                nextPos = end
            }

            // Empty line marks end of header block
            if lineEndExclusive == lineStart {
                flushCurrent()
                pos = nextPos
                break
            }

            let firstByte = bytes[lineStart]
            // Continuation (folded) line starts with SP or HTAB
            if (firstByte == 0x20 || firstByte == 0x09), currentNameRange != nil {
                currentValueEnd = lineEndExclusive
                pos = nextPos
                continue
            }

            // New header line: find ':'
            var colonPos = -1
            var scan = lineStart
            while scan < lineEndExclusive {
                let b = bytes[scan]
                if b == 0x3A { // ':'
                    colonPos = scan
                    break
                }
                // RFC 5322 field name chars: printable US-ASCII 33..126 except ':'
                if b < 33 || b > 126 {
                    break
                }
                scan += 1
            }

            if colonPos > lineStart {
                flushCurrent()
                currentNameRange = lineStart..<colonPos
                currentValueStart = colonPos + 1
                currentValueEnd = lineEndExclusive
                pos = nextPos
            } else {
                // Non-header line encountered (e.g. malformed message missing blank line)
                flushCurrent()
                pos = lineStart
                break
            }
        }

        flushCurrent()
        let lineEnding = (detectedCRLF ?? true) ? Data([0x0D, 0x0A]) : Data([0x0A])
        return (headers, pos, lineEnding)
    }

    // MARK: - Multipart boundary splitting (SIMD-accelerated via memmem)

    private static func splitMultipartBody(
        bytes: UnsafeBufferPointer<UInt8>,
        bodyRange: Range<Int>,
        boundary: Data
    ) -> [Range<Int>] {
        guard bodyRange.count > boundary.count + 2 else { return [] }
        var marker = Data([0x2D, 0x2D]) // "--"
        marker.append(boundary)
        let markerCount = marker.count

        var boundaries: [(delimiterStart: Int, contentStart: Int, isClosing: Bool)] = []

        marker.withUnsafeBytes { markerRaw in
            guard let markerPtr = markerRaw.baseAddress else { return }
            let basePtr = bytes.baseAddress!
            var searchPos = bodyRange.lowerBound
            let end = bodyRange.upperBound

            while searchPos + markerCount <= end {
                // Fast SIMD scan for '-' (0x2D): '-' never appears in base64 payloads,
                // so NEON memchr skips multi-megabyte attachments at memory bandwidth.
                guard let found = memchr(basePtr + searchPos, Int32(0x2D), end - searchPos) else {
                    break
                }
                let matchOffset = UnsafeRawPointer(found) - UnsafeRawPointer(basePtr)
                let afterMarker = matchOffset + markerCount
                guard afterMarker <= end else { break }

                // Quick reject before memcmp: second byte must also be '-' and boundary must match
                guard bytes[matchOffset + 1] == 0x2D,
                      memcmp(basePtr + matchOffset, markerPtr, markerCount) == 0 else {
                    searchPos = matchOffset + 1
                    continue
                }

                // Delimiter must be at start of body or immediately after LF
                let atLineStart: Bool
                let delimiterStart: Int
                if matchOffset == bodyRange.lowerBound {
                    atLineStart = true
                    delimiterStart = matchOffset
                } else if bytes[matchOffset - 1] == 0x0A {
                    atLineStart = true
                    if matchOffset >= bodyRange.lowerBound + 2 && bytes[matchOffset - 2] == 0x0D {
                        delimiterStart = matchOffset - 2
                    } else {
                        delimiterStart = matchOffset - 1
                    }
                } else {
                    atLineStart = false
                    delimiterStart = matchOffset
                }

                if atLineStart {
                    // Check closing "--" or end-of-line (with optional trailing linear whitespace)
                    if afterMarker + 1 < end && bytes[afterMarker] == 0x2D && bytes[afterMarker + 1] == 0x2D {
                        boundaries.append((delimiterStart, afterMarker + 2, true))
                        break
                    }
                    var p = afterMarker
                    while p < end && (bytes[p] == 0x20 || bytes[p] == 0x09) { p += 1 }
                    if p < end && bytes[p] == 0x0D && p + 1 < end && bytes[p + 1] == 0x0A {
                        boundaries.append((delimiterStart, p + 2, false))
                        searchPos = p + 2
                        continue
                    } else if p < end && bytes[p] == 0x0A {
                        boundaries.append((delimiterStart, p + 1, false))
                        searchPos = p + 1
                        continue
                    } else if p == end {
                        boundaries.append((delimiterStart, p, true))
                        break
                    }
                }
                searchPos = matchOffset + 1
            }
        }

        guard !boundaries.isEmpty else { return [] }
        var parts: [Range<Int>] = []
        parts.reserveCapacity(boundaries.count)
        for i in 0..<boundaries.count {
            let b = boundaries[i]
            if b.isClosing { break }
            let partStart = b.contentStart
            let partEnd = (i + 1 < boundaries.count) ? boundaries[i + 1].delimiterStart : bodyRange.upperBound
            if partStart <= partEnd {
                parts.append(partStart..<partEnd)
            }
        }
        return parts
    }

    // MARK: - Content-Type helpers

    static func unfoldHeaderValue(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    static func splitParameters(_ value: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in value {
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
            if ch == ";" && !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        parts.append(current)
        return parts
    }

    static func unquote(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 else {
            return trimmed
        }
        var out = ""
        var escaped = false
        for ch in trimmed.dropFirst().dropLast() {
            if escaped {
                out.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        if escaped { out.append("\\") }
        return out
    }

    static func parseMediaType(_ ctValue: String) -> String? {
        let flat = unfoldHeaderValue(ctValue)
        let first = splitParameters(flat).first ?? ""
        // Strip optional RFC 2822 comments if present
        let cleaned = first.trimmingCharacters(in: .whitespaces).lowercased()
        return cleaned.isEmpty ? nil : cleaned
    }

    static func extractBoundary(from ctValue: String) -> String? {
        let flat = unfoldHeaderValue(ctValue)
        let params = splitParameters(flat)
        for part in params.dropFirst() {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "boundary" {
                let raw = String(trimmed[trimmed.index(after: eq)...])
                return unquote(raw)
            }
        }
        return nil
    }
}
