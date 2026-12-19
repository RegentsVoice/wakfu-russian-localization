$ErrorActionPreference = 'Stop'
$repo = 'RegentsVoice/wakfu-russian-localization'
$base = "https://raw.githubusercontent.com/$repo/main"
$requestId = [guid]::NewGuid().ToString('N')
$local = Join-Path $env:LOCALAPPDATA 'WakfuRuLocalization'
$BackupPrefix = 'WAKFU_Russian_backup'
$StateFileName = '.wakfu-russian-state.json'
$files = @(
    'script.ps1',
    'app/contents/i18n/texts_en.properties',
    'app/contents/gui_jar/theme/fonts/asul.ttf',
    'app/contents/gui_jar/theme/fonts/asulb.ttf',
    'app/contents/gui_jar/theme/fonts/bagnard.ttf',
    'app/contents/gui_jar/theme/fonts/coprgtb.ttf',
    'app/contents/gui_jar/theme/fonts/coprgtl.ttf',
    'app/contents/gui_jar/theme/fonts/fondamento.ttf',
    'app/version'
)

function Write-Status {
    param([ValidateSet('Info','OK','Warning','Error','Step')][string]$Kind, [string]$Message)
    $colors = @{ Info = 'Gray'; OK = 'Green'; Warning = 'Yellow'; Error = 'Red'; Step = 'Cyan' }
    Write-Host ("[{0}] {1}" -f $Kind, $Message) -ForegroundColor ($colors[$Kind])
}

function Find-LegacyBackup {
    param([string]$Root)

    $candidate = Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -eq $BackupPrefix -or $_.Name -like ($BackupPrefix + '_*')
        } |
        Sort-Object Name -Descending |
        Where-Object {
            (Test-Path -LiteralPath (Join-Path $_.FullName 'i18n_en.jar')) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName 'gui.jar')) -and
            -not (Test-Path -LiteralPath (Join-Path $_.FullName '.incomplete')) -and
            -not (Test-Path -LiteralPath (Join-Path $_.FullName '.restored'))
        } |
        Select-Object -First 1

    if ($candidate) {
        return $candidate.FullName
    }
    return $null
}

function Test-WakfuGameRoot([string]$Candidate) {
    if ([string]::IsNullOrWhiteSpace($Candidate)) {
        return $false
    }

    try {
        $candidatePath = [System.IO.Path]::GetFullPath($Candidate.Trim('"'))
        return (
            (Test-Path -LiteralPath (Join-Path $candidatePath 'contents\i18n\i18n_en.jar') -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $candidatePath 'contents\gui_jar\gui.jar') -PathType Leaf)
        )
    }
    catch {
        return $false
    }
}

function Find-WakfuGamePath {
    $candidates = New-Object System.Collections.Generic.List[string]

    $uninstallKeys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )

    foreach ($key in $uninstallKeys) {
        Get-ItemProperty -Path $key -ErrorAction SilentlyContinue | ForEach-Object {
            $dn = $_.PSObject.Properties['DisplayName']
            $displayName = if ($dn) { [string]$dn.Value } else { '' }

            if ($displayName -match 'WAKFU') {
                $il = $_.PSObject.Properties['InstallLocation']
                if ($il -and $il.Value) {
                    $candidates.Add([string]$il.Value)
                }

                $di = $_.PSObject.Properties['DisplayIcon']
                if ($di -and $di.Value) {
                    $iconPath = ([string]$di.Value -replace ',\s*\d+$', '').Trim('"')
                    if ($iconPath -and (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
                        $candidates.Add((Split-Path -Parent $iconPath))
                    }
                }
            }
        }
    }

    $roots = @(
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)},
        $env:LOCALAPPDATA,
        $env:APPDATA,
        $env:USERPROFILE,
        'C:\Games',
        'D:\Games',
        'C:\Ankama',
        'D:\Ankama'
    ) | Where-Object {
        $_ -and (Test-Path -LiteralPath $_ -PathType Container)
    }

    foreach ($root in $roots) {
        foreach ($relative in @(
            'Wakfu',
            'WAKFU',
            'Ankama\Wakfu',
            'Ankama\WAKFU',
            'Ankama\Launcher\Wakfu',
            'Wakfu\game'
        )) {
            $candidates.Add((Join-Path $root $relative))
        }
    }

    $steamRoots = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Steam'),
        (Join-Path $env:ProgramFiles 'Steam')
    )
    $steamRegistry = Get-ItemProperty -LiteralPath 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($steamRegistry -and $steamRegistry.PSObject.Properties['SteamPath']) {
        $steamRoots += [string]$steamRegistry.SteamPath
    }
    $libraries = @($steamRoots)
    foreach ($steamRoot in $steamRoots) {
        $libraryFile = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $libraryFile -PathType Leaf) {
            $vdf = Get-Content -LiteralPath $libraryFile -Raw
            foreach ($match in [regex]::Matches($vdf, '"path"\s*"([^"]+)"')) {
                $libraries += $match.Groups[1].Value.Replace('\\', '\')
            }
        }
    }
    foreach ($library in $libraries) {
        if ($library) { $candidates.Add((Join-Path $library 'steamapps\common\Wakfu')) }
    }

    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $valid = @(
        $candidates |
        Where-Object { Test-WakfuGameRoot $_ } |
        ForEach-Object { [System.IO.Path]::GetFullPath($_.Trim('"')).TrimEnd([char]'\') } |
        Where-Object { $seen.Add($_) }
    )

    if ($valid.Count -eq 1) {
        return $valid[0]
    }

    if ($valid.Count -gt 1) {
        Write-Status Warning 'Найдено несколько установок WAKFU'

        for ($i = 0; $i -lt $valid.Count; $i++) {
            Write-Host ("{0}. {1}" -f ($i + 1), $valid[$i])
        }

        $answer = Read-Host 'Выберите номер установки'
        $number = 0

        if ([int]::TryParse($answer, [ref]$number) -and
            $number -ge 1 -and $number -le $valid.Count) {
            return $valid[$number - 1]
        }

        throw 'Не выбран корректный путь к игре.'
    }

    return $null
}

function Read-InstallState([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $state = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($property in @('BackupDirectory','TextsFileExisted','FontsDirExisted')) {
            if ($state.PSObject.Properties.Name -notcontains $property) { throw "Отсутствует поле $property" }
        }
        return $state
    }
    catch { throw "Файл состояния повреждён: $Path. Сохраните резервные копии перед ручной проверкой." }
}



function Get-RemoteVersion {
    try {
        $ProgressPreference = 'SilentlyContinue'
        $response = Invoke-WebRequest -Uri "$base/app/version?request=$requestId" -UseBasicParsing -TimeoutSec 15
        $content = $response.Content
        if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
        $value = ([string]$content).Trim().TrimStart([char]0xFEFF)
        $null = [version]$value
        return $value
    }
    catch { return $null }
}

function Get-LocalVersion {
    $path = Join-Path $local 'app\version'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8).Trim().TrimStart([char]0xFEFF)
}

function Clear-LocalPackage {
    $expected = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'WakfuRuLocalization')).TrimEnd('\')
    $actual = [IO.Path]::GetFullPath($local).TrimEnd('\')
    if (-not [string]::Equals($actual, $expected, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Некорректный путь к временной папке.'
    }
    if (Test-Path -LiteralPath $actual) {
        $item = Get-Item -LiteralPath $actual -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Временная папка является ссылкой. Очистка пропущена.'
        }
        Remove-Item -LiteralPath $actual -Recurse -Force -ErrorAction Stop
    }
    if (Test-Path -LiteralPath $actual) { throw 'Не удалось очистить временную папку.' }
}

function Test-LocalPackage {
    if (Test-Path -LiteralPath (Join-Path $local '.updating')) { return $false }
    foreach ($file in $files) {
        if (-not (Test-Path -LiteralPath (Join-Path $local $file) -PathType Leaf)) { return $false }
    }
    return $true
}

function Test-ActionScript {
    $path = Join-Path $local 'script.ps1'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    try {
        $tokens = $null
        $errors = $null
        $source = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
        return ($errors.Count -eq 0 -and $ast.ParamBlock.Parameters.Name.VariablePath.UserPath -contains 'Action')
    }
    catch { return $false }
}

function Get-PackageFiles {
    param([string[]]$Names, [string]$ExpectedVersion, [switch]$ScriptOnly)
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('WakfuRuLocalization_' + [guid]::NewGuid().ToString('N'))
    $marker = Join-Path $local '.updating'
    try {
        New-Item -ItemType Directory -Path $temp -Force | Out-Null
        for ($i = 0; $i -lt $Names.Count; $i++) {
            $file = $Names[$i]
            Write-Progress -Id 1 -Activity 'Загрузка файлов' -Status $file -PercentComplete ([int](100 * $i / $Names.Count))
            $destination = Join-Path $temp $file
            New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
            & {
                $ProgressPreference = 'SilentlyContinue'
                Invoke-WebRequest -Uri "$base/${file}?request=$requestId" -OutFile $destination -UseBasicParsing -TimeoutSec 60
            }
        }
        if (-not $ScriptOnly -and $ExpectedVersion) {
            $version = (Get-Content -LiteralPath (Join-Path $temp 'app\version') -Raw -Encoding UTF8).Trim().TrimStart([char]0xFEFF)
            if ($version -ne $ExpectedVersion) { throw 'Версия пакета изменилась во время загрузки. Повторите запуск.' }
        }
        New-Item -ItemType Directory -Path $local -Force | Out-Null
        if (-not $ScriptOnly) { New-Item -ItemType File -Path $marker -Force | Out-Null }
        for ($i = 0; $i -lt $Names.Count; $i++) {
            $file = $Names[$i]
            Write-Progress -Id 1 -Activity 'Сохранение файлов' -Status $file -PercentComplete ([int](100 * $i / $Names.Count))
            $destination = Join-Path $local $file
            New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $temp $file) -Destination $destination -Force
        }
        if (-not $ScriptOnly) { Remove-Item -LiteralPath $marker -Force }
    }
    finally {
        Write-Progress -Id 1 -Activity 'Загрузка файлов' -Completed
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

try {
    Clear-LocalPackage
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Write-Host '============================================' -ForegroundColor DarkCyan
    Write-Host ' WAKFU Russian Community Localization' -ForegroundColor Cyan
    Write-Host '============================================' -ForegroundColor DarkCyan
    Write-Status Step 'Проверка установки WAKFU'
    $game = Find-WakfuGamePath
    if (-not $game) {
        Write-Status Warning 'Игра автоматически не найдена.'
        $game = Read-Host 'Укажите корневую папку WAKFU или нажмите Enter для выхода'
        if ([string]::IsNullOrWhiteSpace($game)) { return }
        if (-not (Test-WakfuGameRoot $game)) { throw 'Указанная папка не содержит клиент WAKFU.' }
    }
    $game = [IO.Path]::GetFullPath($game.Trim('"'))
    $distribution = if ($game -match '\\steamapps\\common\\') { 'Steam' } else { 'Ankama / вручную' }
    Write-Status OK "WAKFU найдена ($distribution)"
    Write-Status Info "Путь: $game"
    $state = Read-InstallState (Join-Path $game $StateFileName)
    $installed = [bool]$state
    if (-not $installed) { $installed = [bool](Find-LegacyBackup $game) }
    $installedVersion = if ($state -and $state.PSObject.Properties.Name -contains 'Version') { [string]$state.Version } else { $null }
    $remoteVersion = Get-RemoteVersion
    $localVersion = Get-LocalVersion
    $update = $false
    if ($installed -and $remoteVersion) {
        if (-not $installedVersion) { $update = $true }
        else {
            try { $update = [version]$remoteVersion -gt [version]$installedVersion } catch { $update = $false }
        }
    }
    if ($installed) {
        Write-Status OK 'Русификатор установлен.'
        Write-Status Info "Установленная версия: $(if ($installedVersion) { $installedVersion } else { 'неизвестна' })"
    }
    else { Write-Status Info 'Русификатор не установлен.' }
    if ($remoteVersion) {
        Write-Status Info "Версия на GitHub: $remoteVersion"
        if ($update) { Write-Status Warning 'Доступно обновление.' }
        elseif ($installed -and $installedVersion) { Write-Status Info 'Обновление не требуется.' }
    }
    else { Write-Status Warning 'Не удалось проверить версию на GitHub.' }
    $action = if (-not $installed) { 'Install' } elseif ($update) { 'Install' } else { 'Restore' }
    $label = if (-not $installed) { 'Установить русификатор' } elseif ($update) { 'Обновить русификатор' } else { 'Восстановить оригиналы' }
    $default = if ($action -eq 'Restore') { '0' } else { '1' }
    Write-Host ''
    Write-Host "  1. $label"
    Write-Host '  0. Выход'
    $choice = Read-Host "Выберите действие [$default]"
    if ([string]::IsNullOrWhiteSpace($choice)) { $choice = $default }
    if ($choice.Trim() -eq '0') { return }
    if ($choice.Trim() -ne '1') { throw 'Неизвестный пункт меню.' }
    if ($action -eq 'Install') {
        $needsPackage = -not (Test-LocalPackage)
        if ($remoteVersion -and $localVersion -ne $remoteVersion) { $needsPackage = $true }
        if ($needsPackage) {
            if (-not $remoteVersion) { throw 'Пакет отсутствует или неполон. Проверьте подключение к GitHub.' }
            Get-PackageFiles -Names $files -ExpectedVersion $remoteVersion
        }
        elseif ($remoteVersion) { Get-PackageFiles -Names @('script.ps1') -ScriptOnly }
    }
    else {
        $canRestore = Test-ActionScript
        if ($remoteVersion) {
            Get-PackageFiles -Names @('script.ps1') -ScriptOnly
        }
        elseif (-not $canRestore -or (Test-Path -LiteralPath (Join-Path $local '.updating'))) {
            throw 'Для восстановления нужен обновлённый скрипт. Проверьте подключение к GitHub.'
        }
    }
    $engine = if ($PSVersionTable.PSEdition -eq 'Core') { (Get-Process -Id $PID).Path } else { Join-Path $PSHOME 'powershell.exe' }
    & $engine -NoProfile -ExecutionPolicy Bypass -File (Join-Path $local 'script.ps1') -GamePath $game -Action $action
    if ($LASTEXITCODE -ne 0) { throw "Установщик завершился с кодом $LASTEXITCODE." }
}
catch {
    Write-Status Error $_.Exception.Message
    throw
}
finally {
    Write-Progress -Id 1 -Activity 'Загрузка файлов' -Completed
    try { Clear-LocalPackage }
    catch { Write-Status Warning "Не удалось очистить временную папку: $local. $($_.Exception.Message)" }
}
