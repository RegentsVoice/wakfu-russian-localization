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
            -ErrorAction Stop

        return $response.Content.Trim().TrimStart([char]0xFEFF)
    }
    catch {
        Write-Host "Не удалось проверить версию на GitHub: $($_.Exception.Message)" -ForegroundColor Yellow
        return $null
    }
}

try {
    if ([Net.ServicePointManager]::SecurityProtocol -band [Net.SecurityProtocolType]::Tls12) {
    }
    else {
        [Net.ServicePointManager]::SecurityProtocol = `
            [Net.ServicePointManager]::SecurityProtocol -bor `
            [Net.SecurityProtocolType]::Tls12
    }

    if (-not (Test-Path -LiteralPath $local -PathType Container)) {
        New-Item -ItemType Directory -Path $local -Force | Out-Null
    }

    $localVersionPath = Join-Path $local 'app\version'
    $localScriptPath = Join-Path $local 'script.ps1'

    $localVersion = $null

    if (Test-Path -LiteralPath $localVersionPath -PathType Leaf) {
        $localVersion = (Get-Content -LiteralPath $localVersionPath -Raw).Trim()
    }

    $haveScript = Test-Path -LiteralPath $localScriptPath -PathType Leaf

    Write-Info 'Проверка обновлений...'

    $remoteVersion = Get-RemoteVersion

    $needFetch = (
        (-not $haveScript) -or
        ($remoteVersion -and ($remoteVersion -ne $localVersion))
    )

    if ($needFetch) {

        $label = if ($remoteVersion) {
            "версии $remoteVersion"
        }
        else {
            'пакета'
        }

        Write-Info "Загрузка $label ($($files.Count) файлов)..."
        
        New-Item -ItemType Directory -Path $temp -Force | Out-Null

        $downloaded = 0

        foreach ($file in $files) {

            $source = "$base/$file"
            $destination = Join-Path $temp ($file -replace '/', '\')

            $directory = Split-Path -Parent $destination

            if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
                New-Item -ItemType Directory -Path $directory -Force | Out-Null
            }

            Invoke-WebRequest `
                -Uri $source `
                -OutFile $destination `
                -UseBasicParsing `
                -ErrorAction Stop

            if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) {
                throw "Файл не был загружен: $file"
            }

            $downloaded++

            Write-Host "[$downloaded/$($files.Count)] $file" -ForegroundColor Gray
        }

        foreach ($required in @('script.ps1', 'app\version')) {
            $path = Join-Path $temp $required

            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                throw "Отсутствует обязательный файл: $required"
            }
        }

        $stagedVersion = (
            Get-Content -LiteralPath (Join-Path $temp 'app\version') -Raw
        ).Trim()

        if ($remoteVersion -and $stagedVersion -ne $remoteVersion) {
            throw 'Версия загруженного пакета не совпадает с версией GitHub.'
        }

        foreach ($file in $files) {

            $source = Join-Path $temp ($file -replace '/', '\')
            $destination = Join-Path $local ($file -replace '/', '\')

            $directory = Split-Path -Parent $destination

            if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
                New-Item -ItemType Directory -Path $directory -Force | Out-Null
            }

            Copy-Item -LiteralPath $source -Destination $destination -Force
        }

        Write-Success "Пакет успешно обновлён до версии $stagedVersion."
    }
    else {
        if ($remoteVersion) {
            Write-Success "Локальная версия $localVersion актуальна."
        }
        else {
            Write-Host 'Используется установленная локальная версия.' -ForegroundColor Yellow
        }
    }

    if (-not (Test-Path -LiteralPath $localScriptPath -PathType Leaf)) {
        throw 'Не найден основной файл script.ps1.'
    }

    Write-Info 'Запуск Wakfu Russian Localization...'

    # Запускаем через тот же движок PowerShell, что и установщик.
    $engine = if ($PSVersionTable.PSEdition -eq 'Core') {
        Join-Path $PSHOME 'pwsh.exe'
    }
    else {
        Join-Path $PSHOME 'powershell.exe'
    }

    & $engine -NoProfile -ExecutionPolicy Bypass -File $localScriptPath

    $exitCode = $LASTEXITCODE

    if ($exitCode -ne 0) {
        Write-Failure "Основной скрипт завершился с ошибкой (код $exitCode)."
    }
}
catch {
    Write-Failure "Ошибка установки: $($_.Exception.Message)"
}
finally {
    # Удаляем временные файлы.
    if (Test-Path -LiteralPath $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
