#!/usr/bin/env bash
# Hermes Agent — автоустановка десктопа (macOS / Linux)
#
# Использование:
#   curl -fsSL https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.sh | bash
#
# Переменные:
#   HERMES_CHANNEL=canary|stable   канал сборки (по умолчанию canary)
#   HERMES_MIRROR=<url>            зеркало, если официальный хост отдаёт 403
#   HERMES_FORCE_SOURCE=1          сразу ставить из исходников, без пакета

set -uo pipefail

FEED_BASE="https://hermes-assets.nousresearch.com"
SITE="https://hermes-agent.nousresearch.com"
REPO_RAW="https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main"

CHANNEL="${HERMES_CHANNEL:-canary}"
MIRROR="${HERMES_MIRROR:-}"
FORCE_SOURCE="${HERMES_FORCE_SOURCE:-0}"

# Cloudflare на hermes-assets режет curl по отпечатку TLS.
# Браузерный User-Agent помогает не всегда, но стоит попробовать.
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"

say()  { printf '\033[1m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# ─── 1. Определяем систему ──────────────────────────────────────────────────
detect() {
    case "$(uname -s)" in
        Darwin) OS=macos ;;
        MINGW*|MSYS*|CYGWIN*)
            die "Это Windows. Запусти install.ps1 в PowerShell:
  irm https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.ps1 | iex"
            ;;
        Linux)  OS=linux ;;
        *)      die "Неизвестная система: $(uname -s). Скрипт поддерживает macOS и Linux." ;;
    esac

    ARCH="$(uname -m)"
    case "$ARCH" in
        arm64|aarch64) ARCH=arm64 ;;
        x86_64|amd64)  ARCH=x64 ;;
        *)             die "Неизвестная архитектура: $ARCH" ;;
    esac

    say "Система: $OS / $ARCH"
}

# ─── 2. Проверяем минимальные требования ────────────────────────────────────
check_macos() {
    local ver major
    ver="$(sw_vers -productVersion)"
    major="${ver%%.*}"

    if [ "$ARCH" != "arm64" ]; then
        warn "Intel-мак: готового пакета нет, только сборка из исходников."
        return 1
    fi
    if [ "$major" -lt 13 ]; then
        warn "macOS $ver старше 13 Ventura: пакет не установится, только сборка."
        return 1
    fi
    ok "macOS $ver на Apple Silicon — пакет подходит"
    return 0
}

check_linux() {
    local glibc
    glibc="$(ldd --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+$')"
    if [ -z "$glibc" ]; then
        warn "Не удалось определить версию glibc (musl или минимальный образ)."
        return 1
    fi
    if awk -v v="$glibc" 'BEGIN { exit !(v < 2.35) }'; then
        warn "glibc $glibc < 2.35 (нужны Ubuntu 22.04 / Debian 12 или новее)."
        return 1
    fi
    ok "glibc $glibc — достаточно"
    return 0
}

# ─── 3. Скачивание с обходом блокировки ─────────────────────────────────────
fetch() {   # fetch <url> <outfile>
    local url="$1" out="$2"
    if curl -fsSL -A "$UA" --retry 2 --connect-timeout 20 -o "$out" "$url" 2>/dev/null; then
        return 0
    fi
    warn "curl не смог скачать (вероятно 403 от Cloudflare): $url"
    return 1
}

# ─── 4. macOS: DMG → /Applications ──────────────────────────────────────────
install_macos() {
    local feed="darwin/$CHANNEL/$CHANNEL-mac.yml"
    local yml dmg url sha512 file

    yml="$(mktemp -t hermes-feed)"
    if ! fetch "$FEED_BASE/releases/$feed" "$yml"; then
        warn "Фид недоступен. Пробую зеркало..."
        if [ -n "$MIRROR" ]; then
            url="$MIRROR/HermesBundled-mac-arm64.dmg"
        else
            die "Не удалось получить список сборок. Включи VPN или задай HERMES_MIRROR=<url>."
        fi
    else
        # В фиде две записи: .zip (для автообновления) и .dmg. Берём .dmg.
        url="$(awk '/\.dmg$/ {print $NF; exit}' "$yml")"
        sha512="$(awk '/\.dmg$/ {found=1; next} found && /sha512:/ {print $NF; exit}' "$yml")"
        rm -f "$yml"
        [ -n "$url" ] || die "В фиде не нашлась DMG-сборка."
        url="$FEED_BASE$url"
    fi

    file="$HOME/Downloads/$(basename "${url%%\?*}")"
    say "Качаю DMG (около 0.9 ГБ): $url"
    fetch "$url" "$file" || die "Скачивание не удалось. Включи VPN и запусти скрипт снова."

    if [ -n "${sha512:-}" ]; then
        say "Проверяю sha512"
        local actual
        actual="$(openssl dgst -sha512 -binary "$file" | openssl base64 -A)"
        if [ "$actual" != "$sha512" ]; then
            die "Контрольная сумма не совпала. Файл повреждён или подменён, удаляю: $file"
        fi
        ok "Контрольная сумма верна"
    fi

    say "Монтирую образ"
    local mnt
    mnt="$(hdiutil attach -nobrowse -readonly "$file" | awk -F'\t' 'END {print $NF}')"
    [ -d "$mnt" ] || die "Образ не смонтировался."

    local app
    app="$(find "$mnt" -maxdepth 2 -name '*.app' -print -quit)"
    [ -n "$app" ] || { hdiutil detach "$mnt" >/dev/null; die "В образе нет .app"; }

    say "Копирую в /Applications"
    rm -rf "/Applications/$(basename "$app")"
    cp -R "$app" /Applications/ || { hdiutil detach "$mnt" >/dev/null; die "Нет прав на запись в /Applications"; }

    hdiutil detach "$mnt" >/dev/null
    ok "Установлено: /Applications/$(basename "$app")"

    echo
    say "Запускаю"
    open "/Applications/$(basename "$app")" 2>/dev/null || true
    echo
    echo "Если macOS скажет «разработчик не может быть проверен»:"
    echo "  правый клик по иконке в Applications -> Открыть -> ещё раз Открыть."
    echo
    echo "Дальше в приложении:"
    echo "  Settings -> Providers -> Custom Endpoints"
    echo "    URL:      https://api.refuseless.com/v1"
    echo "    API Mode: Chat Completions"
    echo "    API Key:  abl_..."
    echo "  Settings -> Model -> Main model: deepseek-v4.1-flash-fast, reasoning High"
}

# ─── 5. Linux: пакета нет, собираем из исходников ───────────────────────────
install_linux() {
    warn "Готового AppImage официально не публикуется — ставлю из исходников."
    warn "Это 20-40 минут: клонирование репозитория, Python, Node и сборка Electron."

    local tmp
    tmp="$(mktemp -d -t hermes-src)"
    if ! fetch "$SITE/install.sh" "$tmp/install.sh"; then
        warn "Официальный установщик недоступен, беру копию из зеркала."
        fetch "$REPO_RAW/vendor/install.sh" "$tmp/install.sh" || die "Не удалось получить install.sh."
    fi

    chmod +x "$tmp/install.sh"
    bash "$tmp/install.sh" --include-desktop
    local rc=$?
    rm -rf "$tmp"

    if [ $rc -ne 0 ]; then
        die "Установка завершилась с кодом $rc. Лог: ~/.hermes/logs/install.log"
    fi

    ok "Готово. Запуск: hermes desktop"
    echo
    echo "Настройка провайдера:"
    echo "  hermes config set model.provider custom"
    echo "  hermes config set model.base_url https://api.refuseless.com/v1"
    echo "  hermes config set model.default deepseek-v4.1-flash-fast"
    echo "  hermes config set model.api_key abl_..."
    echo "  hermes config set agent.reasoning_effort high"
}

# ─── main ───────────────────────────────────────────────────────────────────
main() {
    echo
    echo "  Hermes Agent — установка десктопа"
    echo "  канал: $CHANNEL"
    echo
    detect

    if [ "$FORCE_SOURCE" = "1" ]; then
        warn "HERMES_FORCE_SOURCE=1 — иду в обход пакета."
        if [ "$OS" = "linux" ]; then install_linux; else
            die "Для macOS пакет обязателен; сборка из исходников даёт только CLI (hermes desktop)."
        fi
        return
    fi

    if [ "$OS" = "macos" ]; then
        if check_macos; then install_macos; else
            warn "Ставлю CLI из исходников; десктоп появится после hermes desktop."
            local tmp; tmp="$(mktemp -d -t hermes-src)"
            fetch "$SITE/install.sh" "$tmp/install.sh" || fetch "$REPO_RAW/vendor/install.sh" "$tmp/install.sh" \
                || die "Не удалось получить install.sh."
            chmod +x "$tmp/install.sh"
            bash "$tmp/install.sh"
        fi
    else
        if check_linux; then install_linux; else install_linux; fi
    fi
}

main "$@"
