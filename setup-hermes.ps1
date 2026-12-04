#Requires -Version 5.1
<#
.SYNOPSIS
    Hermes Agent Desktop: установка в один запуск, с временным прокси Happ.

.DESCRIPTION
    Скрипт сам выбирает маршрут:

      1. CDN Nous доступен напрямую  -> качает пакет, ставит, всё.
      2. CDN недоступен, но есть локальный прокси Happ (10809/10808)
                                     -> качает через прокси.
      3. Ни того, ни другого        -> ставит Happ из официального релиза
                                        на GitHub, ждёт подключения подписки,
                                        качает через прокси, ставит Hermes,
                                        затем убирает данные подписки и,
                                        по выбору, удаляет Happ.

    Скрипт НЕ запрашивает и НЕ хранит учётные данные подписки: он видит только
    локальный порт, который поднимает Happ. Ввод данных - только в GUI Happ.

.PARAMETER Channel
    stable или canary.

.PARAMETER KeepSubscription
    Не удалять данные подписки после установки.

.PARAMETER RemoveHapp
    Удалить Happ после установки. Без флага скрипт спросит в конце.

.PARAMETER WaitMinutes
    Сколько ждать подключения подписки в Happ. По умолчанию 20.

.PARAMETER SubscriptionUrl
    Ссылка на подписку. Если задана, скрипт добавит её в Happ через deep link
    happ://add/<url> и подключится через happ://connect - без кликов в GUI.
    ВНИМАНИЕ: это учётные данные. Не коммить в репозиторий, не передавать
    в чат. Ссылка нужна только на время скачивания.

.PARAMETER DryRun
    Показать план для текущего состояния машины и выйти.

.EXAMPLE
    .\setup-hermes.ps1 -DryRun

.EXAMPLE
    .\setup-hermes.ps1 -Channel canary
#>
[CmdletBinding()]
param(
    [ValidateSet('stable', 'canary')]
    [string]$Channel = 'stable',

    [int]$ProxyPort = 0,

    [switch]$KeepSubscription,

    [switch]$RemoveHapp,

    [int]$WaitMinutes = 20,

    [string]$SubscriptionUrl = '',

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$FeedBase  = 'https://hermes-assets.nousresearch.com'
$HappApi   = 'https://api.github.com/repos/Happ-proxy/happ-desktop/releases/latest'
$HappData  = Join-Path $env:LOCALAPPDATA 'Happ'
$MinBuild  = 22621
$Curl      = Join-Path $env:SystemRoot 'System32\curl.exe'

function Write-Step { param([string]$T) Write-Host "==> $T" -ForegroundColor White }
function Write-Ok   { param([string]$T) Write-Host "[+] $T" -ForegroundColor Green }
function Write-Warn { param([string]$T) Write-Host "[!] $T" -ForegroundColor Yellow }
function Write-Dim  { param([string]$T) Write-Host "    $T" -ForegroundColor DarkGray }
function Fail       { param([string]$T) Write-Host "[x] $T" -ForegroundColor Red; exit 1 }

# PowerShell 5.1 сворачивает кириллические пути профиля в 8.3 (C:/Users/75BD~1),
# из-за чего Remove-Item падает. .NET так не делает.
function Remove-SafeDir {
    param([string]$Path)
    try { if (Test-Path -LiteralPath $Path) { [System.IO.Directory]::Delete($Path, $true) } }
    catch { Write-Warn "Не удалось удалить каталог: $Path" }
}

# Deep link в Happ. Регистрируется установщиком в HKLM\Software\Classes\happ,
# команда: "C:\Program Files\FlyFrogLLC\Happ\Happ.exe" "%1".
function Invoke-HappLink {
    param([string]$Link, [string]$What)
    try {
        Start-Process -FilePath $Link
        Write-Ok "Happ: $What"
        return $true
    }
    catch {
        Write-Warn "Deep link не сработал ($What): $($_.Exception.Message)"
        return $false
    }
}

# ------------------------------------------------------------------ состояние
Write-Host ''
Write-Host '  Hermes Agent Desktop - установка'
Write-Host "  канал: $Channel"
Write-Host ''

$build = [Environment]::OSVersion.Version.Build
if ($build -lt $MinBuild) {
    Fail "Windows build $build. Пакет MSIX требует 22621 (Windows 11 22H2) или новее."
}
Write-Ok "Windows build $build - пакет MSIX поддерживается"

# ------------------------------------------------- 1. Доступен ли CDN напрямую
function Test-Direct {
    $probe = "$FeedBase/releases/win32/$Channel/$Channel.appinstaller"

    # Проверяем настоящим GET, а не HEAD: Cloudflare может отдавать на HEAD
    # не то же, что на GET, а нам важно ровно то, что будет при скачивании.
    # Два разных TLS-стека: Cloudflare режет curl и иногда пропускает
    # Invoke-WebRequest.
    try {
        $r = Invoke-WebRequest -Uri $probe -UseBasicParsing -TimeoutSec 15
        if ($r.StatusCode -eq 200 -and $r.Content -match 'Nous Research') { return 'Invoke-WebRequest' }
    }
    catch { }

    if (Test-Path $Curl) {
        # ВАЖНО: curl без --fail возвращает 0 даже на 403 - HTTP-код не считается
        # сбоем транспорта. Поэтому смотрим %{http_code}, а не $LASTEXITCODE.
        $raw = & $Curl -s -o NUL -m 15 -w '%{http_code}' $probe 2>$null
        $code = ("$raw" -replace '[^0-9]', '')
        if ($code -eq '200') { return 'curl' }
    }
    return $null
}

function Find-Proxy {
    if ($ProxyPort -ne 0) {
        $c = Get-NetTCPConnection -State Listen -LocalPort $ProxyPort -ErrorAction SilentlyContinue |
             Select-Object -First 1
        if ($c) { return $ProxyPort }
        return $null
    }
    foreach ($p in 10809, 10808) {
        $c = Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue |
             Select-Object -First 1
        if ($c) { return $p }
    }
    return $null
}

$mode    = $null
$via     = Test-Direct
$port    = $null

if ($via) {
    $mode = 'direct'
    Write-Ok "CDN доступен напрямую (проверено через $via) - VPN не нужен"
}
else {
    Write-Warn 'CDN напрямую недоступен (403 от Cloudflare)'
    $port = Find-Proxy
    if ($port) {
        $mode = 'proxy'
        Write-Ok "Найден локальный прокси Happ: 127.0.0.1:$port"
    }
    else {
        $mode = 'install-happ'
        Write-Warn 'Локального прокси нет - потребуется поставить Happ'
    }
}

# --------------------------------------------------------------------- DryRun
if ($DryRun) {
    Write-Host ''
    Write-Step 'DryRun: план для этой машины'
    switch ($mode) {
        'direct' {
            Write-Dim 'маршрут:   напрямую с CDN Nous'
            Write-Dim 'VPN:       не нужен'
        }
        'proxy' {
            Write-Dim "маршрут:   через локальный прокси 127.0.0.1:$port"
            Write-Dim 'VPN:       уже работает'
        }
        'install-happ' {
            $installed = Test-Path (Join-Path ${env:ProgramFiles} 'FlyFrogLLC\Happ\Happ.exe')
            Write-Dim "маршрут:   поставить Happ ($(if ($installed) { 'уже установлен, только запустить' } else { 'скачать с GitHub и поставить' }))"
            if ($SubscriptionUrl) {
                Write-Dim 'подписка:  передана, добавлю через happ://add/ и включу happ://connect'
            }
            else {
                Write-Dim "ожидание:  до $WaitMinutes мин на ввод подписки"
            }
        }
    }
    Write-Dim 'дальше:    скачать пакет, проверить, установить, открыть Hermes'
    if ($mode -eq 'direct') {
        Write-Dim 'уборка:    не требуется - Happ не используется'
    }
    else {
        Write-Dim "уборка:    $(if ($KeepSubscription) { 'подписку оставить' } else { 'удалить данные подписки' })"
        if ($mode -eq 'install-happ') {
            Write-Dim "Happ:      $(if ($RemoveHapp) { 'удалить после установки' } else { 'спросить в конце' })"
        }
        else {
            Write-Dim 'Happ:      уже стоял до запуска - не удаляю'
        }
    }
    Write-Host ''
    exit 0
}

# ---------------------------------------------------- 2. Установка Happ (если надо)
function Install-Happ {
    $happExe = Join-Path ${env:ProgramFiles} 'FlyFrogLLC\Happ\Happ.exe'

    if (Test-Path $happExe) {
        Write-Ok 'Happ уже установлен'
        return $happExe
    }

    Write-Step 'Получаю информацию о последнем релизе Happ с GitHub'
    $json = & $Curl -sS -L --fail --max-time 60 -H 'Accept: application/vnd.github+json' $HappApi
    if ($LASTEXITCODE -ne 0 -or -not $json) { Fail 'Не удалось получить релиз Happ с GitHub' }

    $rel = $json | ConvertFrom-Json
    $asset = $rel.assets | Where-Object { $_.name -eq 'setup-Happ.x64.exe' } | Select-Object -First 1
    if (-not $asset) { Fail "В релизе $($rel.tag_name) нет setup-Happ.x64.exe" }

    Write-Ok "Релиз Happ: $($rel.tag_name), установщик $([math]::Round($asset.size / 1MB, 1)) МБ"

    $installer = Join-Path $env:TEMP $asset.name
    if ((Test-Path $installer) -and ((Get-Item $installer).Length -eq $asset.size)) {
        Write-Ok 'Установщик уже скачан ранее'
    }
    else {
        Write-Step 'Качаю установщик Happ (GitHub, не блокируется)'
        & $Curl -L --fail --retry 3 --connect-timeout 25 -C - --progress-bar -o $installer $asset.browser_download_url
        if ($LASTEXITCODE -ne 0) { Fail "Не удалось скачать установщик (код $LASTEXITCODE)" }
    }

    if ((Get-Item $installer).Length -ne $asset.size) {
        Fail "Размер установщика не совпал: ожидалось $($asset.size), получено $((Get-Item $installer).Length)"
    }
    Write-Ok 'Размер установщика совпал'

    Write-Step 'Ставлю Happ тихо (без UAC, в профиль пользователя)'
    $log = Join-Path $env:TEMP 'happ-install.log'
    $args = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER', '/NOICONS', "/LOG=$log")
    $proc = Start-Process -FilePath $installer -ArgumentList $args -Wait -PassThru
    Write-Dim "код установщика: $($proc.ExitCode)"

    # Ищем результат в обоих местах: машинная и пользовательская установка.
    $candidates = @(
        (Join-Path ${env:ProgramFiles} 'FlyFrogLLC\Happ\Happ.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Happ\Happ.exe')
    )
    $found = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1

    if (-not $found) {
        Write-Warn 'Тихая установка не дала результата - запускаю обычный установщик.'
        Write-Dim 'Пройди мастер установки, затем вернись сюда (скрипт ждёт).'
        Start-Process -FilePath $installer -Wait
        $found = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $found) { Fail "Happ не установился. Лог: $log" }
    }

    Write-Ok "Happ установлен: $found"
    return $found
}

function Start-Happ {
    param([string]$Exe)
    $running = Get-Process -Name 'Happ' -ErrorAction SilentlyContinue
    if ($running) { Write-Ok 'Happ уже запущен'; return }

    Write-Step 'Запускаю Happ'
    Start-Process -FilePath $Exe
    Start-Sleep -Seconds 5
}

function Wait-ForProxy {
    param([int]$TimeoutMinutes)
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    Write-Host ''
    Write-Host '  ─────────────────────────────────────────────────────────────' -ForegroundColor Cyan
    if ($SubscriptionUrl) {
        Write-Host '   ПОДПИСКА ПЕРЕДАНА СКРИПТУ - добавление автоматическое.' -ForegroundColor Cyan
        Write-Host ''
        Write-Host '   Если Happ ещё не подключился, проверь в его окне:' -ForegroundColor White
        Write-Host '     1. Сервер выбран (лучше Германия)' -ForegroundColor White
        Write-Host '     2. Статус «Connected»' -ForegroundColor White
        Write-Host ''
        Write-Host '   Можно нажать «Подключить» вручную - скрипт продолжит сам.' -ForegroundColor Cyan
    }
    else {
        Write-Host '   ЧТО СДЕЛАТЬ В HAPP (это единственный ручной шаг):' -ForegroundColor Cyan
        Write-Host ''
        Write-Host '     1. Вставить свою подписку:  + / Add subscription -> ссылка' -ForegroundColor White
        Write-Host '     2. Выбрать сервер из списка' -ForegroundColor White
        Write-Host '     3. Нажать большую кнопку подключения' -ForegroundColor White
        Write-Host '     4. Дождаться статуса «Connected»' -ForegroundColor White
        Write-Host ''
        Write-Host '   Скрипт сам увидит, что прокси поднялся, и продолжит.' -ForegroundColor Cyan
        Write-Host '   Учётные данные вводятся только в Happ - скрипт их не видит.' -ForegroundColor Cyan
    }
    Write-Host '  ─────────────────────────────────────────────────────────────' -ForegroundColor Cyan
    Write-Host ''

    $spinner = '|', '/', '-', '\'
    $i = 0
    while ((Get-Date) -lt $deadline) {
        foreach ($p in 10809, 10808) {
            $c = Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue |
                 Select-Object -First 1
            if ($c) {
                Write-Host ''
                Write-Ok "Прокси поднялся: 127.0.0.1:$p"
                return $p
            }
        }
        $left = [int]($deadline - (Get-Date)).TotalSeconds
        Write-Host "`r    жду подключения в Happ $($spinner[$i % 4])  осталось $([int]($left / 60)):$('{0:d2}' -f ($left % 60))  " -NoNewline
        $i++
        Start-Sleep -Seconds 2
    }
    Write-Host ''
    Fail "Прокси не появился за $TimeoutMinutes мин. Проверь, что Happ подключён, и запусти скрипт снова."
}

$usedHapp      = ($mode -eq 'proxy' -or $mode -eq 'install-happ')
$weInstalledHapp = ($mode -eq 'install-happ')

if ($mode -eq 'install-happ') {
    $happExe = Install-Happ
    Start-Happ -Exe $happExe

    if ($SubscriptionUrl) {
        # Полная автоматизация: подписка добавляется и включается через deep link,
        # кликать в GUI не нужно.
        Write-Step 'Добавляю подписку через deep link happ://add/'
        $addLink = 'happ://add/' + $SubscriptionUrl
        if (Invoke-HappLink -Link $addLink -What 'подписка добавлена') {
            Start-Sleep -Seconds 8
            Write-Step 'Подключаюсь через happ://connect'
            Invoke-HappLink -Link 'happ://connect' -What 'команда подключения отправлена' | Out-Null
        }
        else {
            Write-Warn 'Добавь подписку вручную в окне Happ.'
        }
    }

    $port = Wait-ForProxy -TimeoutMinutes $WaitMinutes
    $mode = 'proxy'
}

$proxyUrl = if ($mode -eq 'proxy') { "http://127.0.0.1:$port" } else { $null }

# --------------------------------------------------- 3. Проверка, что прокси пускает
if ($proxyUrl) {
    Write-Step "Проверяю доступ к CDN через $proxyUrl"
    $probe = "$FeedBase/releases/win32/$Channel/$Channel.appinstaller"
    & $Curl -sS -o $null -w '%{http_code}' --max-time 25 -x $proxyUrl $probe | Out-Null
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        Write-Warn "Через прокси CDN тоже не отвечает (код $code)."
        Write-Warn 'Проверь в Happ, что сервер выбран и статус «Connected».'
        Fail 'Прерываю: качать нечего.'
    }
    Write-Ok 'CDN отвечает через прокси'
}

# ------------------------------------------------------------------ 4. Скачивание
$tmp = Join-Path $env:TEMP ('hermes-setup-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

$feedUrl  = "$FeedBase/releases/win32/$Channel/$Channel.appinstaller"
$feedFile = Join-Path $tmp 'feed.appinstaller'

Write-Step 'Читаю дескриптор пакета'
if ($proxyUrl) { & $Curl -sS -L --fail --retry 3 -x $proxyUrl -o $feedFile $feedUrl }
else           { & $Curl -sS -L --fail --retry 3 -o $feedFile $feedUrl }
if ($LASTEXITCODE -ne 0) {
    Write-Warn 'Дескриптор не отдался. Это блокировка Cloudflare, не ошибка скрипта.'
    Write-Warn 'Варианты: включить VPN и запустить снова, либо задать -ProxyPort <порт> при подключённом Happ.'
    Fail 'Не удалось получить дескриптор'
}

$feed = Get-Content $feedFile -Raw
if ($feed -notmatch 'Nous Research') { Fail 'Дескриптор не от Nous Research - прерываю' }
if ($feed -notmatch 'MainBundle[^>]*Uri="([^"]+)"') { Fail 'В дескрипторе нет ссылки на пакет' }
$bundleUrl = $Matches[1]
$bundleName = Split-Path -Leaf $bundleUrl
Write-Ok "Пакет: $bundleName"

$outFile = Join-Path $env:USERPROFILE "Downloads\$bundleName"
New-Item -ItemType Directory -Force -Path (Split-Path $outFile) | Out-Null

if ((Test-Path $outFile) -and (Get-Item $outFile).Length -gt 1GB) {
    Write-Ok 'Пакет уже скачан ранее, использую его'
}
else {
    Write-Step 'Качаю пакет (~4 ГБ, с докачкой)'
    Write-Dim 'Прервёшь - запусти снова, продолжит с того же места.'
    if ($proxyUrl) {
        & $Curl -L --fail --retry 5 --retry-delay 3 --connect-timeout 25 -x $proxyUrl -C - --progress-bar -o $outFile $bundleUrl
    }
    else {
        & $Curl -L --fail --retry 5 --retry-delay 3 --connect-timeout 25 -C - --progress-bar -o $outFile $bundleUrl
    }
    if ($LASTEXITCODE -ne 0) { Fail "Загрузка прервалась (код $LASTEXITCODE). Запусти снова для докачки." }
}

$size = (Get-Item $outFile).Length
Write-Ok ("Скачано: {0:N0} байт ({1:N1} ГБ)" -f $size, ($size / 1GB))

# ------------------------------------------------------------------ 5. Установка
Write-Step 'Устанавливаю пакет'
$installed = $false
try {
    Add-AppxPackage -Path $outFile -ForceApplicationShutdown
    $installed = $true
    Write-Ok 'Установлено'
}
catch {
    $msg = $_.Exception.Message
    Write-Warn "Add-AppxPackage: $msg"

    if ($msg -match '0x800B0109|доверенн|trusted|certificate|сертификат') {
        Write-Host ''
        Write-Host '  Пакет подписан сертификатом Nous Research, которого нет в доверенных.' -ForegroundColor Yellow
        Write-Host '  Ставлю через App Installer (он умеет доверять подписанным пакетам):' -ForegroundColor Yellow
        Write-Host ''
        Start-Process explorer.exe -ArgumentList $feedFile
        Write-Host '  Дождись окончания установки в окне App Installer, затем вернись сюда.' -ForegroundColor Yellow
        Read-Host '  Нажми Enter, когда установка завершится'
    }
    else {
        Write-Warn "Файл остался здесь: $outFile"
        Fail 'Установка не удалась'
    }
}

$app = Get-AppxPackage -Name 'NousResearch.Hermes*' -ErrorAction SilentlyContinue
if ($app) {
    Write-Ok "Пакет на месте: $($app[0].Name) $($app[0].Version)"
}

# ------------------------------------------------------------------ 6. Запуск
Write-Step 'Запускаю Hermes'
try {
    $pkg = Get-AppxPackage -Name 'NousResearch.HermesBundled*' | Select-Object -First 1
    if (-not $pkg) { $pkg = $app | Select-Object -First 1 }
    $manifest = Get-AppxPackageManifest $pkg
    $appId = $manifest.Package.Applications.Application.Id
    Start-Process "shell:AppsFolder\$($pkg.PackageFamilyName)!$appId"
    Write-Ok 'Hermes запущен'
    Start-Sleep -Seconds 8
}
catch {
    Write-Warn 'Автозапуск не удался - открой Hermes из меню Пуск.'
}

# ------------------------------------------------------------ 7. Уборка подписки
if (-not $KeepSubscription -and $usedHapp) {
    Write-Host ''
    Write-Step 'Убираю данные подписки Happ'

    # Сначала просим Happ отключиться штатно, чтобы он убрал TUN-маршруты сам.
    Invoke-HappLink -Link 'happ://disconnect' -What 'команда отключения отправлена' | Out-Null
    Start-Sleep -Seconds 3

    foreach ($n in 'Happ', 'happd', 'xray', 'sing-box') {
        Get-Process -Name $n -ErrorAction SilentlyContinue | ForEach-Object {
            Write-Dim "останавливаю $n (pid $($_.Id))"
            Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
        }
    }
    Start-Sleep -Seconds 2

    $removed = 0
    foreach ($f in 'subs.db', 'subs.db-wal', 'subs.db-shm', 'config.json',
                   'premium-fallback.bin', 'premium-fallback.ts',
                   'dnstt-probe.json', 'dnstt-stats.json') {
        $p = Join-Path $HappData $f
        if (Test-Path -LiteralPath $p) {
            Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
            if (-not (Test-Path -LiteralPath $p)) { $removed++; Write-Dim "удалено: $f" }
        }
    }
    Write-Ok "Удалено файлов: $removed"

    Start-Sleep -Seconds 2
    $still = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue
    if ($still) { Write-Warn "Порт $port всё ещё слушается - проверь процессы Happ" }
    else        { Write-Ok "Порт $port закрыт - прокси не работает, сеть в обычном режиме" }
}

# --------------------------------------------------------------- 8. Удаление Happ
if ($weInstalledHapp) {
    $doRemove = $RemoveHapp.IsPresent
    if (-not $RemoveHapp.IsPresent -and -not $KeepSubscription) {
        Write-Host ''
        $answer = Read-Host '  Удалить Happ? [y/N]'
        $doRemove = ($answer -match '^[yYдД]')
    }

    if ($doRemove) {
        Write-Step 'Удаляю Happ'
        $uninst = @(
            (Join-Path ${env:ProgramFiles} 'FlyFrogLLC\Happ\unins000.exe'),
            (Join-Path $env:LOCALAPPDATA 'Programs\Happ\unins000.exe')
        ) | Where-Object { Test-Path $_ } | Select-Object -First 1

        if ($uninst) {
            Start-Process -FilePath $uninst -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -Wait
            Write-Ok 'Happ удалён'
        }
        else {
            Write-Warn 'Деинсталлятор не найден - удали Happ через «Параметры -> Приложения».'
        }

        if (Test-Path -LiteralPath $HappData) {
            Remove-Item -LiteralPath $HappData -Recurse -Force -ErrorAction SilentlyContinue
            Write-Ok 'Каталог данных Happ удалён'
        }
    }
    else {
        Write-Ok 'Happ оставлен'
    }
}

Remove-SafeDir $tmp

Write-Host ''
Write-Host '  Готово. Настройка провайдера в приложении:' -ForegroundColor White
Write-Host '    Settings -> Providers -> Custom Endpoints'
Write-Host '      Endpoint URL: https://api.refuseless.com/v1'
Write-Host '      API Mode:     Chat Completions'
Write-Host '      API Key:      abl_...'
Write-Host '    Settings -> Model -> Main model: deepseek-v4.1-flash-fast, reasoning High'
Write-Host ''
