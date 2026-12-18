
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

function Write-Status {
    param([ValidateSet('Info','OK','Warning','Error','Step')][string]$Kind, [string]$Message)
    $colors = @{ Info = 'Gray'; OK = 'Green'; Warning = 'Yellow'; Error = 'Red'; Step = 'Cyan' }
    Write-Host ("[{0}] {1}" -f $Kind, $Message) -ForegroundColor ($colors[$Kind])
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

    $updateMarker = Join-Path $local '.updating'
    $hasLocalPackage = -not (Test-Path -LiteralPath $updateMarker)
    foreach ($file in $files) {
        $localFile = Join-Path $local ($file -replace '/', '\')
        if (-not (Test-Path -LiteralPath $localFile -PathType Leaf)) {
            $hasLocalPackage = $false
            break
        }
    }

    $remoteVersion = Get-RemoteVersion
    if (-not $remoteVersion -and $hasLocalPackage) {
        Write-Status Warning 'GitHub недоступен. Используется локальный пакет.'
    }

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
                Write-Status Info "Доступна новая версия: $remoteVersion."
                Write-Status Step 'Загрузка обновления'
            }
            else {
                Write-Status Info "Доступна версия русификатора: $remoteVersion."
                Write-Status Step "Загрузка пакета ($($files.Count) файлов)"
            }
        }
        else {
            Write-Status Step "Загрузка пакета ($($files.Count) файлов)"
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

            Write-Status Info "[$downloaded/$($files.Count)] $file"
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

        # Publish the version last so an interrupted copy triggers a fresh download.
        $publishFiles = @($files | Where-Object { $_ -ne 'app/version' }) + @('app/version')
        New-Item -ItemType File -Path $updateMarker -Force | Out-Null
        foreach ($file in $publishFiles) {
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
        Remove-Item -LiteralPath $updateMarker -Force

        Write-Status OK "Пакет версии $stagedVersion загружен."
    }

    if (-not (Test-Path -LiteralPath $localScriptPath -PathType Leaf)) {
        throw 'Не найден основной файл script.ps1.'
    }

    Write-Host ''
    Write-Status Step 'Запуск установщика'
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
    Write-Status Error $_.Exception.Message
    throw
}
finally {
    if (Test-Path -LiteralPath $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
