# Hermes Agent — установка десктопа

Скрипты, которые определяют систему и ставят [Hermes Agent](https://hermes-agent.nousresearch.com/)
готовым пакетом. Нужны в первую очередь там, где официальный CDN
`hermes-assets.nousresearch.com` отдаёт **403 Forbidden** (Cloudflare WAF):
всё остальное скрипты тянут с `github.com`, а он не блокируется.

## Быстрый запуск

### Windows 11 (сборка 22621 и новее)

В PowerShell:

```powershell
irm https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.ps1 | iex
```

### macOS (Apple Silicon, Ventura 13 и новее)

В Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.sh | bash
```

### Linux

```bash
curl -fsSL https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.sh | bash
```

Готового AppImage официально не публикуется, поэтому на Linux скрипт ставит
из исходников со сборкой Electron (`install.sh --include-desktop`), это 20-40 минут.

## Что делает скрипт

1. Определяет ОС и архитектуру.
2. Проверяет минимальную версию: Windows 11 build 22621+, macOS 13+, glibc 2.35+.
3. Скачивает нужный артефакт, обходя блокировку (несколько сетевых стеков, браузерный User-Agent).
4. Проверяет контрольную сумму (`sha512` из официального фида обновлений).
5. Ставит: Windows — `Add-AppxPackage`, macOS — DMG в `/Applications`, Linux — сборка из исходников.
6. Печатает, как настроить провайдера.

Скрипты **не скачивают** ничего из сторонних источников: только официальный CDN
Nous Research и `github.com`.

## Параметры

### Windows (`install.ps1`)

| Параметр | Что делает |
|---|---|
| `-Channel stable\|canary` | канал сборки, по умолчанию `stable` |
| `-Mirror <url>` | база зеркала вместо официального CDN |
| `-DryRun` | только показать, что определилось, ничего не ставить |

```powershell
irm https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.ps1 -OutFile "$env:TEMP\h.ps1"
powershell -ExecutionPolicy Bypass -File "$env:TEMP\h.ps1" -Channel canary -DryRun
```

### macOS / Linux (`install.sh`)

Переменные окружения:

| Переменная | Что делает |
|---|---|
| `HERMES_CHANNEL=canary\|stable` | канал, по умолчанию `canary` |
| `HERMES_MIRROR=<url>` | база зеркала |
| `HERMES_FORCE_SOURCE=1` | сразу из исходников, без пакета |

```bash
HERMES_CHANNEL=stable bash install.sh
```

## Ограничения по платформам

| Система | Пакет | Примечание |
|---|---|---|
| Windows 11 22H2+ (build 22621+) | MSIX, ~4 ГБ | x64 и ARM64 |
| Windows 10 / 11 до 22H2 | нет | только исходники, `-IncludeDesktop` |
| macOS 13+ на Apple Silicon | DMG, ~0.9 ГБ | Intel-маки не поддерживаются пакетом |
| Linux x86_64 / arm64 | нет | сборка из исходников |

## Если 403 всё равно

Блокировка Cloudflare смотрит на сеть и отпечаток клиента. Если оба сетевых стека
и браузер упираются в 403 — есть три пути.

### Путь 1: через локальный прокси Happ (без изменения настроек сети)

Если на машине стоит [Happ](https://happ.su) (Proxy Utility) и подписка уже
подключена, он поднимает локальные порты `10808` (SOCKS5) и `10809` (HTTP).
Скрипт качает через них — система и маршруты не меняются, откатывать нечего.

```powershell
# Windows
.\happ-fetch.ps1 -Channel stable
```

```bash
# macOS
bash happ-fetch.sh --channel canary
```

Порядок работы:

1. Открыть Happ, вставить подписку, нажать «Подключить», дождаться «Connected».
2. Запустить скрипт — он сам найдёт порт, скачает пакет с докачкой, сверит
   SHA-512 с официальным фидом и поставит.
3. Убрать подписку после работы:

```powershell
.\happ-fetch.ps1 -Cleanup        # Windows: остановит Happ, удалит subs.db
```
```bash
bash happ-fetch.sh --cleanup     # macOS: то же самое
```

Скрипт **не спрашивает и не хранит** данные подписки: он видит только локальный
порт. Учётные данные остаются в GUI Happ.

Флаги `happ-fetch.ps1`:

| Флаг | Что делает |
|---|---|
| `-Target windows\|macos` | что качать (по умолчанию windows) |
| `-Channel stable\|canary` | канал сборки |
| `-ProxyPort 10809` | нестандартный порт прокси |
| `-DryRun` | показать план, ничего не качать |
| `-Cleanup` | после установки убрать данные подписки |

### Путь 2: скачать вручную с VPN

1. Включи VPN, скачай пакет браузером.
2. Поставь: Windows — двойной клик по `.appinstaller`; macOS — открыть DMG,
   перетащить `Hermes Agent.app` в Applications.
3. Выключи VPN. Обновления дальше идут сами.

### Путь 3: сборка из исходников

Никакого CDN не требует вообще: `install.ps1 -IncludeDesktop` или
`install.sh --include-desktop` качают всё с `github.com`. Плата — 20-40 минут
сборки вместо 5 минут установки.


## После установки

Провайдер настраивается в самом приложении:

**Settings → Providers → Custom Endpoints**

- Endpoint URL: `https://api.refuseless.com/v1`
- API Mode: `Chat Completions`
- API Key: `abl_...`

**Settings → Model → Main model**: провайдер и модель `deepseek-v4.1-flash-fast`,
reasoning **High**. Значения `medium` / `xhigh` / `ultra` провайдер отвергает
с 400 `reasoning_effort must be one of off, low, high, max`.

## Лицензия

Скрипты в этом репозитории распространяются под MIT.

Копии официальных установщиков в `vendor/` — собственность Nous Research,
распространяются под MIT (`vendor/LICENSE-hermes-agent`). Здесь они лежат как
резервный источник на случай, когда основной сайт недоступен. Официальный
репозиторий: https://github.com/NousResearch/hermes-agent

Это не форк и не модификация: файлы в `vendor/` побайтно совпадают с
`scripts/install.ps1` и `scripts/install.sh` из апстрима.
