#!/bin/bash
# Installer for Mail Filename Fix.
#
# Downloads the latest signed release from GitHub and installs it into /Applications.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/borzov/MailFilenameFix/master/install.sh | bash
set -euo pipefail

REPO="borzov/MailFilenameFix"
APP_NAME="Mail Filename Fix.app"
DEST="/Applications"

info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mОшибка:\033[0m %s\n' "$*" >&2; exit 1; }

# The whole body lives in main() so that bash parses the entire script before
# executing anything: when run via `curl | bash`, commands that touch stdin
# would otherwise consume the not-yet-parsed rest of the script.
main() {

[[ "$(uname)" == "Darwin" ]] || die "этот скрипт предназначен только для macOS."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

info "Ищу последнюю версию…"
# The releases/latest page redirects to .../tag/vX.Y.Z; unlike the GitHub API
# this is not rate-limited for anonymous clients.
TAG=$(curl -fsSLI -o /dev/null -w '%{url_effective}' \
    "https://github.com/$REPO/releases/latest" | sed 's#.*/tag/##')
[[ "$TAG" =~ ^v[0-9] ]] || die "не удалось найти свежий выпуск на GitHub. Проверьте соединение."
DOWNLOAD_URL="https://github.com/$REPO/releases/download/$TAG/MailFilenameFix-${TAG#v}.zip"

info "Скачиваю: $DOWNLOAD_URL"
curl -fSL --progress-bar -o "$TMP/app.zip" "$DOWNLOAD_URL"
ditto -xk "$TMP/app.zip" "$TMP/unpacked"
# NB: ${VAR} braces are mandatory next to non-ASCII text — /bin/bash 3.2
# swallows multibyte characters into the variable name otherwise.
[[ -d "$TMP/unpacked/$APP_NAME" ]] || die "в архиве не оказалось «${APP_NAME}»."

osascript -e "quit app \"${APP_NAME%.app}\"" >/dev/null 2>&1 || true

info "Устанавливаю в ${DEST}…"
if ! { rm -rf "$DEST/$APP_NAME" && ditto "$TMP/unpacked/$APP_NAME" "$DEST/$APP_NAME"; } 2>/dev/null; then
    info "Нужны права администратора (пароль вашего пользователя macOS)."
    sudo rm -rf "$DEST/$APP_NAME"
    sudo ditto "$TMP/unpacked/$APP_NAME" "$DEST/$APP_NAME"
fi

info "Запускаю приложение, чтобы Почта увидела расширение…"
open "$DEST/$APP_NAME"

cat <<'EOF'

Готово! Осталось два шага:

  1. Откройте Почту: Почта → Настройки → Расширения
     и поставьте галочку напротив «Filename Fix».
  2. Перезапустите Почту.

После этого вложения, winmail.dat и битые кодировки будут исправляться автоматически.
EOF

}

main "$@"
