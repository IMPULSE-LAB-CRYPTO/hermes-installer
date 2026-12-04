# Hermes Agent — установка десктопа

Скрипты, которые определяют систему и ставят [Hermes Agent](https://hermes-agent.nousresearch.com/)
готовым пакетом. Нужны в первую очередь там, где официальный CDN
`hermes-assets.nousresearch.com` отдаёт **403 Forbidden** (Cloudflare WAF).

## Подробные инструкции

- **[Установка на Windows пошагово](docs/install-windows.md)** — Windows 10 и 11,
  проверка доступности адресов, разбор `exit 1`, ложные срабатывания антивирусов,
  настройка провайдера.

## Главный скрипт: `setup-hermes.ps1` (Windows)

Один запуск, три автоматических маршрута:

| Состояние машины | Что делает скрипт |
|---|---|
| CDN доступен напрямую | качает пакет, ставит, открывает Hermes |
| CDN недоступен, но есть локальный прокси Happ | качает через прокси |
| CDN недоступен и прокси нет | ставит Happ с GitHub, ждёт подключения подписки, качает через прокси, ставит Hermes, убирает подписку, спрашивает про удаление Happ |

```powershell
irm https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/setup-hermes.ps1 -OutFile "$env:TEMP\setup-hermes.ps1"
powershell -ExecutionPolicy Bypass -File "$env:TEMP\setup-hermes.ps1" -DryRun
```

`-DryRun` покажет план для этой машины и ничего не изменит. Убрать `-DryRun` —
и скрипт выполнит его.

| Флаг | Что делает |
|---|---|
| `-Channel stable\|canary` | канал сборки, по умолчанию `stable` |
| `-ProxyPort 10809` | нестандартный порт прокси Happ |
| `-WaitMinutes 20` | сколько ждать подключения подписки |
| `-KeepSubscription` | не удалять данные подписки после установки |
| `-RemoveHapp` | удалить Happ без вопроса в конце |
| `-DryRun` | только показать план |

Ручных шагов в маршруте с Happ ровно три: вставить подписку в Happ, нажать
«Подключить», в конце ответить на вопрос про удаление Happ. Учётные данные
подписки скрипт не запрашивает и не хранит — он видит только локальный порт.

### Автоматизация подписки через deep link

Happ регистрирует протокол `happ://` (`HKLM\Software\Classes\happ` ->
`Happ.exe "%1"`) и поддерживает команды:

| Ссылка | Что делает |
|---|---|
| `happ://add/<url>` | добавляет подписку по ссылке |
| `happ://connect` | подключается к выбранному серверу |
| `happ://disconnect` | отключается, убирая TUN-маршруты |
| `happ://toggle` | переключает состояние |
| `happ://open` | открывает окно приложения |

Поэтому подписку можно передать скрипту и не кликать в GUI:

```powershell
powershell -ExecutionPolicy Bypass -File setup-hermes.ps1 -SubscriptionUrl "https://<подписка>"
```

Скрипт выполнит `happ://add/`, затем `happ://connect`, дождётся порта и продолжит.
Перед уборкой отправит `happ://disconnect`, чтобы Happ сам снял маршруты.

**Ссылка на подписку - это учётные данные.** Не коммить её в репозиторий,
не вставлять в чаты и скриншоты: по ней можно расходовать твой трафик.
Передавай её только параметром в локальном запуске.

### Почему Happ ставится сам

У Happ есть официальные релизы на GitHub
([Happ-proxy/happ-desktop](https://github.com/Happ-proxy/happ-desktop/releases)),
а GitHub не блокируется. Скрипт берёт `setup-Happ.x64.exe` из последнего релиза
и ставит тихо: `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CURRENTUSER /NOICONS`
— без UAC и без ярлыков. Если тихая установка почему-то не сработает, скрипт
запускает обычный установщик и ждёт, пока мастер пройдут руками.

## Остальные скрипты

### `install.ps1` / `install.sh` — без VPN вообще

Ставят Hermes из исходников: всё тянется с `github.com`, CDN не нужен совсем.
Плата — 20-40 минут сборки вместо 5 минут установки.

```powershell
irm https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.ps1 | iex
```

```bash
curl -fsSL https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.sh | bash
```

### `happ-fetch.ps1` / `happ-fetch.sh` — только скачать через прокси

Если Happ уже настроен и подключён, эти скрипты качают пакет через его локальный
порт, ставят и убирают подписку по флагу `-Cleanup`. Полезно, когда Hermes уже
стоит, а нужно обновить пакет.

## Ограничения по платформам

| Система | Пакет | Примечание |
|---|---|---|
| Windows 11 22H2+ (build 22621+) | MSIX, ~4 ГБ | x64 и ARM64 |
| Windows 10 / 11 до 22H2 | нет | только исходники, `-IncludeDesktop` |
| macOS 13+ на Apple Silicon | DMG, ~0.9 ГБ | Intel-маки не поддерживаются пакетом |
| Linux x86_64 / arm64 | нет | сборка из исходников |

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
