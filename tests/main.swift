import Foundation

func msg(_ headers: String, body: String = "body\r\n") -> Data {
    let raw = "From: a@b\r\nMIME-Version: 1.0\r\n" + headers + "\r\n" + body
    return raw.data(using: .isoLatin1)!
}

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print((cond ? "PASS " : "FAIL ") + label)
    if !cond { failures += 1 }
}

func mojibake(_ s: String) -> String {
    String(data: Data(s.utf8), encoding: .isoLatin1)!
}

func mojibakeCP1251(_ s: String) -> String {
    String(data: Data(s.utf8), encoding: .windowsCP1251)!
}

func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

func qEncode(_ s: String) -> String {
    Data(s.utf8).map { String(format: "=%02X", $0) }.joined()
}

func paramCount(_ s: String, _ key: String) -> Int {
    let pattern = "(?<![A-Za-z])\(key)="
    return (try! NSRegularExpression(pattern: pattern)).numberOfMatches(
        in: s, range: NSRange(location: 0, length: (s as NSString).length))
}

// MARK: - 1-6. Core RFC 2231 attachment filenames

let simple = msg(
    "Content-Type: image/png;\r\n" +
    " name*=utf-8''%D0%93%D1%80%D0%B0%D1%84%D0%B8%D0%BA%D0%B0%2D2.png\r\n" +
    "Content-Disposition: attachment;\r\n" +
    " filename*=utf-8''%D0%93%D1%80%D0%B0%D1%84%D0%B8%D0%BA%D0%B0%2D2.png;\r\n" +
    " size=1234\r\n" +
    "Content-Transfer-Encoding: base64\r\n")
if let out = FilenameFixer.fix(simple), let s = String(data: out, encoding: .isoLatin1) {
    let expectB64 = b64("Графика-2.png")
    check("simple: filename encoded", s.contains("filename=\"=?utf-8?B?\(expectB64)?=\""))
    check("simple: name encoded too", s.contains("name=\"=?utf-8?B?\(expectB64)?=\""))
    check("simple: size kept verbatim", s.contains("size=1234"))
    check("simple: body intact", s.hasSuffix("\r\nbody\r\n"))
    check("simple: other headers intact", s.contains("Content-Transfer-Encoding: base64"))
    check("simple: idempotent", FilenameFixer.fix(out) == nil)
} else { check("simple: changed", false) }

let cont = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename*0*=utf-8''%D0%A2%D0%97%20%D0%A0%D0%B5%D0%B3;\r\n" +
    " filename*1*=%D0%B8%D1%81%D1%82%D1%80%D0%B0%D1%86%D0%B8%D1%8F.docx\r\n")
if let out = FilenameFixer.fix(cont), let s = String(data: out, encoding: .isoLatin1) {
    let expect = b64("ТЗ Регистрация.docx")
    check("continuation: merged", s.contains("=?utf-8?B?\(expect)?="))
} else { check("continuation: changed", false) }

let cp = msg("Content-Disposition: attachment; filename*=windows-1251''%CF%F0%E8%E2%E5%F2.txt\r\n")
if let out = FilenameFixer.fix(cp), let s = String(data: out, encoding: .isoLatin1) {
    let expect = b64("Привет.txt")
    check("cp1251: decoded", s.contains("=?utf-8?B?\(expect)?="))
} else { check("cp1251: changed", false) }

let clean = msg("Content-Disposition: attachment; filename=\"report.pdf\"\r\n")
check("clean: untouched", FilenameFixer.fix(clean) == nil)

let signed = msg(
    "Content-Type: multipart/signed; boundary=\"b\"\r\n" +
    "Content-Disposition: attachment; filename*=utf-8''%D0%90.png\r\n")
check("signed: untouched", FilenameFixer.fix(signed) == nil)

let ascii = msg("Content-Disposition: attachment; filename*=utf-8''report%202.pdf\r\n")
if let out = FilenameFixer.fix(ascii), let s = String(data: out, encoding: .isoLatin1) {
    check("ascii: plain quoted", s.contains("filename=\"report 2.pdf\""))
} else { check("ascii: changed", false) }

// MARK: - 7-14. Mojibake repair (Latin-1/CP1252 + CP1251)

let goodName = "изображение.png"
let goodB64 = b64(goodName)

check("repair: utf-8 read as latin-1", MojibakeRepair.repair(mojibake(goodName)) == goodName)
check("repair: double mojibake", MojibakeRepair.repair(mojibake(mojibake(goodName))) == goodName)
check("repair: utf-8 read as cp1251", MojibakeRepair.repair(mojibakeCP1251(goodName)) == goodName)
check("repair: utf-8 read as cp1251 (Привет.pdf)", MojibakeRepair.repair(mojibakeCP1251("Привет.pdf")) == "Привет.pdf")
check("repair: plain ascii untouched", MojibakeRepair.repair("report.pdf") == nil)
check("repair: correct cyrillic untouched", MojibakeRepair.repair(goodName) == nil)
check("repair: cyrillic with ё untouched (Счёт.pdf)", MojibakeRepair.repair("Счёт.pdf") == nil)
check("repair: cyrillic with ё untouched (Алёна.pdf)", MojibakeRepair.repair("Алёна.pdf") == nil)
check("repair: short Russian edge-case untouched (Рё.pdf)", MojibakeRepair.repair("Рё.pdf") == nil)
check("repair: short Russian edge-case untouched (Пё.pdf)", MojibakeRepair.repair("Пё.pdf") == nil)
check("repair: latin-1 name untouched", MojibakeRepair.repair("Résumé.pdf") == nil)
check("repair: german name untouched", MojibakeRepair.repair("Grüße.pdf") == nil)
check("repair: cp1251-as-latin1 untouched", MojibakeRepair.repair("èçîáðàæåíèå.png") == nil)
check("repair: empty untouched", MojibakeRepair.repair("") == nil)

let rawBytes = msg(
    "Content-Type: image/png; name=\"\(mojibake(goodName))\"\r\n" +
    "Content-Disposition: attachment; filename=\"\(mojibake(goodName))\"\r\n")
if let out = FilenameFixer.fix(rawBytes), let s = String(data: out, encoding: .isoLatin1) {
    check("raw: filename encoded", s.contains("filename=\"=?utf-8?B?\(goodB64)?=\""))
    check("raw: name encoded", s.contains("name=\"=?utf-8?B?\(goodB64)?=\""))
    check("raw: idempotent", FilenameFixer.fix(out) == nil)
    check("raw: body intact", s.hasSuffix("\r\nbody\r\n"))
    check("raw: From header intact", s.contains("From: a@b\r\n"))
} else { check("raw: changed", false) }

let doubleEncoded = msg(
    "Content-Disposition: attachment; filename=\"=?utf-8?B?\(b64(mojibake(goodName)))?=\"\r\n")
if let out = FilenameFixer.fix(doubleEncoded), let s = String(data: out, encoding: .isoLatin1) {
    check("double: repaired", s.contains("filename=\"=?utf-8?B?\(goodB64)?=\""))
} else { check("double: changed", false) }

let cp1251MojibakeEncoded = msg(
    "Content-Disposition: attachment; filename=\"=?utf-8?B?\(b64(mojibakeCP1251(goodName)))?=\"\r\n")
if let out = FilenameFixer.fix(cp1251MojibakeEncoded), let s = String(data: out, encoding: .isoLatin1) {
    check("cp1251 mojibake in encoded-word: repaired", s.contains("filename=\"=?utf-8?B?\(goodB64)?=\""))
} else { check("cp1251 mojibake in encoded-word: changed", false) }

let liedCharset = msg(
    "Content-Disposition: attachment; filename=\"=?iso-8859-1?Q?\(qEncode(goodName))?=\"\r\n")
if let out = FilenameFixer.fix(liedCharset), let s = String(data: out, encoding: .isoLatin1) {
    check("lied charset: repaired", s.contains("filename=\"=?utf-8?B?\(goodB64)?=\""))
} else { check("lied charset: changed", false) }

let liedExtended = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename*=iso-8859-1''%D0%B8%D0%B7%D0%BE%D0%B1%D1%80%D0%B0%D0%B6%D0%B5%D0%BD%D0%B8%D0%B5.png\r\n")
if let out = FilenameFixer.fix(liedExtended), let s = String(data: out, encoding: .isoLatin1) {
    check("lied extended: repaired", s.contains("filename=\"=?utf-8?B?\(goodB64)?=\""))
} else { check("lied extended: changed", false) }

let correctWord = msg(
    "Content-Disposition: attachment; filename=\"=?utf-8?B?\(goodB64)?=\"\r\n")
check("correct encoded-word: untouched", FilenameFixer.fix(correctWord) == nil)

let correctCP = msg(
    "Content-Disposition: attachment; filename=\"=?windows-1251?B?\(Data("Привет.txt".data(using: .windowsCP1251)!).base64EncodedString())?=\"\r\n")
check("correct cp1251 word: untouched", FilenameFixer.fix(correctCP) == nil)

let latin1Name = msg(
    "Content-Disposition: attachment; filename=\"R\u{e9}sum\u{e9}.pdf\"\r\n")
check("latin-1 raw name: untouched", FilenameFixer.fix(latin1Name) == nil)

let cp1251Raw = msg(
    "Content-Disposition: attachment; filename=\"\u{e8}\u{e7}\u{ee}\u{e1}\u{f0}\u{e0}\u{e6}\u{e5}\u{ed}\u{e8}\u{e5}.png\"\r\n")
check("cp1251 raw name: untouched", FilenameFixer.fix(cp1251Raw) == nil)

let signedBroken = msg(
    "Content-Type: multipart/signed; boundary=\"b\"\r\n" +
    "Content-Disposition: attachment; filename=\"\(mojibake(goodName))\"\r\n")
check("signed broken: untouched", FilenameFixer.fix(signedBroken) == nil)

// MARK: - 15. Split encoded-words & mid-character UTF-8 splits

let splitName = "Рекомендации_по_заполнению_формы_1.pdf"
let splitWords = msg(
    "Content-Disposition: attachment;\r\n" +
    "    filename=\"=?UTF-8?B?0KDQtdC60L7QvNC10L3QtNCw0YbQuNC4X9C/0L5f0LfQsNC/0L7Qu9C90LXQvdC40Y5f0YTQvtGA0Lw=?=\r\n" +
    "    =?UTF-8?B?0YtfMS5wZGY=?=\"\r\n" +
    "Content-Transfer-Encoding: base64\r\n" +
    "Content-Type: application/pdf;\r\n" +
    "    name=\"=?UTF-8?B?0KDQtdC60L7QvNC10L3QtNCw0YbQuNC4X9C/0L5f0LfQsNC/0L7Qu9C90LXQvdC40Y5f0YTQvtGA0Lw=?=\r\n" +
    "    =?UTF-8?B?0YtfMS5wZGY=?=\"\r\n")
if let out = FilenameFixer.fix(splitWords), let s = String(data: out, encoding: .isoLatin1) {
    check("split words: filename joined", s.contains("filename=\"=?utf-8?B?\(b64(splitName))?=\""))
    check("split words: name joined", s.contains("name=\"=?utf-8?B?\(b64(splitName))?=\""))
    check("split words: idempotent", FilenameFixer.fix(out) == nil)
} else { check("split words: changed", false) }

// Mid-character UTF-8 split across 3 words (word 1 clean, word 2/3 split 'и' 0xD0 / 0xB8)
let midUtf8Bytes = Array("Договор_изображение.pdf".utf8)
let w1 = Data(midUtf8Bytes[0..<14]).base64EncodedString() // "Договор" (valid UTF-8)
let w2 = Data(midUtf8Bytes[14..<16]).base64EncodedString() // "_" + first byte 0xD0 of 'и'
let w3 = Data(midUtf8Bytes[16...]).base64EncodedString()   // second byte 0xB8 of 'и' + rest
let midSplitMsg = msg(
    "Content-Disposition: attachment; filename=\"=?UTF-8?B?\(w1)?= =?UTF-8?B?\(w2)?= =?UTF-8?B?\(w3)?=\"\r\n")
if let out = FilenameFixer.fix(midSplitMsg), let s = String(data: out, encoding: .isoLatin1) {
    check("mid-char UTF-8 split: joined cleanly", s.contains("filename=\"=?utf-8?B?\(b64("Договор_изображение.pdf"))?=\""))
} else { check("mid-char UTF-8 split: changed", false) }

// RFC 2231 *lang tag in encoded-word
let langB64 = Data("Привет.txt".data(using: .windowsCP1251)!).base64EncodedString()
let langWord = msg("Content-Disposition: attachment; filename=\"=?windows-1251*ru?B?\(langB64)?=\"\r\n")
if let out = FilenameFixer.fix(langWord), let s = String(data: out, encoding: .isoLatin1) {
    check("lang tag in encoded-word: repaired", s.contains("filename=\"=?utf-8?B?\(b64("Привет.txt"))?=\""))
    check("lang tag in encoded-word: idempotent", FilenameFixer.fix(out) == nil)
} else { check("lang tag in encoded-word: changed", false) }

// Hybrid RFC 2231 non-extended continuations containing RFC 2047 words
let hybridCont = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename*0=\"=?UTF-8?B?\(w1)?=\";\r\n" +
    " filename*1=\" =?UTF-8?B?\(w2)?= =?UTF-8?B?\(w3)?=\"\r\n")
if let out = FilenameFixer.fix(hybridCont), let s = String(data: out, encoding: .isoLatin1) {
    check("hybrid 2231+2047 continuation: joined", s.contains("filename=\"=?utf-8?B?\(b64("Договор_изображение.pdf"))?=\""))
} else { check("hybrid 2231+2047 continuation: changed", false) }

// MARK: - 16-21. Dual plain + extended parameters

let dual = msg(
    "Content-Type: application/pdf; name=\"????.pdf\";\r\n" +
    " name*=utf-8''%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82.pdf\r\n" +
    "Content-Disposition: attachment;\r\n" +
    " filename=\"????.pdf\";\r\n" +
    " filename*=utf-8''%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82.pdf;\r\n" +
    " size=1234\r\n")
let privet = "Привет.pdf"
if let out = FilenameFixer.fix(dual), let s = String(data: out, encoding: .isoLatin1) {
    check("dual: filename is the real name", s.contains("filename=\"=?utf-8?B?\(b64(privet))?=\""))
    check("dual: name is the real name", s.contains("name=\"=?utf-8?B?\(b64(privet))?=\""))
    check("dual: question marks gone", !s.contains("????"))
    check("dual: one filename parameter", paramCount(s, "filename") == 1)
    check("dual: one name parameter", paramCount(s, "name") == 1)
    check("dual: size kept verbatim", s.contains("size=1234"))
    check("dual: idempotent", FilenameFixer.fix(out) == nil)
} else { check("dual: changed", false) }

let translit = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename=\"Privet.pdf\";\r\n" +
    " filename*=utf-8''%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82.pdf\r\n")
if let out = FilenameFixer.fix(translit), let s = String(data: out, encoding: .isoLatin1) {
    check("translit: extended wins", s.contains("filename=\"=?utf-8?B?\(b64(privet))?=\""))
    check("translit: fallback dropped", !s.contains("Privet.pdf"))
    check("translit: one filename parameter", paramCount(s, "filename") == 1)
} else { check("translit: changed", false) }

let dualCont = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename=\"???.docx\";\r\n" +
    " filename*0*=utf-8''%D0%A2%D0%97%20%D0%A0%D0%B5%D0%B3;\r\n" +
    " filename*1*=%D0%B8%D1%81%D1%82%D1%80%D0%B0%D1%86%D0%B8%D1%8F.docx\r\n")
if let out = FilenameFixer.fix(dualCont), let s = String(data: out, encoding: .isoLatin1) {
    let expect = b64("ТЗ Регистрация.docx")
    check("dual continuation: merged", s.contains("filename=\"=?utf-8?B?\(expect)?=\""))
    check("dual continuation: placeholder dropped", !s.contains("???"))
    check("dual continuation: one filename", paramCount(s, "filename") == 1)
} else { check("dual continuation: changed", false) }

let dualMojibake = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename=\"\(mojibake(goodName))\";\r\n" +
    " filename*=utf-8''%D0%B8%D0%B7%D0%BE%D0%B1%D1%80%D0%B0%D0%B6%D0%B5%D0%BD%D0%B8%D0%B5.png\r\n")
if let out = FilenameFixer.fix(dualMojibake), let s = String(data: out, encoding: .isoLatin1) {
    check("dual mojibake: real name", s.contains("filename=\"=?utf-8?B?\(goodB64)?=\""))
    check("dual mojibake: one filename", paramCount(s, "filename") == 1)
} else { check("dual mojibake: changed", false) }

let brokenStar = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename=\"report.pdf\";\r\n" +
    " filename*=utf-8''%FF%FE.pdf\r\n")
check("broken star: plain kept", FilenameFixer.fix(brokenStar) == nil)

let brokenPercent = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename=\"report.pdf\";\r\n" +
    " filename*=utf-8''%ZZ.pdf\r\n")
check("broken percent: plain kept", FilenameFixer.fix(brokenPercent) == nil)

let brokenStarMojibake = msg(
    "Content-Disposition: attachment;\r\n" +
    " filename=\"\(mojibake(goodName))\";\r\n" +
    " filename*=utf-8''%FF%FE.png\r\n")
if let out = FilenameFixer.fix(brokenStarMojibake), let s = String(data: out, encoding: .isoLatin1) {
    check("broken star mojibake: plain repaired", s.contains("filename=\"=?utf-8?B?\(goodB64)?=\""))
    check("broken star mojibake: star not copied", !s.contains("filename*"))
    check("broken star mojibake: one filename", paramCount(s, "filename") == 1)
} else { check("broken star mojibake: changed", false) }

// MARK: - 22. MIME structure safety (body untouched, long signed headers, nested signed, escaped backslash)

let bodyWithFakeHeader = msg(
    "Content-Type: text/plain; charset=utf-8\r\n",
    body: "Here is an example MIME header:\r\nContent-Disposition: attachment; filename*=utf-8''%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82.pdf\r\n")
check("body safety: header-like text in body untouched", FilenameFixer.fix(bodyWithFakeHeader) == nil)

// Long headers (>10 KB) before multipart/signed must still be recognized as signed
let longPadding = String(repeating: "X-Received-Pad: 0123456789abcdef0123456789abcdef0123456789abcdef\r\n", count: 180)
let longSigned = msg(
    longPadding +
    "Content-Type: multipart/signed; boundary=\"sb\"\r\n\r\n" +
    "--sb\r\nContent-Disposition: attachment; filename*=utf-8''%D0%90.png\r\n\r\nxxx\r\n--sb--\r\n",
    body: "")
check("signed >8KB headers: untouched", FilenameFixer.fix(longSigned) == nil)

let pkcs7 = msg(
    "Content-Type: application/pkcs7-mime; name*=utf-8''%D0%90.p7m\r\n")
check("pkcs7-mime: untouched", FilenameFixer.fix(pkcs7) == nil)

// Nested multipart/signed inside multipart/mixed: inner signed untouched, outer sibling fixed
let nestedSigned = """
From: a@b\r
MIME-Version: 1.0\r
Content-Type: multipart/mixed; boundary="outer"\r
\r
--outer\r
Content-Type: multipart/signed; boundary="inner"\r
\r
--inner\r
Content-Disposition: attachment; filename*=utf-8''%D0%90.png\r
\r
signed-data\r
--inner--\r
--outer\r
Content-Disposition: attachment; filename*=utf-8''%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82.pdf\r
\r
unsigned-data\r
--outer--\r
""".data(using: .isoLatin1)!
if let out = FilenameFixer.fix(nestedSigned), let s = String(data: out, encoding: .isoLatin1) {
    check("nested signed: inner signed part untouched", s.contains("filename*=utf-8''%D0%90.png"))
    check("nested signed: outer unsigned sibling fixed", s.contains("filename=\"=?utf-8?B?\(b64(privet))?=\""))
} else { check("nested signed: changed", false) }

// Escaped backslash right before closing quote in preceding parameter
let escapedSlash = msg(
    "Content-Disposition: attachment; x-tag=\"foo\\\\\"; filename*=utf-8''%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82.pdf\r\n")
if let out = FilenameFixer.fix(escapedSlash), let s = String(data: out, encoding: .isoLatin1) {
    check("escaped backslash before quote: parsed", s.contains("filename=\"=?utf-8?B?\(b64(privet))?=\""))
} else { check("escaped backslash before quote: changed", false) }

// MARK: - 23. Cross-header sync, Windows paths, NFC normalization

let unnamedAttachment = msg(
    "Content-Type: application/pdf; name=\"=?utf-8?B?\(b64(privet))?=\"\r\n" +
    "Content-Disposition: attachment\r\n")
if let out = FilenameFixer.fix(unnamedAttachment), let s = String(data: out, encoding: .isoLatin1) {
    check("unnamed attachment: filename synced from Content-Type", s.contains("Content-Disposition: attachment; filename=\"=?utf-8?B?\(b64(privet))?=\""))
    check("unnamed attachment: idempotent", FilenameFixer.fix(out) == nil)
} else { check("unnamed attachment: changed", false) }

let crossPlaceholder = msg(
    "Content-Type: application/pdf; name*=utf-8''%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82.pdf\r\n" +
    "Content-Disposition: attachment; filename=\"????.pdf\"\r\n")
if let out = FilenameFixer.fix(crossPlaceholder), let s = String(data: out, encoding: .isoLatin1) {
    check("cross-header placeholder: CD fixed from CT", s.contains("Content-Disposition: attachment; filename=\"=?utf-8?B?\(b64(privet))?=\""))
    check("cross-header placeholder: question marks gone", !s.contains("????"))
    check("cross-header placeholder: idempotent", FilenameFixer.fix(out) == nil)
} else { check("cross-header placeholder: changed", false) }

let winPath = msg(
    "Content-Disposition: attachment; filename=\"C:\\\\Users\\\\Ivan\\\\Documents\\\\report.pdf\"\r\n")
if let out = FilenameFixer.fix(winPath), let s = String(data: out, encoding: .isoLatin1) {
    check("windows path: stripped to basename", s.contains("filename=\"report.pdf\""))
    check("windows path: idempotent", FilenameFixer.fix(out) == nil)
} else { check("windows path: changed", false) }

// NFD "Файл.pdf" (й = и + U+0306) -> NFC "Файл.pdf"
let nfdPercent = "Фa%D0%B8%CC%86%D0%BB.pdf"
let nfdMsg = msg("Content-Disposition: attachment; filename*=utf-8''%D0%A4%D0%B0%D0%B8%CC%86%D0%BB.pdf\r\n")
if let out = FilenameFixer.fix(nfdMsg), let s = String(data: out, encoding: .isoLatin1) {
    _ = nfdPercent
    check("NFD -> NFC normalization", s.contains("filename=\"=?utf-8?B?\(b64("Файл.pdf"))?=\""))
} else { check("NFD -> NFC normalization: changed", false) }

// MARK: - 24. HeaderFixer (Subject, From, To)

let rawSubjectMsg = ("From: a@b\r\nSubject: " + mojibake("Счёт на оплату") + "\r\nMIME-Version: 1.0\r\n\r\nbody\r\n").data(using: .isoLatin1)!
if let out = FilenameFixer.fix(rawSubjectMsg), let s = String(data: out, encoding: .isoLatin1) {
    check("subject raw utf-8: encoded", s.contains("Subject: =?utf-8?B?\(b64("Счёт на оплату"))?="))
    check("subject raw utf-8: idempotent", FilenameFixer.fix(out) == nil)
} else { check("subject raw utf-8: changed", false) }

let splitSubjectBytes = Array("Срочный отчёт по проекту".utf8)
let sw1 = Data(splitSubjectBytes[0..<13]).base64EncodedString() // cuts 'й' mid-char
let sw2 = Data(splitSubjectBytes[13...]).base64EncodedString()
let splitSubjectMsg = "From: a@b\r\nSubject: =?UTF-8?B?\(sw1)?= =?UTF-8?B?\(sw2)?=\r\nMIME-Version: 1.0\r\n\r\nbody\r\n".data(using: .isoLatin1)!
if let out = FilenameFixer.fix(splitSubjectMsg), let s = String(data: out, encoding: .isoLatin1) {
    let decodedSubj = EncodedWord.decode(s.components(separatedBy: "\r\n").first { $0.hasPrefix("Subject:") } ?? "")
    check("subject mid-char split: decoded cleanly", decodedSubj == "Subject: Срочный отчёт по проекту")
    check("subject mid-char split: idempotent", FilenameFixer.fix(out) == nil)
} else { check("subject mid-char split: changed", false) }

let brokenFromMsg = ("From: " + mojibake("Иван Петров") + " <ivan@example.ru>\r\nTo: a@b\r\nMIME-Version: 1.0\r\n\r\nbody\r\n").data(using: .isoLatin1)!
if let out = FilenameFixer.fix(brokenFromMsg), let s = String(data: out, encoding: .isoLatin1) {
    check("from display name: fixed", s.contains("=?utf-8?B?\(b64("Иван Петров"))?= <ivan@example.ru>"))
    check("from display name: idempotent", FilenameFixer.fix(out) == nil)
} else { check("from display name: changed", false) }

// MARK: - 25. BodyCharsetFixer (text/plain, text/html, text/calendar)

let missingCharsetBody = "Добрый день! Это письмо без charset.\r\n"
let missingCharsetMsg = Data(("From: a@b\r\nMIME-Version: 1.0\r\nContent-Type: text/plain\r\n\r\n" + missingCharsetBody).utf8)
if let out = FilenameFixer.fix(missingCharsetMsg), let s = String(data: out, encoding: .utf8) {
    check("body missing charset: utf-8 added", s.contains("Content-Type: text/plain; charset=\"utf-8\""))
    check("body missing charset: body untouched", s.hasSuffix(missingCharsetBody))
    check("body missing charset: idempotent", FilenameFixer.fix(out) == nil)
} else { check("body missing charset: changed", false) }

let lyingCharsetMsg = Data(("From: a@b\r\nMIME-Version: 1.0\r\nContent-Type: text/html; charset=iso-8859-1\r\n\r\n<html><body>Привет, мир!</body></html>\r\n").utf8)
if let out = FilenameFixer.fix(lyingCharsetMsg), let s = String(data: out, encoding: .utf8) {
    check("body lying iso-8859-1 -> utf-8", s.contains("Content-Type: text/html; charset=\"utf-8\""))
    check("body lying charset: idempotent", FilenameFixer.fix(out) == nil)
} else { check("body lying charset: changed", false) }

var htmlMetaCP1251 = Data("From: a@b\r\nMIME-Version: 1.0\r\nContent-Type: text/html\r\n\r\n".utf8)
htmlMetaCP1251.append("<html><head><meta charset=\"windows-1251\"></head><body>Привет</body></html>\r\n".data(using: .windowsCP1251)!)
if let out = FilenameFixer.fix(htmlMetaCP1251), let head = String(data: out.prefix(120), encoding: .isoLatin1) {
    check("body html <meta charset=windows-1251>: honored", head.contains("Content-Type: text/html; charset=\"windows-1251\""))
    check("body html <meta>: idempotent", FilenameFixer.fix(out) == nil)
} else { check("body html <meta>: changed", false) }

let icsBody = "BEGIN:VCALENDAR\r\nSUMMARY:Встреча по проекту\r\nEND:VCALENDAR\r\n"
let icsMsg = Data(("From: a@b\r\nMIME-Version: 1.0\r\nContent-Type: text/calendar; method=REQUEST\r\n\r\n" + icsBody).utf8)
if let out = FilenameFixer.fix(icsMsg), let s = String(data: out, encoding: .utf8) {
    check("calendar missing charset: utf-8 added", s.contains("Content-Type: text/calendar; method=REQUEST; charset=\"utf-8\""))
    check("calendar missing charset: idempotent", FilenameFixer.fix(out) == nil)
} else { check("calendar missing charset: changed", false) }

// Genuine ISO-8859-1 French body must stay untouched
var genuineFrench = Data("From: a@b\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=iso-8859-1\r\n\r\n".utf8)
genuineFrench.append("Bonjour, voici le résumé de la réunion à bientôt.\r\n".data(using: .isoLatin1)!)
check("genuine iso-8859-1 french body: untouched", FilenameFixer.fix(genuineFrench) == nil)

// MARK: - 26. TNEF (winmail.dat) unpacking

func appendUInt16LE(_ d: inout Data, _ v: UInt16) {
    d.append(UInt8(v & 0xFF))
    d.append(UInt8((v >> 8) & 0xFF))
}
func appendUInt32LE(_ d: inout Data, _ v: UInt32) {
    d.append(UInt8(v & 0xFF))
    d.append(UInt8((v >> 8) & 0xFF))
    d.append(UInt8((v >> 16) & 0xFF))
    d.append(UInt8((v >> 24) & 0xFF))
}
func appendTNEFAttr(_ d: inout Data, level: UInt8, attrID: UInt32, value: Data) {
    d.append(level)
    appendUInt32LE(&d, attrID)
    appendUInt32LE(&d, UInt32(value.count))
    d.append(value)
    var sum: UInt32 = 0
    for b in value { sum &+= UInt32(b) }
    appendUInt16LE(&d, UInt16(sum & 0xFFFF))
}
func makeMAPIStringProp(propType: UInt16, propID: UInt16, raw: Data) -> Data {
    var p = Data()
    appendUInt16LE(&p, propType)
    appendUInt16LE(&p, propID)
    appendUInt32LE(&p, 1) // count = 1
    appendUInt32LE(&p, UInt32(raw.count))
    p.append(raw)
    let pad = (4 - (raw.count % 4)) % 4
    if pad > 0 { p.append(Data(repeating: 0, count: pad)) }
    return p
}

func makeSampleTNEF() -> Data {
    var tnef = Data()
    appendUInt32LE(&tnef, 0x223E9F78) // TNEF signature
    appendUInt16LE(&tnef, 0x0001)     // legacy key

    // Message OEM codepage = 1251
    var cpData = Data()
    appendUInt32LE(&cpData, 1251)
    appendUInt32LE(&cpData, 0)
    appendTNEFAttr(&tnef, level: 0x01, attrID: 0x00060006, value: cpData)

    // Attachment 1: Cyrillic UTF-16LE filename + MIME tag + PDF payload
    appendTNEFAttr(&tnef, level: 0x02, attrID: 0x00069002, value: Data(repeating: 0, count: 14)) // attAttachRenddata
    appendTNEFAttr(&tnef, level: 0x02, attrID: 0x00018010, value: Data("DOGOVO~1.PDF\0".utf8))   // short fallback
    let pdfPayload = Data("%PDF-1.4 sample content".utf8)
    appendTNEFAttr(&tnef, level: 0x02, attrID: 0x0006800F, value: pdfPayload)

    var mapi = Data()
    appendUInt32LE(&mapi, 2) // 2 properties
    var longNameUTF16 = "Договор 2026.pdf".data(using: .utf16LittleEndian)!
    longNameUTF16.append(contentsOf: [0, 0])
    mapi.append(makeMAPIStringProp(propType: 0x001F, propID: 0x3707, raw: longNameUTF16))
    mapi.append(makeMAPIStringProp(propType: 0x001E, propID: 0x370E, raw: Data("application/pdf\0".utf8)))
    appendTNEFAttr(&tnef, level: 0x02, attrID: 0x00069005, value: mapi)

    // Attachment 2: Plain ASCII notes.txt
    appendTNEFAttr(&tnef, level: 0x02, attrID: 0x00069002, value: Data(repeating: 0, count: 14))
    appendTNEFAttr(&tnef, level: 0x02, attrID: 0x00018010, value: Data("notes.txt\0".utf8))
    appendTNEFAttr(&tnef, level: 0x02, attrID: 0x0006800F, value: Data("Hello from Outlook".utf8))

    return tnef
}

let tnefB64 = makeSampleTNEF().base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
let winmailMsg = Data("""
From: outlook@corp.ru\r
To: mac@example.ru\r
Subject: Test TNEF\r
MIME-Version: 1.0\r
Content-Type: multipart/mixed; boundary="b_tnef"\r
\r
--b_tnef\r
Content-Type: text/plain; charset=utf-8\r
\r
See attached.\r
--b_tnef\r
Content-Type: application/ms-tnef; name="winmail.dat"\r
Content-Disposition: attachment; filename="winmail.dat"\r
Content-Transfer-Encoding: base64\r
\r
\(tnefB64)\r
--b_tnef--\r
""".utf8)

if let out = FilenameFixer.fix(winmailMsg), let s = String(data: out, encoding: .utf8) {
    check("tnef: winmail.dat replaced", !s.contains("application/ms-tnef"))
    check("tnef: unicode Cyrillic PDF extracted", s.contains("Content-Type: application/pdf; name=\"=?utf-8?B?\(b64("Договор 2026.pdf"))?=\""))
    check("tnef: PDF payload preserved", s.contains(Data("%PDF-1.4 sample content".utf8).base64EncodedString()))
    check("tnef: second attachment extracted", s.contains("Content-Type: text/plain; name=\"notes.txt\""))
    check("tnef: second payload preserved", s.contains(Data("Hello from Outlook".utf8).base64EncodedString()))
    check("tnef: original text body intact", s.contains("See attached."))
    check("tnef: idempotent", FilenameFixer.fix(out) == nil)
} else { check("tnef: changed", false) }

let corruptTNEF = Data("""
From: a@b\r
MIME-Version: 1.0\r
Content-Type: application/ms-tnef; name="winmail.dat"\r
Content-Transfer-Encoding: base64\r
\r
bm90LWEtdG5lZi1maWxl\r
""".utf8)
check("tnef corrupt: untouched", FilenameFixer.fix(corruptTNEF) == nil)

// MARK: - 27. MessageInspector (built-in samples + standalone winmail.dat)

for sample in MessageInspector.Sample.allCases {
    let report = MessageInspector.inspect(data: sample.makeData(), sourceName: sample.filename)
    check("inspector sample \(sample.rawValue): repaired", report.wasFixed && !report.findings.isEmpty)
    if let fixed = report.fixedData {
        check("inspector sample \(sample.rawValue): idempotent", FilenameFixer.fix(fixed) == nil)
    }
}

let standaloneReport = MessageInspector.inspect(data: makeSampleTNEF(), sourceName: "winmail.dat")
check("inspector standalone TNEF: detected", standaloneReport.isStandaloneTNEF)
check("inspector standalone TNEF: 2 attachments unpacked", standaloneReport.attachments.count == 2)
check("inspector standalone TNEF: unicode filename", standaloneReport.attachments.first?.filename == "Договор 2026.pdf")

let signedReport = MessageInspector.inspect(data: signed, sourceName: "signed.eml")
check("inspector signed: marked protected", signedReport.isProtectedSigned && !signedReport.wasFixed)

print(failures == 0 ? "\nALL TESTS PASSED" : "\n\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
