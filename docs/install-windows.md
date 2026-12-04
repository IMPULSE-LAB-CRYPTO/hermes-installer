# Установка Hermes Agent на Windows: пошагово

Две ситуации, которые встречаются чаще всего:

- **Windows 10** - готового пакета нет, только сборка из исходников.
- **Windows 11 22H2+** - есть готовый MSIX-пакет на 4 ГБ, ставится за 5-10 минут.

Ниже оба сценария целиком, с проверками на каждом шаге.

---

## Что нужно знать заранее

### Доступность адресов

Cloudflare на стороне Nous Research блокирует часть адресов в некоторых сетях.
Проверить свою сеть (PowerShell, без VPN):

```powershell
$urls = @(
  'https://github.com',
  'https://api.github.com',
  'https://hermes-agent.nousresearch.com/install.ps1',
  'https://hermes-assets.nousresearch.com/releases/win32/stable/stable.appinstaller'
)
foreach ($u in $urls) {
  try { $c = (Invoke-WebRequest $u -UseBasicParsing -Method Head -TimeoutSec 15).StatusCode }
  catch { $c = $_.Exception.Response.StatusCode.value__ }
  '{0,-4} {1}' -f $c, $u
}
```

| Адрес | Что это | Блокируется? |
|---|---|---|
| `github.com` | исходники, uv, PortableGit, Node | нет |
| `api.github.com` | список релизов | нет |
| `raw.githubusercontent.com` | скрипты из этого репозитория | нет |
| `hermes-agent.nousresearch.com` | официальный установщик | **часто да** |
| `hermes-assets.nousresearch.com` | готовые пакеты (4 ГБ) | **часто да** |

Важное следствие: **установка из исходников не требует VPN**, потому что тянет всё
с GitHub. VPN нужен только для готового MSIX-пакета.

### Как отличить 403 от 404

| Код | Что значит |
|---|---|
| **403 Forbidden** | Cloudflare отбросил запрос, до сервера он не дошёл. Нужен VPN |
| **404 Not Found** | Запрос дошёл, но файла нет. `hermes-assets.nousresearch.com/` без пути всегда 404 - это нормально |

Если в браузере на корне домена видно `404` - значит VPN **работает**, и это не ошибка.

### Требования

| Параметр | Минимум |
|---|---|
| Windows | 10 (19045) для исходников; 11 22H2 (22621) для MSIX |
| Свободно на диске | 3 ГБ для исходников, 10 ГБ для MSIX |
| Права | обычный пользователь, UAC не нужен |
| Время | 20-40 мин исходники, 5-10 мин MSIX |

Проверить сборку Windows:

```powershell
[Environment]::OSVersion.Version.Build
```

---

## Сценарий 1: Windows 10 (или Windows 11 до 22H2)

Готового пакета нет: манифест MSIX требует сборку 22621. Ставим из исходников.

### Шаг 1. Скачать установщик

Официальный адрес часто заблокирован, поэтому берём побайтную копию из этого
репозитория (`vendor/install.ps1`, MIT, Nous Research):

```powershell
Invoke-WebRequest 'https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/vendor/install.ps1' -OutFile "$env:TEMP\install.ps1"
```

### Шаг 2. Проверить, что скачалось

```powershell
(Get-Item "$env:TEMP\install.ps1").Length
```

Ожидается **94623** байта. Другое число - скачался HTML с ошибкой, повтори шаг 1.

### Шаг 3. Запустить установку

```powershell
powershell -ExecutionPolicy Bypass -File "$env:TEMP\install.ps1" -IncludeDesktop
```

`-IncludeDesktop` обязателен: без него поставится только CLI, и десктоп придётся
дособирать отдельной командой.

### Шаг 4. Смотреть прогресс

Во втором окне PowerShell:

```powershell
Get-Content "$env:LOCALAPPDATA\hermes\logs\install.log" -Wait -Tail 20
```

Этапы:

| Этап | Время |
|---|---|
| installing git | 1-2 мин |
| Hermes Agent cloned | 2-5 мин |
| downloading uv | < 1 мин |
| dependencies installed | 3-8 мин |
| config prepared | < 1 мин |
| Building the hermes command and apps | 10-25 мин |
| Install complete | - |

### Шаг 5. Проверить результат

```powershell
hermes --version
```

Если команда не найдена - PATH не подхватился в этом окне. Закрой и открой
PowerShell заново, либо запусти напрямую:

```powershell
& "$env:LOCALAPPDATA\hermes\bin\hermes.exe" --version
```

### Шаг 6. Запустить десктоп

```powershell
hermes desktop
```

Или найди Hermes в меню Пуск.

---

## Сценарий 2: Windows 11 22H2+ без VPN

Готовый пакет на 4 ГБ лежит за блокировкой. Есть два пути: временный VPN или
исходники.

### Путь А: исходники (без VPN, 20-40 минут)

Ровно то же, что Сценарий 1. Разницы нет: MSIX требует сборку 22621, но и на
Windows 11 исходники работают.

```powershell
Invoke-WebRequest 'https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/vendor/install.ps1' -OutFile "$env:TEMP\install.ps1"
```

```powershell
powershell -ExecutionPolicy Bypass -File "$env:TEMP\install.ps1" -IncludeDesktop
```

### Путь Б: готовый пакет через временный VPN (5-10 минут)

Нужен любой VPN. Скрипт `setup-hermes.ps1` поставит Happ, добавит подписку,
скачает пакет, поставит Hermes и уберёт за собой.

**Шаг 1.** Скачать скрипт (GitHub, без VPN):

```powershell
Invoke-WebRequest 'https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/setup-hermes.ps1' -OutFile "$env:TEMP\sh.ps1"
```

**Шаг 2.** Холостой прогон - покажет, что определилось, и ничего не изменит:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:TEMP\sh.ps1" -DryRun
```

Ожидаемый вывод в заблокированной сети:

```
[!] CDN напрямую недоступен (403 от Cloudflare)
[!] Локального прокси нет - потребуется поставить Happ
==> DryRun: план для этой машины
    маршрут:   поставить Happ (скачать с GitHub и поставить)
    подписка:  передана, добавлю через happ://add/ и включу happ://connect
```

**Шаг 3.** Запустить с подпиской:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:TEMP\sh.ps1" -SubscriptionUrl "https://<твоя подписка>"
```

Скрипт выполнит:

1. Скачает `setup-Happ.x64.exe` из официального релиза Happ на GitHub.
2. Поставит тихо: `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CURRENTUSER /NOICONS`.
3. Запустит Happ.
4. Отправит `happ://add/<подписка>` - подписка добавлена.
5. Отправит `happ://connect` - подключение.
6. Дождётся локального порта 10809 (до 20 минут).
7. Скачает 4 ГБ через прокси, с докачкой.
8. Поставит MSIX и запустит Hermes.
9. Отправит `happ://disconnect` - Happ сам снимет маршруты.
10. Удалит `subs.db` и `config.json`.
11. Спросит про удаление Happ.

**Шаг 4.** Ответить на вопрос про удаление Happ (`y` / `N`).

### Про подписку

- Ссылка на подписку - это **учётные данные**. Не коммить в репозиторий, не
  вставлять в чаты и скриншоты: по ней расходуется твой трафик.
- Большинство подписок ограничены по числу устройств. Если она уже активна на
  другой машине, вторая может не подключиться.
- Если подписка светилась где-то в переписке - перевыпусти её в боте.

---

## Установка зависла на «Preparing Node dependencies…»

Этот шаг запускает `scripts/build/node-deps.mjs` → `pnpm install` для трёх
workspace'ей (`ui-tui`, `web`, `apps/desktop`) плюс скачивание бинарника Electron
44.10.2 (~110 МБ с GitHub). Вывод pnpm в неинтерактивную консоль почти не идёт,
поэтому «тишина» - норма, а не признак смерти.

Сколько это занимает: 5-15 минут на быстром канале, до 40 минут при медленном
интернете или активном антивирусе.

### Проверить, что процесс жив

```powershell
Get-Process node, pnpm -ErrorAction SilentlyContinue |
  Select-Object ProcessName, Id, @{n='CPU_s';e={[math]::Round($_.CPU,1)}}, @{n='RAM_MB';e={[math]::Round($_.WorkingSet64/1MB)}}
```

Если `node`/`pnpm` в списке и `CPU_s` растёт между двумя запусками команды -
установка работает.

### Проверить, растёт ли pnpm-store

```powershell
$store = "$env:LOCALAPPDATA\pnpm\store"
while ($true) {
  if (Test-Path $store) {
    $mb = [math]::Round((Get-ChildItem $store -Recurse -File -ErrorAction SilentlyContinue |
          Measure-Object Length -Sum).Sum / 1MB)
    "{0}  {1} МБ" -f (Get-Date -Format HH:mm:ss), $mb
  } else { "store ещё не создан" }
  Start-Sleep -Seconds 15
}
```

Число растёт - пакеты качаются. Стоит на месте больше 3 минут - сеть или
антивирус.

### Посмотреть лог

```powershell
Get-Content "$env:LOCALAPPDATA\hermes\logs\install.log" -Tail 40 -Wait
```

### Что чаще всего тормозит

| Причина | Признак | Решение |
|---|---|---|
| Антивирус сканирует каждый распакованный файл | CPU у `MsMpEng.exe` или 360 высокий, store почти не растёт | исключение на `%LOCALAPPDATA%\hermes` и `%LOCALAPPDATA%\pnpm` |
| Медленный канал | store растёт, но медленно | подождать или сменить сеть |
| Блокировка `registry.npmjs.org` | store не растёт, в логе `ETIMEDOUT`/`ECONNRESET` | VPN или зеркало npm |
| Мало места на диске | в логе `ENOSPC` | освободить 3-5 ГБ |

Проверить доступность npm-реестра и GitHub-релизов:

```powershell
foreach ($u in 'https://registry.npmjs.org/react',
               'https://github.com/electron/electron/releases/latest') {
  try { $c = (Invoke-WebRequest $u -UseBasicParsing -TimeoutSec 15).StatusCode } catch { $c = 'ERR' }
  '{0,-5} {1}' -f $c, $u
}
```

### Прервать и продолжить

Прерывать безопасно: `Ctrl+C`. Повторный запуск установщика переиспользует
скачанное (флаг `--reuse` в `node-deps.mjs`), а не начинает заново.

---

## Скрипт говорит «CDN доступен», но скачивание падает с 403

Это была ошибка в версии `setup-hermes.ps1` до 5 декабря 2026, уже исправлена.
Причина поучительная: **`curl` без `--fail` возвращает код выхода 0 даже на
HTTP 403** - для curl ошибкой считается только сбой транспорта, а не HTTP-статус.

Проверить самому:

```powershell
$u = 'https://hermes-assets.nousresearch.com/releases/win32/stable/stable.appinstaller'
& "$env:SystemRoot\System32\curl.exe" -sI -m 15 $u > $null 2>&1
"без --fail: $LASTEXITCODE"     # 0, хотя ответ 403
& "$env:SystemRoot\System32\curl.exe" -sI --fail -m 15 $u > $null 2>&1
"с --fail:   $LASTEXITCODE"     # 22
```

Правильная проверка - смотреть код ответа, а не код выхода:

```powershell
$code = & "$env:SystemRoot\System32\curl.exe" -s -o NUL -m 15 -w '%{http_code}' $u
"HTTP: $code"                   # 403
```

Если видишь «CDN доступен» и следом 403 - обнови скрипт:

```powershell
Invoke-WebRequest 'https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/setup-hermes.ps1' -OutFile "$env:TEMP\sh.ps1"
```

Или просто не пользуйся `setup-hermes.ps1` в заблокированной сети: ставь из
исходников (`install.ps1 -IncludeDesktop`), там CDN не нужен вообще.

---

## Что делать, если установка вернула exit 1

Частая картина:

```
✓ Install complete! [detached @ a6d60eda2a]
  ⚠ Windows cua-driver refresh deferred (autostart registration requires UAC).
[X] app products or command publication failed (exit 1)
```

**Это не провал установки.** Код в `source_completion.py` возвращает 1, когда
финальная проверка не подтвердила успех, хотя все шаги уже выполнены:
лаунчеры опубликованы, продукты собраны, обслуживание прошло.

Порядок проверки:

**1. Работает ли CLI:**

```powershell
hermes --version
```

Отвечает версией - установка состоялась.

**2. Что именно осталось невыполненным** - в отчёте установки:

```powershell
Get-Content "$env:LOCALAPPDATA\hermes\logs\update_receipts\latest.json" -Raw
```

Ищи поля `followups` и `user_actions`: там по шагам написано, что не закрылось.

**3. Полный лог:**

```powershell
Get-Content "$env:LOCALAPPDATA\hermes\logs\install.log" -Tail 60
```

**4. Достроить недостающее** - повторить финальный этап без полной переустановки:

```powershell
& "$env:LOCALAPPDATA\hermes\bin\hermes.exe" desktop
```

Либо перезапустить установщик: он не перекачивает уже готовое, а доделывает
недостающее.

### Про cua-driver

Строка `cua-driver refresh deferred (autostart registration requires UAC)` -
ожидаемое поведение при установке без прав администратора. Драйвер для
управления рабочим столом регистрирует автозапуск через UAC, поэтому установщик
откладывает это. Догрузить вручную в интерактивном терминале:

```powershell
hermes computer-use install --upgrade
```

На работу агента это не влияет: без cua-driver недоступна только функция
управления мышью и клавиатурой.

---

## Антивирус мешает установке

При установке появляется окно вроде **360 Total Security**:

> `python.exe` в `...\hermes\tools\...` пытается обойти защиту

Это **ложное срабатывание**. Причина: установщик распаковывает портативный
Python (`python-build-standalone` от Astral) в `%LOCALAPPDATA%\hermes\tools\`.
Эта сборка **не подписана** сертификатом, а эвристики антивирусов трактуют
неподписанный интерпретатор, запускающий подпроцессы из `AppData`, как
подозрительный.

Проверить, что файл действительно тот:

```powershell
$p = "$env:LOCALAPPDATA\hermes\tools\python-3.14.9+20261021-win32-x64\python.exe"
(Get-Item $p).VersionInfo | Select-Object CompanyName, FileVersion
& $p -c "print('ok')"
```

Ожидается `Python Software Foundation`, `3.14.9`, `ok`.

Что делать: **Разрешить**. Если нажать «Блокировать», установка встанет на шаге
`dependencies installed`.

Чтобы окно не повторялось, добавь исключение на папку:

```
%LOCALAPPDATA%\hermes
```

Отключать антивирус целиком не нужно.

---

## Проверка после установки

```powershell
hermes doctor
```

Покажет провайдера, модель, ключ, состояние gateway.

```powershell
hermes --version
```

Ожидается `v0.23.6` или новее.

---

## Настройка провайдера

После первого запуска в приложении:

**Settings → Providers → Custom Endpoints**

| Поле | Значение |
|---|---|
| Endpoint URL | `https://api.refuseless.com/v1` |
| API Mode | `Chat Completions` |
| API Key | `abl_...` |

Нажать **Test**, затем **Save**.

**Settings → Model → Main model**: выбрать провайдера и модель
`deepseek-v4.1-flash-fast`, нажать **Apply**. Reasoning - **High**.

Почему не «Среднее» / «Ультра»: провайдер принимает только
`off / low / high / max`. На `medium`, `xhigh` и `ultra` он отвечает
`400 reasoning_effort must be one of off (or none), low, high, or max`,
Hermes молча выбрасывает reasoning и повторяет запрос - ответ приходит, но
без размышлений и с лишним запросом на каждый ход.

---

## Удаление

```powershell
hermes uninstall
```

Или вручную: Параметры → Приложения → Hermes, затем удалить
`%LOCALAPPDATA%\hermes`.

Профили и история чатов лежат там же, поэтому удаление каталога стирает и их.
Если нужно сохранить - сделай копию перед удалением.
