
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

function Write-Failure {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Red
}

function Get-RemoteVersion {
    try {
        $response = Invoke-WebRequest `
            -Uri "$base/app/version" `
            -UseBasicParsing `
            -TimeoutSec 15 `
            -ErrorAction Stop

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

    if (-not (Test-Path -LiteralPath $local -PathType Container)) {
        New-Item -ItemType Directory -Path $local -Force | Out-Null
    }

    $localVersionPath = Join-Path $local 'app\version'
    $localScriptPath = Join-Path $local 'script.ps1'

    $localVersion = $null

    if (Test-Path -LiteralPath $localVersionPath -PathType Leaf) {
        $localVersion = (
            Get-Content -LiteralPath $localVersionPath -Raw
        ).Trim().TrimStart([char]0xFEFF)
    }

    $hasLocalPackage = (
        (Test-Path -LiteralPath $localScriptPath -PathType Leaf) -and
        (Test-Path -LiteralPath $localVersionPath -PathType Leaf)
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
            if ($localVersion) {
                Write-Info "Доступна новая версия: $remoteVersion."
                Write-Info 'Загрузка обновления...'
            }
            else {
                Write-Info "Доступна версия русификатора: $remoteVersion."
                Write-Info "Загрузка пакета ($($files.Count) файлов)..."
            }
        }
        else {
            Write-Info "Загрузка пакета ($($files.Count) файлов)..."
        }

        New-Item -ItemType Directory -Path $temp -Force | Out-Null

        $downloaded = 0

        foreach ($file in $files) {
            $relativePath = $file -replace '/', '\'
            $destination = Join-Path $temp $relativePath
            $directory = Split-Path -Parent $destination

            if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
                New-Item -ItemType Directory -Path $directory -Force | Out-Null
            }

            Invoke-WebRequest `
                -Uri "$base/$file" `
                -OutFile $destination `
                -UseBasicParsing `
                -TimeoutSec 60 `
                -ErrorAction Stop

            if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) {
                throw "Не удалось загрузить файл: $file"
            }

            $downloaded++

            Write-Host "[$downloaded/$($files.Count)] $file" -ForegroundColor Gray
        }

        $stagedScript = Join-Path $temp 'script.ps1'
        $stagedVersionPath = Join-Path $temp 'app\version'

        if (-not (Test-Path -LiteralPath $stagedScript -PathType Leaf)) {
            throw 'В пакете отсутствует script.ps1.'
        }

        if (-not (Test-Path -LiteralPath $stagedVersionPath -PathType Leaf)) {
            throw 'В пакете отсутствует app/version.'
        }

        $stagedVersion = (
            Get-Content -LiteralPath $stagedVersionPath -Raw
        ).Trim().TrimStart([char]0xFEFF)

        if (-not $stagedVersion) {
            throw 'Не удалось определить версию загруженного пакета.'
        }

        if ($remoteVersion -and $stagedVersion -ne $remoteVersion) {
            throw 'Версия загруженного пакета не совпадает с версией GitHub.'
        }

        foreach ($file in $files) {
            $relativePath = $file -replace '/', '\'
            $source = Join-Path $temp $relativePath
            $destination = Join-Path $local $relativePath
            $directory = Split-Path -Parent $destination

            if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
                New-Item -ItemType Directory -Path $directory -Force | Out-Null
            }

            Copy-Item `
                -LiteralPath $source `
                -Destination $destination `
                -Force
        }

        Write-Success "Пакет версии $stagedVersion успешно загружен."
    }

    if (-not (Test-Path -LiteralPath $localScriptPath -PathType Leaf)) {
        throw 'Не найден основной файл script.ps1.'
    }

    Write-Host ''
    Write-Info 'Запуск Wakfu Russian Localization...'
    Write-Host ''

    if ($PSVersionTable.PSEdition -eq 'Core') {
        $engine = (Get-Process -Id $PID).Path
    }
    else {
        $engine = Join-Path $PSHOME 'powershell.exe'
    }

    if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) {
        throw "Не найден исполняемый файл PowerShell: $engine"
    }

    & $engine -NoProfile -ExecutionPolicy Bypass -File $localScriptPath

    $exitCode = $LASTEXITCODE

    if ($null -ne $exitCode -and $exitCode -ne 0) {
        throw "Основной скрипт завершился с кодом ошибки $exitCode."
    }
}
catch {
    Write-Host ''
    Write-Failure "Ошибка установки: $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
