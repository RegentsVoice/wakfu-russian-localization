[CmdletBinding()]
param(
    [string]$GamePath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ProductName = 'WAKFU Russian Community Localization'
$StateFileName = '.wakfu-russian-state.json'
$BackupPrefix = 'WAKFU_Russian_backup'
$FontNames = @(
    'asul.ttf',
    'asulb.ttf',
    'bagnard.ttf',
    'coprgtb.ttf',
    'coprgtl.ttf',
    'fondamento.ttf'
)

function Write-Step([string]$Message) {
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Get-FileHashHex([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToUpperInvariant()
}

function Get-PackageVersion {
    param([string]$PackageRoot)

    $versionFile = Join-Path $PackageRoot 'app\version'
    if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
        return $null
    }

    $text = Get-Content -LiteralPath $versionFile -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($text)) {
        return $null
    }

    return $text.Trim()
}

function Get-ZipEntryHash {
    param(
        [Parameter(Mandatory=$true)][string]$ArchivePath,
        [Parameter(Mandatory=$true)][string]$EntryName
    )

    $archive = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        $entry = $archive.Entries |
            Where-Object { $_.FullName -eq $EntryName } |
            Select-Object -First 1

        if ($null -eq $entry) {
            return $null
        }

        $stream = $entry.Open()
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hashBytes = $sha.ComputeHash($stream)
            return ([BitConverter]::ToString($hashBytes)).Replace('-', '')
        }
        finally {
            $stream.Dispose()
            $sha.Dispose()
        }
    }
    finally {
        $archive.Dispose()
    }
}

function Set-ZipFileEntry {
    param(
        [Parameter(Mandatory=$true)][string]$ArchivePath,
        [Parameter(Mandatory=$true)][string]$SourceFile,
        [Parameter(Mandatory=$true)][string]$EntryName
    )

    $fileStream = [System.IO.File]::Open(
        $ArchivePath,
        [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::ReadWrite,
        [System.IO.FileShare]::None
    )
    try {
        $zip = New-Object System.IO.Compression.ZipArchive(
            $fileStream,
            [System.IO.Compression.ZipArchiveMode]::Update,
            $false
        )
        try {
            foreach ($oldEntry in @($zip.Entries | Where-Object { $_.FullName -eq $EntryName })) {
                $oldEntry.Delete()
            }

            $newEntry = $zip.CreateEntry(
                $EntryName,
                [System.IO.Compression.CompressionLevel]::Optimal
            )
            $inputStream = [System.IO.File]::OpenRead($SourceFile)
            try {
                $outputStream = $newEntry.Open()
                try {
                    $inputStream.CopyTo($outputStream)
                }
                finally {
                    $outputStream.Dispose()
                }
            }
            finally {
                $inputStream.Dispose()
            }
        }
        finally {
            $zip.Dispose()
        }
    }
    finally {
        $fileStream.Dispose()
    }
}

function Get-InstallPaths {
    param([string]$Root)

    return @{
        Root      = $Root
        Contents  = (Join-Path $Root 'contents')
        I18nDir   = (Join-Path $Root 'contents\i18n')
        GuiDir    = (Join-Path $Root 'contents\gui_jar')
        I18nJar   = (Join-Path $Root 'contents\i18n\i18n_en.jar')
        GuiJar    = (Join-Path $Root 'contents\gui_jar\gui.jar')
        Texts     = (Join-Path $Root 'contents\i18n\texts_en.properties')
        FontsDir  = (Join-Path $Root 'contents\gui_jar\theme\fonts')
        StateFile = (Join-Path $Root $StateFileName)
    }
}

function Test-RussianInstalled {
    param(
        [hashtable]$Paths,
        [string]$SourceTexts,
        [string]$SourceFonts
    )

    if (-not (Test-Path -LiteralPath $Paths.Texts -PathType Leaf) -or
        -not (Test-Path -LiteralPath $Paths.I18nJar -PathType Leaf) -or
        -not (Test-Path -LiteralPath $Paths.GuiJar -PathType Leaf)) {
        return $false
    }

    $expectedTextsHash = Get-FileHashHex $SourceTexts
    if ((Get-FileHashHex $Paths.Texts) -ne $expectedTextsHash) {
        return $false
    }

    if ((Get-ZipEntryHash -ArchivePath $Paths.I18nJar -EntryName 'texts_en.properties') -ne $expectedTextsHash) {
        return $false
    }

    foreach ($font in $FontNames) {
        $sourceFont = Join-Path $SourceFonts $font
        $expectedFontHash = Get-FileHashHex $sourceFont
        if (-not $expectedFontHash) {
            return $false
        }

        $entryName = "theme/fonts/$font"
        if ((Get-ZipEntryHash -ArchivePath $Paths.GuiJar -EntryName $entryName) -ne $expectedFontHash) {
            return $false
        }
    }

    return $true
}

function Read-InstallState {
    param([string]$StateFile)

    if (-not (Test-Path -LiteralPath $StateFile -PathType Leaf)) {
        return $null
    }

    try {
        return (Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json)
    }
    catch {
        Write-Host "Предупреждение: файл состояния повреждён: $StateFile" -ForegroundColor Yellow
        return $null
    }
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
            (Test-Path -LiteralPath (Join-Path $_.FullName 'gui.jar'))
        } |
        Select-Object -First 1

    if ($candidate) {
        return $candidate.FullName
    }
    return $null
}

function Save-InstallState {
    param(
        [string]$StateFile,
        [string]$BackupDir,
        [bool]$TextsExisted,
        [bool]$FontsDirExisted,
        [string]$Version
    )

    $state = [ordered]@{
        Product          = $ProductName
        Version          = $Version
        InstalledAt      = (Get-Date).ToString('o')
        BackupDirectory  = $BackupDir
        TextsFileExisted = $TextsExisted
        FontsDirExisted  = $FontsDirExisted
    }

    $state | ConvertTo-Json -Depth 4 |
        Set-Content -LiteralPath $StateFile -Encoding UTF8
}

function Restore-OriginalFiles {
    param(
        [hashtable]$Paths,
        $State
    )

    $backupDir = $null
    if ($State -and $State.BackupDirectory) {
        $backupDir = [string]$State.BackupDirectory
    }
    else {
        $backupDir = Find-LegacyBackup $Paths.Root
    }

    if (-not $backupDir -or -not (Test-Path -LiteralPath $backupDir -PathType Container)) {
        throw 'Не найдена резервная копия исходных файлов. Восстановление отменено, чтобы не повредить игру.'
    }

    $backupI18n = Join-Path $backupDir 'i18n_en.jar'
    $backupGui = Join-Path $backupDir 'gui.jar'

    if (-not (Test-Path -LiteralPath $backupI18n -PathType Leaf) -or
        -not (Test-Path -LiteralPath $backupGui -PathType Leaf)) {
        throw "В резервной копии отсутствуют обязательные архивы: $backupDir"
    }

    Write-Step 'Восстановление архивов игры'
    Copy-Item -LiteralPath $backupI18n -Destination $Paths.I18nJar -Force
    Copy-Item -LiteralPath $backupGui -Destination $Paths.GuiJar -Force

    $backupTexts = Join-Path $backupDir 'texts_en.properties'
    if (Test-Path -LiteralPath $backupTexts -PathType Leaf) {
        Copy-Item -LiteralPath $backupTexts -Destination $Paths.Texts -Force
    }
    elseif ($State -and
            $State.PSObject.Properties.Name -contains 'TextsFileExisted' -and
            -not [bool]$State.TextsFileExisted) {
        Remove-Item -LiteralPath $Paths.Texts -Force -ErrorAction SilentlyContinue
    }

    $backupFonts = Join-Path $backupDir 'fonts'
    if (Test-Path -LiteralPath $backupFonts -PathType Container) {
        if (Test-Path -LiteralPath $Paths.FontsDir) {
            Remove-Item -LiteralPath $Paths.FontsDir -Recurse -Force
        }

        New-Item -ItemType Directory -Path (Split-Path -Parent $Paths.FontsDir) -Force | Out-Null
        Copy-Item -LiteralPath $backupFonts -Destination $Paths.FontsDir -Recurse -Force
    }
    elseif ($State -and
            $State.PSObject.Properties.Name -contains 'FontsDirExisted' -and
            -not [bool]$State.FontsDirExisted) {
        Remove-Item -LiteralPath $Paths.FontsDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    Remove-Item -LiteralPath $Paths.StateFile -Force -ErrorAction SilentlyContinue

    if (Test-Path -LiteralPath $backupDir -PathType Container) {
        Remove-Item -LiteralPath $backupDir -Recurse -Force
    }

    Write-Host "`nИсходные файлы восстановлены." -ForegroundColor Green
    Write-Host 'Резервная копия удалена.' -ForegroundColor Green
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
            'Wakfu\game'
        )) {
            $candidates.Add((Join-Path $root $relative))
        }
    }

    $valid = @(
        $candidates |
        Where-Object { Test-WakfuGameRoot $_ } |
        ForEach-Object { [System.IO.Path]::GetFullPath($_.Trim('"')) } |
        Select-Object -Unique
    )

    if ($valid.Count -eq 1) {
        return $valid[0]
    }

    if ($valid.Count -gt 1) {
        Write-Host "`nНайдено несколько установок WAKFU:" -ForegroundColor Yellow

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

function Assert-WakfuIsClosed([string]$GameRoot) {
    $root = [System.IO.Path]::GetFullPath($GameRoot).TrimEnd('\') + '\'

    $knownNames = @(
        'wakfu.exe',
        'wakfu',
        'wakfuclient.exe',
        'wakfuclient',
        'wakfu-launcher.exe',
        'wakfulauncher.exe'
    )

    $running = @()

    try {
        $processes = Get-CimInstance -ClassName Win32_Process -ErrorAction Stop

        foreach ($proc in $processes) {
            $name = [string]$proc.Name
            $exe = [string]$proc.ExecutablePath
            $cmd = [string]$proc.CommandLine

            $pathMatch = (
                ($exe -and $exe.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) -or
                ($cmd -and $cmd.IndexOf($root, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
            )

            if ($pathMatch -or ($knownNames -contains $name.ToLowerInvariant())) {
                $running += $name
            }
        }
    }
    catch {
        throw 'Не удалось проверить запущенные процессы Windows. Закройте WAKFU и лаунчер и повторите запуск.'
    }

    if ($running.Count -gt 0) {
        $names = ($running | Select-Object -Unique) -join ', '
        throw "Обнаружен запущенный процесс WAKFU ($names). Закройте игру и лаунчер. Файлы игры не изменены."
    }
}

try {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $packageRoot = $PSScriptRoot
    $sourceContents = Join-Path $packageRoot 'app\contents'
    $sourceTexts = Join-Path $sourceContents 'i18n\texts_en.properties'
    $sourceFonts = Join-Path $sourceContents 'gui_jar\theme\fonts'

    if (-not (Test-Path -LiteralPath $sourceTexts -PathType Leaf)) {
        throw "Не найден файл перевода: $sourceTexts`nПапка app должна находиться рядом со скриптом."
    }

    foreach ($font in $FontNames) {
        $fontPath = Join-Path $sourceFonts $font
        if (-not (Test-Path -LiteralPath $fontPath -PathType Leaf)) {
            throw "Не найден файл шрифта: $fontPath"
        }
    }

    $packageVersion = Get-PackageVersion -PackageRoot $packageRoot

    if ([string]::IsNullOrWhiteSpace($GamePath)) {
        Write-Step 'Поиск установленной игры WAKFU'
        $GamePath = Find-WakfuGamePath

        if ($GamePath) {
            Write-Host "Игра найдена: $GamePath" -ForegroundColor Green
        }
        else {
            Write-Host 'Автоматически найти игру не удалось.' -ForegroundColor Yellow
            Write-Host 'Укажите корневую папку, внутри которой находится каталог contents.'
            $GamePath = Read-Host 'Путь к папке WAKFU'
        }
    }

    $GamePath = [System.IO.Path]::GetFullPath($GamePath.Trim('"'))

    if (-not (Test-Path -LiteralPath $GamePath -PathType Container)) {
        throw "Папка игры не найдена: $GamePath"
    }

    $paths = Get-InstallPaths $GamePath

    foreach ($required in @($paths.I18nJar, $paths.GuiJar)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "Не найден обязательный файл игры: $required`nУкажите корневую папку клиента WAKFU."
        }
    }

    $isInstalled = Test-RussianInstalled -Paths $paths -SourceTexts $sourceTexts -SourceFonts $sourceFonts
    $state = Read-InstallState $paths.StateFile

    $installedVersion = $null
    if ($state -and ($state.PSObject.Properties.Name -contains 'Version')) {
        $raw = [string]$state.Version
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $installedVersion = $raw
        }
    }

    Write-Host ''
    Write-Host '============================================' -ForegroundColor DarkCyan
    Write-Host ' WAKFU Russian Community Localization' -ForegroundColor Cyan
    Write-Host '============================================' -ForegroundColor DarkCyan

    if ($isInstalled) {
        if ($installedVersion) {
            Write-Host "Статус: русификатор УСТАНОВЛЕН (версия $installedVersion)." -ForegroundColor Green
        }
        else {
            Write-Host 'Статус: русификатор УСТАНОВЛЕН.' -ForegroundColor Green
        }

        if ($installedVersion -and $packageVersion) {
            try {
                $instVer = [version]$installedVersion
                $pkgVer = [version]$packageVersion
                if ($pkgVer -gt $instVer) {
                    Write-Host "Доступно обновление: $installedVersion -> $packageVersion" -ForegroundColor Yellow
                }
                elseif ($pkgVer -lt $instVer) {
                    Write-Host "Установленная версия ($installedVersion) старше версии пакета ($packageVersion)." -ForegroundColor Yellow
                }
                else {
                    Write-Host 'Версия пакета совпадает с установленной.' -ForegroundColor Green
                }
            }
            catch {
                Write-Host "Не удалось сравнить версии: '$installedVersion' и '$packageVersion'." -ForegroundColor Yellow
            }
        }
        $defaultChoice = '2'
    }
    else {
        if ($installedVersion) {
            Write-Host "Статус: установлена другая версия ($installedVersion)." -ForegroundColor Yellow
            if ($packageVersion) {
                Write-Host "Доступна версия пакета: $packageVersion." -ForegroundColor DarkGray
            }
            Write-Host 'Выберите действие «1» для обновления.' -ForegroundColor Yellow
        }
        else {
            Write-Host 'Статус: русификатор не обнаружен.' -ForegroundColor Yellow
            if ($packageVersion) {
                Write-Host "Версия пакета: $packageVersion." -ForegroundColor DarkGray
            }
        }
        $defaultChoice = '1'
    }

    Write-Host ''
    Write-Host '1. Установить русификатор'
    Write-Host '2. Восстановить исходные файлы'

    $choice = Read-Host "Выберите действие [по умолчанию: $defaultChoice]"

    if ([string]::IsNullOrWhiteSpace($choice)) {
        $choice = $defaultChoice
    }

    switch ($choice.Trim()) {
        '1' {
            Assert-WakfuIsClosed -GameRoot $GamePath

            $legacyBackup = Find-LegacyBackup $GamePath
            $stateBackupDir = $null
            if ($state -and ($state.PSObject.Properties.Name -contains 'BackupDirectory')) {
                $candidate = [string]$state.BackupDirectory
                if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Container)) {
                    $stateBackupDir = $candidate
                }
            }

            $textsExisted = $false
            $fontsDirExisted = $false
            $backupDir = $null

            if ($stateBackupDir) {
                $backupDir = $stateBackupDir
                if ($state.PSObject.Properties.Name -contains 'TextsFileExisted') {
                    $textsExisted = [bool]$state.TextsFileExisted
                }
                if ($state.PSObject.Properties.Name -contains 'FontsDirExisted') {
                    $fontsDirExisted = [bool]$state.FontsDirExisted
                }
                if ($isInstalled) {
                    Write-Host 'Русификатор уже установлен. Выполняется повторная установка.' -ForegroundColor Yellow
                }
                else {
                    Write-Host 'Обнаружена предыдущая установка. Выполняется обновление.' -ForegroundColor Yellow
                }
            }
            elseif ($legacyBackup) {
                $backupDir = $legacyBackup
                $textsExisted = $true
                $fontsDirExisted = Test-Path -LiteralPath $paths.FontsDir -PathType Container
                Save-InstallState `
                    -StateFile $paths.StateFile `
                    -BackupDir $backupDir `
                    -TextsExisted $textsExisted `
                    -FontsDirExisted $fontsDirExisted `
                    -Version $packageVersion
                Write-Host 'Найдена предыдущая установка без файла состояния. Резервная копия принята.' -ForegroundColor Yellow
            }
            elseif ($isInstalled) {
                throw 'Русификатор обнаружен, но резервная копия оригиналов не найдена. Установка остановлена, чтобы не перезаписать оригиналы.'
            }
            else {
                $backupDir = Join-Path $GamePath $BackupPrefix

                if (Test-Path -LiteralPath $backupDir) {
                    throw "Резервная папка уже существует: $backupDir. Она не будет перезаписана. Сначала выполните восстановление или проверьте её содержимое."
                }

                New-Item -ItemType Directory -Path $backupDir | Out-Null

                Write-Step 'Создание резервных копий оригиналов'
                Copy-Item -LiteralPath $paths.I18nJar -Destination (Join-Path $backupDir 'i18n_en.jar')
                Copy-Item -LiteralPath $paths.GuiJar -Destination (Join-Path $backupDir 'gui.jar')

                $textsExisted = Test-Path -LiteralPath $paths.Texts -PathType Leaf
                if ($textsExisted) {
                    Copy-Item -LiteralPath $paths.Texts -Destination (Join-Path $backupDir 'texts_en.properties')
                }

                $fontsDirExisted = Test-Path -LiteralPath $paths.FontsDir -PathType Container
                if ($fontsDirExisted) {
                    Copy-Item -LiteralPath $paths.FontsDir -Destination (Join-Path $backupDir 'fonts') -Recurse
                }

                Save-InstallState `
                    -StateFile $paths.StateFile `
                    -BackupDir $backupDir `
                    -TextsExisted $textsExisted `
                    -FontsDirExisted $fontsDirExisted `
                    -Version $packageVersion
            }

            Write-Step 'Установка файла локализации'
            New-Item -ItemType Directory -Path $paths.I18nDir -Force | Out-Null
            Copy-Item -LiteralPath $sourceTexts -Destination $paths.Texts -Force
            Set-ZipFileEntry -ArchivePath $paths.I18nJar -SourceFile $sourceTexts -EntryName 'texts_en.properties'

            Write-Step 'Установка шрифтов'
            New-Item -ItemType Directory -Path $paths.FontsDir -Force | Out-Null

            foreach ($font in $FontNames) {
                $sourceFont = Join-Path $sourceFonts $font
                Copy-Item -LiteralPath $sourceFont -Destination (Join-Path $paths.FontsDir $font) -Force
                Set-ZipFileEntry -ArchivePath $paths.GuiJar -SourceFile $sourceFont -EntryName "theme/fonts/$font"
            }

            if (-not (Test-RussianInstalled -Paths $paths -SourceTexts $sourceTexts -SourceFonts $sourceFonts)) {
                throw 'Проверка после установки не пройдена. Проверьте файлы игры и резервную копию.'
            }

            Save-InstallState `
                -StateFile $paths.StateFile `
                -BackupDir $backupDir `
                -TextsExisted $textsExisted `
                -FontsDirExisted $fontsDirExisted `
                -Version $packageVersion

            Write-Host "`nРусификатор успешно установлен." -ForegroundColor Green
            if ($packageVersion) {
                Write-Host "Версия: $packageVersion" -ForegroundColor Green
            }
            Write-Host "Резервная копия оригиналов: $backupDir"
        }

        '2' {
            Assert-WakfuIsClosed -GameRoot $GamePath

            if (-not $isInstalled -and -not $state) {
                Write-Host "`nУстановленный русификатор не обнаружен. Восстанавливать нечего." -ForegroundColor Yellow
            }
            else {
                Restore-OriginalFiles -Paths $paths -State $state
            }
        }

        default {
            Write-Host 'Неизвестный пункт меню. Ничего не изменено.' -ForegroundColor Yellow
        }
    }
}
catch {
    Write-Host "`nОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Игра не должна запускаться во время установки или восстановления.'
    exit 1
}
