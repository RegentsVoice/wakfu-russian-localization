$ErrorActionPreference = 'Stop'

$repo   = 'RegentsVoice/wakfu-russian-localization'
$branch = 'main'
$base   = "https://raw.githubusercontent.com/$repo/$branch"
$local  = Join-Path $env:LOCALAPPDATA 'WakfuRuLocalization'

$files = @(
    'script.ps1',
    'app/version',
    'app/contents/i18n/texts_en.properties',
    'app/contents/gui_jar/theme/fonts/asul.ttf',
    'app/contents/gui_jar/theme/fonts/asulb.ttf',
    'app/contents/gui_jar/theme/fonts/bagnard.ttf',
    'app/contents/gui_jar/theme/fonts/coprgtb.ttf',
    'app/contents/gui_jar/theme/fonts/coprgtl.ttf',
    'app/contents/gui_jar/theme/fonts/fondamento.ttf'
)

$remoteVersion = $null
try {
    $remoteVersion = (Invoke-WebRequest -Uri "$base/app/version" -UseBasicParsing).Content.Trim()
}
catch { }

$localVersionPath = Join-Path $local 'app\version'
$localVersion = $null
if (Test-Path -LiteralPath $localVersionPath -PathType Leaf) {
    $localVersion = (Get-Content -LiteralPath $localVersionPath -Raw).Trim()
}

$haveScript = Test-Path -LiteralPath (Join-Path $local 'script.ps1') -PathType Leaf
$needFetch = (-not $haveScript) -or ($remoteVersion -and ($remoteVersion -ne $localVersion))

if ($needFetch) {
    $label = if ($remoteVersion) { "версии $remoteVersion" } else { 'пакета' }
    Write-Host "Загрузка $label ($($files.Count) файлов)..." -ForegroundColor Cyan

    foreach ($f in $files) {
        $dest = Join-Path $local ($f -replace '/', '\')
        $dir = Split-Path -Parent $dest
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        Invoke-WebRequest -Uri "$base/$f" -OutFile $dest -UseBasicParsing
    }
}
else {
    Write-Host "Локальная версия $localVersion актуальна." -ForegroundColor Green
}

$scriptPath = Join-Path $local 'script.ps1'
$global:LASTEXITCODE = 0
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath
if ($LASTEXITCODE -ne 0) {
    Write-Host "Скрипт завершился с ошибкой (код $LASTEXITCODE)." -ForegroundColor Red
}
