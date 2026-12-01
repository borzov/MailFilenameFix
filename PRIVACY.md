# Privacy Policy — Mail Filename Fix

*Last updated: December 1, 2026*

## Summary

**Mail Filename Fix does not collect, store, transmit, or share any personal data.**

## How the App Works

Mail Filename Fix (both the macOS host application and the MailKit extension `Filename Fix`) operates **100% locally and offline** on your Mac:

- **No Network Access:** Neither the host application nor the Mail extension requests or holds any network entitlements (`com.apple.security.network.client` is not enabled). The software cannot connect to the internet.
- **No Data Collection or Analytics:** No telemetry, crash analytics, advertising identifiers, or usage statistics are collected or sent to any third party.
- **Local Email Processing Only:** When enabled in Apple Mail, the extension inspects incoming raw email headers and MIME attachment containers in memory strictly on your device to fix malformed filenames, `winmail.dat` (TNEF) attachments, and broken character encodings for local display. Messages on your mail server are never modified.
- **User-Selected Files:** When you manually open or drag-and-drop an `.eml` or `winmail.dat` file into the host app, the file is read only in memory on your Mac and is never uploaded anywhere.
- **Cryptographic Signatures Preserved:** Signed and encrypted messages (`multipart/signed`, `multipart/encrypted`, `application/pkcs7-mime`) are detected and left untouched.

## Contact

If you have any questions about this Privacy Policy, please contact the developer via GitHub Issues:
https://github.com/borzov/MailFilenameFix/issues

---

# Политика конфиденциальности — Mail Filename Fix

*Последнее обновление: 1 декабря 2026 г.*

## Кратко

**Mail Filename Fix не собирает, не хранит, не передаёт и не раскрывает никакие персональные данные.**

## Как работает приложение

Mail Filename Fix (как само приложение macOS, так и расширение MailKit «Filename Fix») работает **на 100% локально и офлайн** на вашем Mac:

- **Без доступа к сети:** ни приложение, ни расширение не имеют сетевых прав (`com.apple.security.network.client` отсутствует) и технически не могут отправлять данные в интернет.
- **Без телеметрии и аналитики:** приложение не использует сторонние SDK, не собирает статистику и не отслеживает действия пользователя.
- **Только локальная обработка:** расширение MailKit исправляет имена вложений, `winmail.dat` и кодировки входящих писем в оперативной памяти на вашем компьютере исключительно для локального отображения. Письма на почтовом сервере не изменяются.
- **Файлы пользователя:** открытые или перетащенные в окно приложения файлы `.eml` и `winmail.dat` обрабатываются только локально и никуда не отправляются.
- **Защита подписей:** письма с цифровой подписью или шифрованием (`multipart/signed`, `multipart/encrypted`, `application/pkcs7-mime`) никогда не изменяются.

## Контакты

По любым вопросам обращайтесь через GitHub Issues:
https://github.com/borzov/MailFilenameFix/issues
