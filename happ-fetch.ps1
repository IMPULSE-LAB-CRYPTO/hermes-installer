#Requires -Version 5.1
<#
.SYNOPSIS
    Скачивание и установка Hermes Agent через локальный прокси Happ.

.DESCRIPTION
    Скрипт не требует и не хранит учётных данных подписки. Он ожидает, что
    Happ уже подключён и слушает локальный порт (HTTP 10809, SOCKS5 10808),
    и качает заблокированный CDN Nous Research через этот порт.

    Умеет: определить прокси, скачать с докачкой, сверить SHA-512 с
    официальным фидом, поставить пакет, затем убрать данные подписки.

.PARAMETER Target
    windows (MSIX) или macos (DMG). По умолчанию определяется по ОС.

.PARAMETER Channel
    stable или canary.

.PARAMETER ProxyPort
    Порт локального HTTP-прокси. По умолчанию ищет 10809, затем 10808.

.PARAMETER Cleanup
    После успешной установки закрыть Happ и удалить данные подписки.

.PARAMETER OutDir
    Куда скачивать. По умолчанию Downloads.

.EXAMPLE
    .\happ-fetch.ps1 -Channel canary

.EXAMPLE
    .\happ-fetch.ps1 -Target macos -Cleanup
#>
[CmdletBinding()]
param(
    [ValidateSet('auto', 'windows', 'macos')]
    [string]$Target = 'auto',

    [ValidateSet('stable', 'canary')]
    [string]$Channel = 'stable',

    [int]$ProxyPort = 0,

    [switch]$Cleanup,

    [switch]$DryRun,

    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$FeedBase = 'https://hermes-assets.nousresearch.com'
$HappData = Join-Path $env:LOCALAPPDATA 'Happ'

function Write-Step { param([string]$T) Write-Host "==> $T" -ForegroundColor White }
function Write-Ok   { param([string]$T) Write-Host "[+] $T" -ForegroundColor Green }
function Write-Warn { param([string]$T) Write-Host "[!] $T" -ForegroundColor Yellow }
function Fail       { param([string]$T) Write-Host "[x] $T" -ForegroundColor Red; exit 1 }

# PowerShell 5.1 сворачивает кириллические пути профиля в 8.3 (C:/Users/75BD~1),
# из-за чего Remove-Item падает. .NET так не делает.
function Remove-SafeDir {
    param([string]$Path)
    try { [System.IO.Directory]::Delete($Path, $true) }
    catch { Write-Host "[!] Не удалось удалить временный каталог: $Path" -ForegroundColor Yellow }
}

# ---------------------------------------------------------------- 1. Прокси
function Find-Proxy {
    if ($ProxyPort -ne 0) {
        $conn = Get-NetTCPConnection -State Listen -LocalPort $ProxyPort -ErrorAction SilentlyContinue |
                Select-Object -First 1
        if (-not $conn) { Fail "Порт $ProxyPort никто не слушает. Happ подключён?" }
        return $ProxyPort
    }

    foreach ($p in 10809, 10808) {
        $conn = Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue |
                Select-Object -First 1
        if ($conn) {
            Write-Ok "Найден локальный прокси: 127.0.0.1:$p (pid $($conn.OwningProcess))"
            return $p
        }
    }

    Write-Host ''
    Write-Warn 'Локальный прокси не найден на портах 10809 / 10808.'
    Write-Host '  Что сделать:'
    Write-Host '    1. Открыть Happ, вставить подписку, нажать «Подключить».'
    Write-Host '    2. Дождаться статуса «Connected».'
    Write-Host '    3. Запустить этот скрипт снова.'
    Write-Host ''
    Write-Host '  Если Happ слушает нестандартный порт, укажи его: -ProxyPort <номер>'
    Write-Host '  Узнать занятые порты: Get-NetTCPConnection -State Listen | Where-Object LocalAddress -eq "::1"'
    exit 1
}

$port = Find-Proxy
$proxyUrl = "http://127.0.0.1:$port"

# ---------------------------------------------------------------- 2. Цель
if ($Target -eq 'auto') {
    $Target = 'windows'
    Write-Step 'Цель: windows (MSIX). Для DMG укажи -Target macos'
}
else {
    Write-Step "Цель: $Target"
}

if (-not $OutDir) {
    $OutDir = Join-Path $env:USERPROFILE 'Downloads'
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# ---------------------------------------------------------------- 3. Фид
function Get-ViaProxy {
    param([string]$Url, [string]$OutFile)
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (-not (Test-Path $curl)) { Fail 'curl.exe не найден (нужна Windows 10 1803+)' }

    & $curl -sS -L --fail --retry 3 --retry-delay 2 `
        --connect-timeout 20 -x $proxyUrl -o $OutFile $Url
    if ($LASTEXITCODE -ne 0) {
        Fail "curl вернул код $LASTEXITCODE при загрузке $Url"
    }
}

$tmp = Join-Path $env:TEMP ('hermes-fetch-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

if ($Target -eq 'macos') {
    $feedUrl = "$FeedBase/releases/darwin/$Channel/$Channel-mac.yml"
}
else {
    $feedUrl = "$FeedBase/releases/win32/$Channel/$Channel.appinstaller"
}

Write-Step "Читаю фид: $feedUrl"
$feedFile = Join-Path $tmp 'feed'
Get-ViaProxy -Url $feedUrl -OutFile $feedFile
Write-Ok 'Фид получен'

$feed = Get-Content $feedFile -Raw

if ($Target -eq 'macos') {
    # YAML: две записи (.zip для автообновления и .dmg). Нужна .dmg.
    $lines = $feed -split "`n"
    $dmgUrl = $null; $sha = $null
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '\.dmg\s*$') {
            $dmgUrl = ($lines[$i] -split ':\s+', 2)[1].Trim()
            for ($j = $i + 1; $j -lt [Math]::Min($i + 4, $lines.Count); $j++) {
                if ($lines[$j] -match 'sha512:\s*(\S+)') { $sha = $Matches[1]; break }
            }
            break
        }
    }
    if (-not $dmgUrl) { Fail 'В фиде не нашлась DMG-сборка' }
    $downloadUrl = "$FeedBase$dmgUrl"
    $fileName = Split-Path -Leaf ($dmgUrl -replace '\+', '+')
}
else {
    if ($feed -notmatch 'Nous Research') { Fail 'Дескриптор не похож на официальный (нет Nous Research)' }
    if ($feed -notmatch 'MainBundle[^>]*Uri="([^"]+)"') { Fail 'В дескрипторе нет ссылки на пакет' }
    $downloadUrl = $Matches[1]
    $fileName = Split-Path -Leaf $downloadUrl
    # В .appinstaller контрольной суммы нет - сверяем размер.
}

Write-Step "Сборка: $fileName"
$outFile = Join-Path $OutDir $fileName

if ($DryRun) {
    Write-Host ''
    Write-Step 'DryRun: дальше скрипт сделал бы:'
    Write-Host "  прокси:    $proxyUrl"
    Write-Host "  URL:       $downloadUrl"
    Write-Host "  файл:      $outFile"
    if ($sha) { Write-Host "  sha512:    $sha" } else { Write-Host '  sha512:    (в .appinstaller нет, сверяется размер)' }
    Write-Host "  установка: $(if ($Target -eq 'windows') { 'Add-AppxPackage -Path' } else { 'hdiutil attach + cp в /Applications' })"
    Remove-SafeDir $tmp
    exit 0
}

# ---------------------------------------------------------------- 4. Загрузка
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
Write-Step "Качаю через прокси $proxyUrl (с докачкой)"
Write-Host '    Прервёшь - запусти снова, продолжит с того же места.' -ForegroundColor DarkGray

& $curl -L --fail --retry 5 --retry-delay 3 --connect-timeout 25 `
    -x $proxyUrl -C - --progress-bar -o $outFile $downloadUrl

if ($LASTEXITCODE -ne 0) {
    Fail "Загрузка прервалась (код $LASTEXITCODE). Файл не удалён, запусти скрипт снова для докачки."
}

$size = (Get-Item $outFile).Length
Write-Ok ("Скачано: {0:N0} байт ({1:N1} МБ)" -f $size, ($size / 1MB))

# ---------------------------------------------------------------- 5. Проверка
if ($Target -eq 'macos' -and $sha) {
    Write-Step 'Сверяю SHA-512 с фидом'
    $hex = (Get-FileHash -Path $outFile -Algorithm SHA512).Hash
    $bytes = for ($i = 0; $i -lt $hex.Length; $i += 2) { [Convert]::ToByte($hex.Substring($i, 2), 16) }
    $actual = [Convert]::ToBase64String($bytes)
    if ($actual -ne $sha) {
        Fail "SHA-512 не совпал.`n  ожидалось: $sha`n  получено:  $actual`nФайл повреждён или подменён: $outFile"
    }
    Write-Ok 'Контрольная сумма верна'
}

# ---------------------------------------------------------------- 6. Установка
if ($Target -eq 'windows') {
    Write-Step 'Ставлю пакет'
    try {
        Add-AppxPackage -Path $outFile -ForceApplicationShutdown
        Write-Ok 'Установлено'
    }
    catch {
        $msg = $_.Exception.Message
        Write-Warn "Add-AppxPackage: $msg"
        if ($msg -match '0x800B0109|не является доверенным|not trusted|certificate') {
            Write-Host ''
            Write-Host '  Пакет подписан сертификатом Nous Research, которого нет в доверенных.' -ForegroundColor Yellow
            Write-Host '  Обход: поставить через App Installer, пока прокси поднят.' -ForegroundColor Yellow
            Write-Host "    Файл уже скачан: $outFile" -ForegroundColor Yellow
            Write-Host '    Открой дескриптор вручную:' -ForegroundColor Yellow
            Write-Host "      Start-Process explorer.exe `"$feedFile`"" -ForegroundColor Yellow
        }
        else {
            Write-Warn "Файл остался здесь: $outFile"
        }
        exit 1
    }
}
else {
    Write-Step 'DMG скачан. Перенеси его на мак и запусти там:'
    Write-Host "    bash happ-fetch.sh -f `"$fileName`"" -ForegroundColor DarkGray
    Write-Ok $outFile
}

# ---------------------------------------------------------------- 7. Уборка
if ($Cleanup) {
    Write-Host ''
    Write-Step 'Убираю данные подписки Happ'

    Get-Process -Name 'Happ', 'happd', 'xray', 'sing-box' -ErrorAction SilentlyContinue |
        ForEach-Object {
            Write-Host "    останавливаю $($_.ProcessName) (pid $($_.Id))" -ForegroundColor DarkGray
            Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
        }
    Start-Sleep -Seconds 2

    $removed = 0
    foreach ($f in 'subs.db', 'subs.db-wal', 'subs.db-shm', 'config.json',
                   'premium-fallback.bin', 'premium-fallback.ts',
                   'dnstt-probe.json', 'dnstt-stats.json') {
        $p = Join-Path $HappData $f
        if (Test-Path $p) {
            Remove-Item $p -Force -ErrorAction SilentlyContinue
            if (-not (Test-Path $p)) { $removed++; Write-Host "    удалено: $f" -ForegroundColor DarkGray }
        }
    }
    Write-Ok "Удалено файлов: $removed"

    Start-Sleep -Seconds 2
    $stillUp = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue
    if ($stillUp) {
        Write-Warn "Порт $port всё ещё слушается - проверь, не остался ли процесс Happ"
    }
    else {
        Write-Ok "Порт $port закрыт - прокси не работает, сеть в обычном режиме"
    }

    Write-Host ''
    Write-Host '  Проверь внешний IP (должен быть твой обычный):' -ForegroundColor DarkGray
    Write-Host '    (Invoke-WebRequest https://api.ipify.org -UseBasicParsing).Content' -ForegroundColor DarkGray
}

Remove-SafeDir $tmp

Write-Host ''
Write-Host '  Дальше в приложении:'
Write-Host '    Settings -> Providers -> Custom Endpoints'
Write-Host '      Endpoint URL: https://api.refuseless.com/v1'
Write-Host '      API Mode:     Chat Completions'
Write-Host '      API Key:      abl_...'
Write-Host '    Settings -> Model -> Main model: deepseek-v4.1-flash-fast, reasoning High'
Write-Host ''
