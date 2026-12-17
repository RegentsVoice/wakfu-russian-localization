$ErrorActionPreference = 'Stop'

$repo = 'RegentsVoice/wakfu-russian-localization'
$branch = 'main'
$base = "https://raw.githubusercontent.com/$repo/$branch"
$local = Join-Path $env:LOCALAPPDATA 'WakfuRuLocalization'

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

$temp = Join-Path ([IO.Path]::GetTempPath()) (
    'WakfuRuLocalization_' + [guid]::NewGuid().ToString('N')
)

function Write-Info {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Cyan
}

function Write-Success {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Green
}

function Write-LocalWarning {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Yellow
}

function Write-Failure {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Red
}

function Get-RemoteVersion {
    try {
        $response = Invoke-WebRequest `
            -Uri "$base/app/version" `
            -UseBasicParsing `
            -TimeoutSec 15

        return $response.Content.Trim().TrimStart([char]0xFEFF)
    }
    catch {
        return $null
    }
}

try {
    [Net.ServicePointManager]::SecurityProtocol = `
        [Net.ServicePointManager]::SecurityProtocol -bor `
        [Net.SecurityProtocolType]::Tls12

    if (-not (Test-Path $local)) {
        New-Item -ItemType Directory -Path $local -Force | Out-Null
    }

    $localVersionPath = Join-Path $local 'app/version'
    $localScriptPath = Join-Path $local 'script.ps1'

    $localVersion = $null

    if (Test-Path $localVersionPath) {
        $localVersion = (Get-Content $localVersionPath -Raw -ErrorAction SilentlyContinue).Trim()
    }

    $hasLocalPackage = (
        (Test-Path $localScriptPath) -and
        (Test-Path $localVersionPath)
    )

    $remoteVersion = Get-RemoteVersion

    $needDownload = (
        -not $hasLocalPackage -or
        (
            $remoteVersion -and
            $localVersion -ne $remoteVersion
        )
    )

    if ($needDownload) {
        if ($remoteVersion) {
            Write-Info "Доступна версия русификатора: $remoteVersion."
        }

        Write-Info "Загрузка пакета ($($files.Count) файлов)..."

        New-Item -ItemType Directory -Path $temp -Force | Out-Null

        $downloaded = 0

        foreach ($file in $files) {
            $downloaded++

            $destination = Join-Path $temp $file
            $directory = Split-Path $destination -Parent

            if (-not (Test-Path $directory)) {
                New-Item -ItemType Directory -Path $directory -Force | Out-Null
            }

            Write-Host "[$downloaded/$($files.Count)] $file" -ForegroundColor Gray

            Invoke-WebRequest `
                -Uri "$base/$file" `
                -OutFile $destination `
                -UseBasicParsing `
                -TimeoutSec 60
        }

        $stagedScript = Join-Path $temp 'script.ps1'
        $stagedVersionPath = Join-Path $temp 'app/version'

        if (-not (Test-Path $stagedScript)) {
            throw 'В загруженном пакете отсутствует script.ps1.'
        }

        if (-not (Test-Path $stagedVersionPath)) {
            throw 'В загруженном пакете отсутствует app/version.'
        }

        $stagedVersion = (Get-Content $stagedVersionPath -Raw).Trim()

        if (-not $stagedVersion) {
            throw 'Не удалось определить версию загруженного пакета.'
        }

        if ($remoteVersion -and $stagedVersion -ne $remoteVersion) {
            throw "Версия загруженного пакета ($stagedVersion) не совпадает с версией репозитория ($remoteVersion)."
        }

        foreach ($file in $files) {
            $source = Join-Path $temp $file
            $destination = Join-Path $local $file
            $directory = Split-Path $destination -Parent

            if (-not (Test-Path $directory)) {
                New-Item -ItemType Directory -Path $directory -Force | Out-Null
            }

            Copy-Item -Path $source -Destination $destination -Force
        }

        Write-Success "Пакет версии $stagedVersion успешно загружен."
    }

    if (-not (Test-Path $localScriptPath)) {
        throw 'Основной скрипт не найден. Не удалось подготовить пакет русификатора.'
    }

    Write-Host ''
    Write-Info 'Запуск Wakfu Russian Localization...'
    Write-Host ''

    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $engine = (Get-Process -Id $PID).Path
    }
    else {
        $engine = Join-Path $PSHOME 'powershell.exe'
    }

    if (-not (Test-Path $engine)) {
        throw "Не удалось найти исполняемый файл PowerShell: $engine"
    }

    & $engine -NoProfile -ExecutionPolicy Bypass -File $localScriptPath

    $exitCode = $LASTEXITCODE

    if ($null -ne $exitCode -and $exitCode -ne 0) {
        throw "Основной скрипт завершился с кодом ошибки $exitCode."
    }
}
catch {
    Write-Host ''
    Write-Failure "Ошибка: $($_.Exception.Message)"
}
finally {
    if (Test-Path $temp) {
        Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
