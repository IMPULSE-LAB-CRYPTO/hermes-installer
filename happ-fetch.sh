#!/usr/bin/env bash
# Скачивание и установка Hermes Agent через локальный прокси Happ (macOS / Linux).
#
# Скрипт не требует и не хранит учётных данных подписки. Он ожидает, что Happ
# уже подключён и слушает локальный порт (HTTP 10809, SOCKS5 10808).
#
# Использование:
#   bash happ-fetch.sh                    # ставит DMG в /Applications (macOS)
#   bash happ-fetch.sh --cleanup          # после установки убрать подписку
#   bash happ-fetch.sh -f Hermes.dmg      # поставить уже скачанный файл
#   bash happ-fetch.sh --port 10809 --channel canary

set -uo pipefail

FEED_BASE="https://hermes-assets.nousresearch.com"
CHANNEL="${HERMES_CHANNEL:-stable}"
PROXY_PORT="${HERMES_PROXY_PORT:-}"
LOCAL_FILE=""
DO_CLEANUP=0

while [ $# -gt 0 ]; do
    case "$1" in
        --channel) CHANNEL="$2"; shift 2 ;;
        --port)    PROXY_PORT="$2"; shift 2 ;;
        -f|--file) LOCAL_FILE="$2"; shift 2 ;;
        --cleanup) DO_CLEANUP=1; shift ;;
        -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
        *) echo "Неизвестный аргумент: $1" >&2; exit 1 ;;
    esac
done

say()  { printf '\033[1m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
    Darwin) OS=macos ;;
    Linux)  OS=linux ;;
    MINGW*|MSYS*|CYGWIN*) die "Это Windows. Запусти happ-fetch.ps1 в PowerShell." ;;
    *) die "Неизвестная система: $(uname -s)" ;;
esac

# ─── 1. Ищем локальный прокси ───────────────────────────────────────────────
find_proxy() {
    if [ -n "$PROXY_PORT" ]; then
        if curl -s -x "http://127.0.0.1:$PROXY_PORT" --max-time 5 -o /dev/null \
             "http://127.0.0.1:$PROXY_PORT" 2>/dev/null || \
           nc -z 127.0.0.1 "$PROXY_PORT" 2>/dev/null; then
            echo "$PROXY_PORT"
            return 0
        fi
        die "Порт $PROXY_PORT не отвечает. Happ подключён?"
    fi

    for p in 10809 10808; do
        if nc -z 127.0.0.1 "$p" 2>/dev/null; then
            ok "Найден локальный прокси: 127.0.0.1:$p" >&2
            echo "$p"
            return 0
        fi
    done

    cat >&2 <<'EOF'

[!] Локальный прокси не найден на портах 10809 / 10808.

  Что сделать:
    1. Открыть Happ, вставить подписку, нажать «Подключить».
    2. Дождаться статуса «Connected».
    3. Запустить этот скрипт снова.

  Если Happ слушает нестандартный порт:  --port <номер>
  Посмотреть занятые порты:              lsof -nP -iTCP -sTCP:LISTEN | grep 127.0.0.1

EOF
    exit 1
}

PORT="$(find_proxy)"
PROXY="http://127.0.0.1:$PORT"
say "Прокси: $PROXY"

# ─── 2. Установка уже скачанного файла ──────────────────────────────────────
install_dmg() {   # install_dmg <путь к dmg>
    local dmg="$1" mnt app
    [ -f "$dmg" ] || die "Файл не найден: $dmg"

    say "Монтирую $(basename "$dmg")"
    mnt="$(hdiutil attach -nobrowse -readonly "$dmg" | awk -F'\t' 'END {print $NF}')"
    [ -d "$mnt" ] || die "Образ не смонтировался"

    app="$(find "$mnt" -maxdepth 2 -name '*.app' -print -quit)"
    if [ -z "$app" ]; then
        hdiutil detach "$mnt" >/dev/null 2>&1
        die "В образе нет .app"
    fi

    say "Копирую в /Applications"
    rm -rf "/Applications/$(basename "$app")"
    if ! cp -R "$app" /Applications/; then
        hdiutil detach "$mnt" >/dev/null 2>&1
        die "Нет прав на запись в /Applications"
    fi
    hdiutil detach "$mnt" >/dev/null 2>&1
    ok "Установлено: /Applications/$(basename "$app")"

    open "/Applications/$(basename "$app")" 2>/dev/null || true
    echo
    echo "Если macOS скажет «разработчик не может быть проверен»:"
    echo "  правый клик по иконке -> Открыть -> ещё раз Открыть."
}

if [ -n "$LOCAL_FILE" ]; then
    [ "$OS" = macos ] || die "-f работает только на macOS"
    install_dmg "$LOCAL_FILE"
    [ "$DO_CLEANUP" = 1 ] && cleanup
    exit 0
fi

# ─── 3. Фиды ────────────────────────────────────────────────────────────────
TMP="$(mktemp -d -t hermes-fetch)"
trap 'rm -rf "$TMP"' EXIT

curl_feed() {   # curl_feed <url> <out>
    curl -sSL --fail --retry 3 --retry-delay 2 --connect-timeout 20 \
         -x "$PROXY" -o "$2" "$1"
}

if [ "$OS" = macos ]; then
    FEED_URL="$FEED_BASE/releases/darwin/$CHANNEL/$CHANNEL-mac.yml"
else
    die "На Linux готового пакета нет. Используй install.sh (сборка из исходников)."
fi

say "Читаю фид: $FEED_URL"
curl_feed "$FEED_URL" "$TMP/feed" || die "Фид недоступен через прокси $PROXY"
ok "Фид получен"

DMG_URL="$(awk '/\.dmg$/ {print $NF; exit}' "$TMP/feed")"
SHA512="$(awk '/\.dmg$/ {found=1; next} found && /sha512:/ {print $NF; exit}' "$TMP/feed")"
[ -n "$DMG_URL" ] || die "В фиде не нашлась DMG-сборка"

FILE_NAME="$(basename "$DMG_URL")"
OUT="$HOME/Downloads/$FILE_NAME"
mkdir -p "$HOME/Downloads"

say "Качаю $FILE_NAME через прокси (с докачкой)"
echo "    Прервёшь - запусти снова, продолжит с того же места."

curl -L --fail --retry 5 --retry-delay 3 --connect-timeout 25 \
     -x "$PROXY" -C - --progress-bar -o "$OUT" "$FEED_BASE$DMG_URL"
rc=$?
[ $rc -eq 0 ] || die "Загрузка прервалась (код $rc). Файл не удалён, запусти снова для докачки."

ok "Скачано: $(du -h "$OUT" | cut -f1)"

# ─── 4. Проверка подписи файла ──────────────────────────────────────────────
if [ -n "$SHA512" ]; then
    say "Сверяю SHA-512 с фидом"
    ACTUAL="$(openssl dgst -sha512 -binary "$OUT" | openssl base64 -A)"
    if [ "$ACTUAL" != "$SHA512" ]; then
        die "SHA-512 не совпал.
  ожидалось: $SHA512
  получено:  $ACTUAL
Файл повреждён или подменён: $OUT"
    fi
    ok "Контрольная сумма верна"
fi

# ─── 5. Установка ───────────────────────────────────────────────────────────
install_dmg "$OUT"

# ─── 6. Уборка ──────────────────────────────────────────────────────────────
cleanup() {
    say "Убираю данные подписки Happ"

    for name in Happ happd xray sing-box; do
        if pgrep -x "$name" >/dev/null 2>&1; then
            echo "    останавливаю $name"
            pkill -x "$name" 2>/dev/null
        fi
    done
    sleep 2

    local removed=0 dir f
    for dir in "$HOME/Library/Application Support/Happ" \
               "$HOME/Library/Containers/com.flyfrogllc.happ/Data/Library/Application Support/Happ" \
               "$HOME/.local/share/Happ"; do
        [ -d "$dir" ] || continue
        echo "    каталог: $dir"
        for f in subs.db subs.db-wal subs.db-shm config.json \
                 premium-fallback.bin premium-fallback.ts dnstt-probe.json dnstt-stats.json; do
            if [ -e "$dir/$f" ]; then
                rm -f "$dir/$f" && removed=$((removed + 1))
                echo "      удалено: $f"
            fi
        done
    done
    ok "Удалено файлов: $removed"

    sleep 2
    if nc -z 127.0.0.1 "$PORT" 2>/dev/null; then
        warn "Порт $PORT всё ещё слушается - проверь, не остался ли процесс Happ"
    else
        ok "Порт $PORT закрыт - прокси не работает, сеть в обычном режиме"
    fi

    echo
    echo "  Проверь внешний IP (должен быть твой обычный):"
    echo "    curl -s https://api.ipify.org; echo"
}

[ "$DO_CLEANUP" = 1 ] && cleanup

echo
echo "  Дальше в приложении:"
echo "    Settings -> Providers -> Custom Endpoints"
echo "      Endpoint URL: https://api.refuseless.com/v1"
echo "      API Mode:     Chat Completions"
echo "      API Key:      abl_..."
echo "    Settings -> Model -> Main model: deepseek-v4.1-flash-fast, reasoning High"
echo
