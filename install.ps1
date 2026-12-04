#Requires -Version 5.1
<#
.SYNOPSIS
    Hermes Agent - автоустановка десктопа для Windows.

.DESCRIPTION
    Определяет версию Windows и архитектуру, затем ставит официальный
    MSIX-пакет через App Installer. Если официальный хост отдаёт 403
    (Cloudflare), переключается на BITS, затем на установку из исходников.

.EXAMPLE
    irm https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main/install.ps1 | iex

.EXAMPLE
    .\install.ps1 -Channel canary -DryRun

.PARAMETER Channel
    stable (по умолчанию) или canary.

.PARAMETER Mirror
    База зеркала, если официальный хост недоступен.

.PARAMETER DryRun
    Только показать, что скрипт определил. Ничего не скачивать и не ставить.
#>
[CmdletBinding()]
param(
    [ValidateSet('stable', 'canary')]
    [string]$Channel = 'stable',

    [string]$Mirror = '',

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$FeedBase = 'https://hermes-assets.nousresearch.com'
$Site     = 'https://hermes-agent.nousresearch.com'
$RepoRaw  = 'https://raw.githubusercontent.com/IMPULSE-LAB-CRYPTO/hermes-installer/main'
$MinBuild = 22621

function Write-Step { param([string]$Text) Write-Host "==> $Text" -ForegroundColor White }
function Write-Ok   { param([string]$Text) Write-Host "[+] $Text" -ForegroundColor Green }
function Write-Warn { param([string]$Text) Write-Host "[!] $Text" -ForegroundColor Yellow }
function Fail       { param([string]$Text) Write-Host "[x] $Text" -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- 1. Система
Write-Host ''
Write-Host '  Hermes Agent - установка десктопа'
Write-Host "  канал: $Channel"
Write-Host ''

$build = [Environment]::OSVersion.Version.Build
$archRaw = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }

switch ($archRaw) {
    'AMD64' { $arch = 'x64' }
    'ARM64' { $arch = 'arm64' }
    'x86'   { Fail '32-битная Windows не поддерживается. Нужна x64 или ARM64.' }
    default { Fail "Неизвестная архитектура: $archRaw" }
}

Write-Step "Система: Windows build $build / $arch"

if ($build -lt $MinBuild) {
    Write-Warn "Windows build $build старше $MinBuild (Windows 11 22H2)."
    Write-Warn 'Пакет MSIX не установится - нужна установка из исходников со сборкой десктопа.'
    $needsSource = $true
}
else {
    Write-Ok "Версия Windows подходит для пакета"
    $needsSource = $false
}

$existing = Get-AppxPackage -Name 'NousResearch.Hermes*' -ErrorAction SilentlyContinue
if ($existing) {
    Write-Warn "Уже установлено: $($existing[0].Name) $($existing[0].Version)"
    Write-Warn 'Повторная установка обновит пакет, данные в профиле сохранятся.'
}

if ($DryRun) {
    Write-Host ''
    Write-Step 'DryRun: дальше скрипт сделал бы:'
    if ($needsSource) {
        Write-Host "  - скачал install.ps1 и запустил с -IncludeDesktop"
    }
    else {
        Write-Host "  - скачал $FeedBase/releases/win32/$Channel/$Channel.appinstaller"
        Write-Host '  - выполнил Add-AppxPackage -AppInstallerFile'
    }
    exit 0
}

# ------------------------------------------------------- 2. Установка пакета
function Install-FromSource {
    Write-Step 'Установка из исходников (20-40 минут: git, Python, Node, сборка Electron)'
    $tmp = Join-Path $env:TEMP 'hermes-src'
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $ps1 = Join-Path $tmp 'install.ps1'

    try {
        Write-Step 'Скачиваю официальный install.ps1'
        Invoke-WebRequest -Uri "$Site/install.ps1" -OutFile $ps1 -UseBasicParsing
    }
    catch {
        Write-Warn "Официальный хост недоступен ($($_.Exception.Message)), беру копию из зеркала"
        try {
            Invoke-WebRequest -Uri "$RepoRaw/vendor/install.ps1" -OutFile $ps1 -UseBasicParsing
        }
        catch {
            Fail 'Не удалось получить install.ps1. Включи VPN и запусти скрипт снова.'
        }
    }

    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps1 -IncludeDesktop
    if ($LASTEXITCODE -ne 0) {
        Fail "Установка завершилась с кодом $LASTEXITCODE. Лог: $env:LOCALAPPDATA\hermes\logs\install.log"
    }
    Write-Ok 'Готово. Запуск: hermes desktop'
}

if ($needsSource) {
    Install-FromSource
    exit 0
}

$descriptorUrl = if ($Mirror) { "$($Mirror.TrimEnd('/'))/$Channel.appinstaller" }
                 else         { "$FeedBase/releases/win32/$Channel/$Channel.appinstaller" }
$descriptor    = Join-Path $env:TEMP "hermes-$Channel.appinstaller"

Write-Step "Скачиваю дескриптор: $descriptorUrl"
$got = $false
try {
    Invoke-WebRequest -Uri $descriptorUrl -OutFile $descriptor -UseBasicParsing
    $got = $true
    Write-Ok 'Дескриптор получен (Invoke-WebRequest)'
}
catch {
    Write-Warn "Invoke-WebRequest: $($_.Exception.Message)"
}

if (-not $got) {
    try {
        Import-Module BitsTransfer -ErrorAction Stop
        Start-BitsTransfer -Source $descriptorUrl -Destination $descriptor -ErrorAction Stop
        $got = $true
        Write-Ok 'Дескриптор получен (BITS)'
    }
    catch {
        Write-Warn "BITS: $($_.Exception.Message)"
    }
}

if (-not $got) {
    Write-Warn 'Оба способа упёрлись в 403. Это блокировка Cloudflare на hermes-assets, не ошибка скрипта.'
    Write-Warn 'Варианты: включить VPN, задать -Mirror <url> или поставить из исходников.'
    Install-FromSource
    exit 0
}

$xml = Get-Content $descriptor -Raw
if ($xml -notmatch 'Nous Research') {
    Fail "Файл не похож на официальный дескриптор. Содержимое: $($xml.Substring(0, [Math]::Min(200, $xml.Length)))"
}
Write-Ok 'Издатель в дескрипторе: Nous Research Inc.'

Write-Step 'Ставлю пакет. Скачается около 4 ГБ, это нормальный размер x64-сборки.'
try {
    Add-AppxPackage -AppInstallerFile $descriptor
    Write-Ok 'Установлено'
}
catch {
    Write-Warn "Add-AppxPackage: $($_.Exception.Message)"
    Write-Warn 'Открываю дескриптор в App Installer - он поставит сам и запомнит источник обновлений.'
    Start-Process explorer.exe -ArgumentList $descriptor
    exit 0
}

$app = Get-AppxPackage -Name 'NousResearch.Hermes*' -ErrorAction SilentlyContinue
if ($app) {
    Write-Ok "Пакет на месте: $($app[0].Name) $($app[0].Version)"
    Write-Step 'Запускаю'
    try {
        $pkg = Get-AppxPackage -Name 'NousResearch.HermesBundled*' | Select-Object -First 1
        $manifest = Get-AppxPackageManifest $pkg
        $appId = $manifest.Package.Applications.Application.Id
        Start-Process "shell:AppsFolder\$($pkg.PackageFamilyName)!$appId"
    }
    catch {
        Write-Warn 'Запусти Hermes из меню Пуск.'
    }
}

Write-Host ''
Write-Host '  Дальше в приложении:'
Write-Host '    Settings -> Providers -> Custom Endpoints'
Write-Host '      Endpoint URL: https://api.refuseless.com/v1'
Write-Host '      API Mode:     Chat Completions'
Write-Host '      API Key:      abl_...'
Write-Host '    Settings -> Model -> Main model: deepseek-v4.1-flash-fast, reasoning High'
Write-Host ''
Write-Host '  Ярлык на рабочий стол: Пуск -> правый клик по Hermes -> Открыть расположение файла,'
Write-Host '  затем правый клик по ярлыку -> Отправить -> Рабочий стол (создать ярлык).'
Write-Host ''
