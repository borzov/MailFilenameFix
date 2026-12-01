import MailKit
import os

/// Message "decoder" that performs no cryptography: it byte-surgically repairs
/// incoming MIME / encoding / attachment defects that Apple Mail mishandles
/// (broken RFC 2231/2047 filenames, mojibake, split encoded-words, garbled
/// headers/body charsets, and Outlook `winmail.dat` containers).
/// Returns nil (untouched) for every message that needs no repair or is signed/encrypted.
class MessageSecurityHandler: NSObject, MEMessageSecurityHandler {

    static let shared = MessageSecurityHandler()

    private static let log = Logger(
        subsystem: "com.borzov.MailFilenameFix",
        category: "decoder"
    )

    // MARK: - Encoding (outgoing) — not used, pass through

    func getEncodingStatus(for message: MEMessage,
                           composeContext: MEComposeContext,
                           completionHandler: @escaping (MEOutgoingMessageEncodingStatus) -> Void) {
        completionHandler(MEOutgoingMessageEncodingStatus(
            canSign: false, canEncrypt: false,
            securityError: nil, addressesFailingEncryption: []))
    }

    func encode(_ message: MEMessage,
                composeContext: MEComposeContext,
                completionHandler: @escaping (MEMessageEncodingResult) -> Void) {
        completionHandler(MEMessageEncodingResult(
            encodedMessage: nil, signingError: nil, encryptionError: nil))
    }

    // MARK: - Decoding (incoming)

    func decodedMessage(forMessageData data: Data) -> MEDecodedMessage? {
        autoreleasepool {
            let start = CFAbsoluteTimeGetCurrent()
            guard let fixed = FilenameFixer.fix(data) else { return nil }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            Self.log.debug("Repaired message (\(data.count) -> \(fixed.count) bytes) in \(elapsedMs, format: .fixed(precision: 2)) ms")
            let info = MEMessageSecurityInformation(
                signers: [], isEncrypted: false, signingError: nil, encryptionError: nil)
            return MEDecodedMessage(data: fixed, securityInformation: info, context: nil)
        }
    }

    // MARK: - UI hooks — nothing to show

    func extensionViewController(signers messageSigners: [MEMessageSigner]) -> MEExtensionViewController? {
        return nil
    }

    func extensionViewController(messageContext context: Data) -> MEExtensionViewController? {
        return nil
    }

    func primaryActionClicked(forMessageContext context: Data,
                              completionHandler: @escaping (MEExtensionViewController?) -> Void) {
        completionHandler(nil)
    }
}
