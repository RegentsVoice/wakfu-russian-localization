[CmdletBinding()]
param(
    [string]$GamePath,
    [ValidateSet('Install','Restore')][string]$Action
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ProductName = 'WAKFU Russian Community Localization'
$StateFileName = '.wakfu-russian-state.json'
$BackupPrefix = 'WAKFU_Russian_backup'
$FontNames = @('asul.ttf', 'asulb.ttf', 'bagnard.ttf', 'coprgtb.ttf', 'coprgtl.ttf', 'fondamento.ttf')

function Write-Status {
    param([ValidateSet('Info','OK','Warning','Error','Step')][string]$Kind, [string]$Message)
    $colors = @{ Info = 'Gray'; OK = 'Green'; Warning = 'Yellow'; Error = 'Red'; Step = 'Cyan' }
    Write-Host ("[{0}] {1}" -f $Kind, $Message) -ForegroundColor $colors[$Kind]
}

function Write-OperationProgress {
    param([string]$Status, [int]$Percent)
    Write-Progress -Id 2 -Activity 'WAKFU Russian Community Localization' -Status $Status -PercentComplete $Percent
}

function Get-FileHashHex([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Get-PackageVersion([string]$PackageRoot) {
    $file = Join-Path $PackageRoot 'app\version'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    return (Get-Content -LiteralPath $file -Raw -Encoding UTF8).Trim()
}

function Get-ZipHashes {
    param([string]$ArchivePath, [string[]]$Names)
    $hashes = @{}
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        foreach ($name in $Names) {
            $entry = $archive.GetEntry($name)
            if ($null -eq $entry) { continue }
            $stream = $entry.Open()
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $hashes[$name] = ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '') }
            finally { $stream.Dispose(); $sha.Dispose() }
        }
    }
    finally { $archive.Dispose() }
    return $hashes
}

function Set-ZipEntries {
    param([string]$ArchivePath, [hashtable]$Entries)
    $archive = [System.IO.Compression.ZipFile]::Open($ArchivePath, [System.IO.Compression.ZipArchiveMode]::Update)
    try {
        foreach ($name in $Entries.Keys) {
            $old = $archive.GetEntry($name)
            if ($null -ne $old) { $old.Delete() }
            $entry = $archive.CreateEntry($name, [System.IO.Compression.CompressionLevel]::Optimal)
            $inputStream = [System.IO.File]::OpenRead($Entries[$name])
            try {
                $outputStream = $entry.Open()
                try { $inputStream.CopyTo($outputStream) }
                finally { $outputStream.Dispose() }
            }
            finally { $inputStream.Dispose() }
        }
    }
    finally { $archive.Dispose() }
}

function Get-InstallPaths {
    param([string]$Root)
    return @{
        Root = $Root
        I18nJar = (Join-Path $Root 'contents\i18n\i18n_en.jar')
        GuiJar = (Join-Path $Root 'contents\gui_jar\gui.jar')
        Texts = (Join-Path $Root 'contents\i18n\texts_en.properties')
        FontsDir = (Join-Path $Root 'contents\gui_jar\theme\fonts')
        StateFile = (Join-Path $Root $StateFileName)
    }
}

function Test-RussianInstalled {
    param([hashtable]$Paths, [string]$SourceTexts, [string]$SourceFonts)
    if (-not (Test-Path -LiteralPath $Paths.I18nJar -PathType Leaf) -or
        -not (Test-Path -LiteralPath $Paths.GuiJar -PathType Leaf)) { return $false }
    try { return (Test-InstalledHashes $Paths $SourceTexts $SourceFonts) }
    catch { return $false }
}

function Test-InstalledHashes {
    param([hashtable]$Paths, [string]$SourceTexts, [string]$SourceFonts)
    $textHash = Get-FileHashHex $SourceTexts
    if ((Get-FileHashHex $Paths.Texts) -ne $textHash) { return $false }
    $texts = Get-ZipHashes $Paths.I18nJar @('texts_en.properties')
    if ($texts['texts_en.properties'] -ne $textHash) { return $false }
    $names = @($FontNames | ForEach-Object { "theme/fonts/$_" })
    $hashes = Get-ZipHashes $Paths.GuiJar $names
    foreach ($font in $FontNames) {
        $expected = Get-FileHashHex (Join-Path $SourceFonts $font)
        if (-not $expected -or $hashes["theme/fonts/$font"] -ne $expected -or
            (Get-FileHashHex (Join-Path $Paths.FontsDir $font)) -ne $expected) { return $false }
    }
    return $true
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

function Test-WakfuProcess {
    param($Process, [string]$GameRoot)
    $root = [System.IO.Path]::GetFullPath($GameRoot).TrimEnd('\') + '\'
    $name = [string]$Process.Name
    if ($name -match '^wakfu(?:[-_ ]?launcher|client)?(?:\.exe)?$') { return $true }
    if ($name -notmatch '^javaw?(?:\.exe)?$') { return $false }
    $exe = [string]$Process.ExecutablePath
    $cmd = [string]$Process.CommandLine
    return [bool](
        ($exe -and $exe.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) -or
        ($cmd -and ($cmd.IndexOf($root, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $cmd -match '\b(?:com\.ankama\.wakfu|wakfu(?:client)?\.jar)\b'))
    )
}

function Assert-WakfuIsClosed([string]$GameRoot) {

    $running = @()

    try {
        $processes = Get-CimInstance -ClassName Win32_Process -ErrorAction Stop

        foreach ($proc in $processes) {
            if (Test-WakfuProcess $proc $GameRoot) {
                $running += [string]$proc.Name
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

function Assert-BackupDirectory {
    param([string]$Root, [string]$BackupDir)
    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
    $full = [System.IO.Path]::GetFullPath($BackupDir).TrimEnd('\')
    $parent = [System.IO.Path]::GetDirectoryName($full)
    $name = [System.IO.Path]::GetFileName($full)
    if (-not [string]::Equals($parent, $rootFull, [StringComparison]::OrdinalIgnoreCase) -or
        $name -notmatch '^WAKFU_Russian_backup(?:_[A-Za-z0-9_-]+)?$' -or
        -not (Test-Path -LiteralPath $full -PathType Container)) {
        throw 'Путь резервной копии недопустим или папка отсутствует.'
    }
    $item = Get-Item -LiteralPath $full -Force
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'Резервная папка является ссылкой. Операция остановлена.'
    }
    if (Test-Path -LiteralPath (Join-Path $full '.incomplete')) { throw 'Резервная копия не завершена.' }
    foreach ($file in @('i18n_en.jar','gui.jar')) {
        $path = Join-Path $full $file
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "В резервной копии отсутствует $file." }
        $entry = Get-Item -LiteralPath $path -Force
        if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Резервный файл является ссылкой.' }
    }
    return $full
}

function Remove-OriginalBackup {
    param([string]$Root, [string]$BackupDir)
    $dir = Assert-BackupDirectory $Root $BackupDir
    $pending = New-Object System.Collections.Generic.Stack[string]
    $pending.Push($dir)
    while ($pending.Count -gt 0) {
        $current = $pending.Pop()
        foreach ($entry in Get-ChildItem -LiteralPath $current -Force -ErrorAction Stop) {
            if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw 'Резервная папка содержит ссылку. Удаление остановлено.'
            }
            if ($entry.PSIsContainer) { $pending.Push($entry.FullName) }
        }
    }
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
}

function New-OriginalBackup([hashtable]$Paths) {
    $dir = Join-Path $Paths.Root $BackupPrefix
    if (Test-Path -LiteralPath $dir) {
        if (Test-Path -LiteralPath (Join-Path $dir '.restored') -PathType Leaf) {
            Remove-OriginalBackup $Paths.Root $dir
        }
        else { throw "Резервная папка уже существует: $dir. Она сохранена." }
    }
    New-Item -ItemType Directory -Path $dir | Out-Null
    New-Item -ItemType File -Path (Join-Path $dir '.incomplete') | Out-Null
    Copy-Item -LiteralPath $Paths.I18nJar -Destination (Join-Path $dir 'i18n_en.jar')
    Copy-Item -LiteralPath $Paths.GuiJar -Destination (Join-Path $dir 'gui.jar')
    $textsExisted = Test-Path -LiteralPath $Paths.Texts -PathType Leaf
    $fontsExisted = Test-Path -LiteralPath $Paths.FontsDir -PathType Container
    if ($textsExisted) { Copy-Item -LiteralPath $Paths.Texts -Destination (Join-Path $dir 'texts_en.properties') }
    if ($fontsExisted) { Copy-Item -LiteralPath $Paths.FontsDir -Destination (Join-Path $dir 'fonts') -Recurse }
    Remove-Item -LiteralPath (Join-Path $dir '.incomplete') -Force
    return @{ BackupDirectory = $dir; TextsFileExisted = $textsExisted; FontsDirExisted = $fontsExisted }
}

function Save-InstallState {
    param([hashtable]$Paths, $Backup, [string]$Version)
    [ordered]@{
        Product = $ProductName
        Version = $Version
        InstalledAt = (Get-Date).ToString('o')
        BackupDirectory = $Backup.BackupDirectory
        TextsFileExisted = [bool]$Backup.TextsFileExisted
        FontsDirExisted = [bool]$Backup.FontsDirExisted
    } | ConvertTo-Json | Set-Content -LiteralPath $Paths.StateFile -Encoding UTF8
}

function Invoke-FileTransaction {
    param([hashtable]$Paths, [scriptblock]$Action)
    $targets = @($Paths.I18nJar, $Paths.GuiJar, $Paths.Texts, $Paths.StateFile)
    $targets += @($FontNames | ForEach-Object { Join-Path $Paths.FontsDir $_ })
    $temp = Join-Path $Paths.Root ('.wakfu-transaction-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp | Out-Null
    $snapshots = @{}
    $started = $false
    $keep = $false
    try {
        for ($i = 0; $i -lt $targets.Count; $i++) {
            $target = $targets[$i]
            if (Test-Path -LiteralPath $target -PathType Leaf) {
                $copy = Join-Path $temp ([string]$i)
                Copy-Item -LiteralPath $target -Destination $copy
                $snapshots[$target] = $copy
            }
            else { $snapshots[$target] = $null }
        }
        $snapshots | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $temp 'manifest.json') -Encoding UTF8
        $started = $true
        & $Action
    }
    catch {
        $failure = $_
        if ($started) {
            Write-Status Warning 'Операция прервана. Возвращаем файлы к предыдущему состоянию.'
            foreach ($target in $targets) {
                try {
                    if ($snapshots[$target]) {
                        New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
                        Copy-Item -LiteralPath $snapshots[$target] -Destination $target -Force
                    }
                    elseif (Test-Path -LiteralPath $target -PathType Leaf) {
                        Remove-Item -LiteralPath $target -Force
                    }
                }
                catch { $keep = $true; Write-Status Error "Не удалось восстановить: $target" }
            }
            if ($keep) { Write-Status Warning "Копии для ручного восстановления сохранены в $temp" }
        }
        throw $failure
    }
    finally {
        if (-not $keep) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Restore-OriginalFiles {
    param([hashtable]$Paths, $Backup)
    $dir = Assert-BackupDirectory $Paths.Root $Backup.BackupDirectory
    if ($Backup.FontsDirExisted -and -not (Test-Path -LiteralPath (Join-Path $dir 'fonts') -PathType Container)) {
        throw 'В резервной копии отсутствует папка исходных шрифтов.'
    }
    Copy-Item -LiteralPath (Join-Path $dir 'i18n_en.jar') -Destination $Paths.I18nJar -Force
    Copy-Item -LiteralPath (Join-Path $dir 'gui.jar') -Destination $Paths.GuiJar -Force
    $textBackup = Join-Path $dir 'texts_en.properties'
    if ($Backup.TextsFileExisted) {
        if (-not (Test-Path -LiteralPath $textBackup -PathType Leaf)) { throw 'В копии отсутствует исходный файл текста.' }
        Copy-Item -LiteralPath $textBackup -Destination $Paths.Texts -Force
    }
    else { Remove-Item -LiteralPath $Paths.Texts -Force -ErrorAction SilentlyContinue }
    foreach ($font in $FontNames) {
        $source = Join-Path (Join-Path $dir 'fonts') $font
        $target = Join-Path $Paths.FontsDir $font
        if ($Backup.FontsDirExisted -and (Test-Path -LiteralPath $source -PathType Leaf)) {
            New-Item -ItemType Directory -Path $Paths.FontsDir -Force | Out-Null
            Copy-Item -LiteralPath $source -Destination $target -Force
        }
        else { Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue }
    }
    if (-not $Backup.FontsDirExisted -and (Test-Path -LiteralPath $Paths.FontsDir -PathType Container) -and
        @(Get-ChildItem -LiteralPath $Paths.FontsDir -Force).Count -eq 0) {
        Remove-Item -LiteralPath $Paths.FontsDir -Force
    }
    Remove-Item -LiteralPath $Paths.StateFile -Force -ErrorAction SilentlyContinue
}

try {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (-not $Action) {
        Write-Host '============================================' -ForegroundColor DarkCyan
        Write-Host " $ProductName" -ForegroundColor Cyan
        Write-Host '============================================' -ForegroundColor DarkCyan
    }
    $sourceContents = Join-Path $PSScriptRoot 'app\contents'
    $sourceTexts = Join-Path $sourceContents 'i18n\texts_en.properties'
    $sourceFonts = Join-Path $sourceContents 'gui_jar\theme\fonts'
    $packageVersion = Get-PackageVersion $PSScriptRoot
    if ($Action -ne 'Restore') {
        foreach ($file in @($sourceTexts) + @($FontNames | ForEach-Object { Join-Path $sourceFonts $_ })) {
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "В пакете отсутствует файл: $file" }
        }
    }
    if (-not $Action) { Write-Status Step 'Проверка установки WAKFU' }
    if ([string]::IsNullOrWhiteSpace($GamePath)) {
        $GamePath = Find-WakfuGamePath
        if (-not $GamePath) { $GamePath = Read-Host 'Укажите корневую папку WAKFU' }
    }
    $GamePath = [IO.Path]::GetFullPath($GamePath.Trim('"'))
    if (-not (Test-WakfuGameRoot $GamePath)) { throw "Папка WAKFU не распознана: $GamePath" }
    $paths = Get-InstallPaths $GamePath
    $state = Read-InstallState $paths.StateFile
    if ($Action) {
        $installed = if ($Action -eq 'Install') { Test-RussianInstalled $paths $sourceTexts $sourceFonts } else { $false }
        $choice = if ($Action -eq 'Install') { '1' } else { '2' }
    }
    else {
        $distribution = if ($GamePath -match '\\steamapps\\common\\') { 'Steam' } else { 'Ankama / вручную' }
        Write-Status OK "WAKFU найдена ($distribution)"
        Write-Status Info "Путь: $GamePath"
        $installed = [bool]$state
        if (-not $installed) { $installed = [bool](Find-LegacyBackup $GamePath) }
        $installedVersion = if ($state -and $state.PSObject.Properties.Name -contains 'Version') { [string]$state.Version } else { $null }
        if ($installed) {
            Write-Status OK 'Русификатор установлен.'
            Write-Status Info "Установленная версия: $(if ($installedVersion) { $installedVersion } else { 'неизвестна' })"
        }
        else { Write-Status Info 'Русификатор не установлен.' }
        $update = $false
        if ($installed -and $installedVersion -and $packageVersion) {
            try { $update = [version]$packageVersion -gt [version]$installedVersion } catch { $update = $false }
        }
        if ($installed -and $packageVersion) { Write-Status Info "Версия пакета: $packageVersion" }
        if ($update) { Write-Status Info 'Доступно обновление.' }
        elseif ($installed -and $installedVersion) { Write-Status Info 'Обновление не требуется.' }
        $label = if (-not $installed) { 'Установить русификатор' } elseif ($update) { 'Обновить русификатор' } else { 'Восстановить оригиналы' }
        Write-Host ''
        Write-Host "  1. $label"
        Write-Host '  0. Выход'
        $default = if ($installed -and -not $update) { '0' } else { '1' }
        $choice = Read-Host "Выберите действие [$default]"
        if ([string]::IsNullOrWhiteSpace($choice)) { $choice = $default }
        if ($choice.Trim() -notin @('0','1')) { throw 'Неизвестный пункт меню.' }
        if ($choice.Trim() -eq '1' -and $installed -and -not $update) { $choice = '2' }
    }
    switch ($choice.Trim()) {
        '0' { Write-Status Info 'Выход.' }
        '1' {
            Assert-WakfuIsClosed $GamePath
            Write-OperationProgress 'Проверка резервной копии' 5
            $backup = $state
            if ($backup) { $null = Assert-BackupDirectory $GamePath $backup.BackupDirectory }
            else {
                $legacy = Find-LegacyBackup $GamePath
                if ($legacy) {
                    $null = Assert-BackupDirectory $GamePath $legacy
                    $backup = @{ BackupDirectory = $legacy; TextsFileExisted = (Test-Path -LiteralPath (Join-Path $legacy 'texts_en.properties') -PathType Leaf); FontsDirExisted = (Test-Path -LiteralPath (Join-Path $legacy 'fonts') -PathType Container) }
                }
                elseif ($installed) { throw 'Перевод установлен, но резервная копия не найдена. Установка остановлена.' }
                else { $backup = New-OriginalBackup $paths }
            }
            $updating = [bool]$state -or [bool]$legacy
            $installAction = {
                Write-OperationProgress 'Установка текста' 30
                Copy-Item -LiteralPath $sourceTexts -Destination $paths.Texts -Force
                Set-ZipEntries $paths.I18nJar @{ 'texts_en.properties' = $sourceTexts }
                Write-OperationProgress 'Установка шрифтов' 55
                New-Item -ItemType Directory -Path $paths.FontsDir -Force | Out-Null
                $entries = @{}
                foreach ($font in $FontNames) {
                    $source = Join-Path $sourceFonts $font
                    Copy-Item -LiteralPath $source -Destination (Join-Path $paths.FontsDir $font) -Force
                    $entries["theme/fonts/$font"] = $source
                }
                Set-ZipEntries $paths.GuiJar $entries
                Write-OperationProgress 'Проверка результата' 85
                if (-not (Test-RussianInstalled $paths $sourceTexts $sourceFonts)) { throw 'Контрольные суммы не совпали.' }
                Save-InstallState $paths $backup $packageVersion
            }
            if ($updating) {
                try { & $installAction }
                catch {
                    $failure = $_
                    Write-Status Warning 'Обновление прервано. Восстанавливаем оригиналы из существующей копии.'
                    try {
                        Restore-OriginalFiles $paths $backup
                        Remove-OriginalBackup $GamePath $backup.BackupDirectory
                    }
                    catch { Write-Status Error "Проверьте резервную копию: $($backup.BackupDirectory)" }
                    throw $failure
                }
            }
            else { Invoke-FileTransaction $paths $installAction }
            Write-Progress -Id 2 -Activity 'WAKFU Russian Community Localization' -Completed
            Write-Status OK 'Перевод установлен.'
        }
        '2' {
            Assert-WakfuIsClosed $GamePath
            $backup = $state
            if (-not $backup) {
                $legacy = Find-LegacyBackup $GamePath
                if ($legacy) {
                    $backup = @{ BackupDirectory = $legacy; TextsFileExisted = (Test-Path -LiteralPath (Join-Path $legacy 'texts_en.properties') -PathType Leaf); FontsDirExisted = (Test-Path -LiteralPath (Join-Path $legacy 'fonts') -PathType Container) }
                }
            }
            if (-not $backup) { throw 'Резервная копия не найдена.' }
            Write-OperationProgress 'Восстановление оригиналов' 25
            Invoke-FileTransaction $paths { Restore-OriginalFiles $paths $backup }
            try { Remove-OriginalBackup $GamePath $backup.BackupDirectory }
            catch {
                Write-Status Warning "Не удалось удалить резервную копию: $($backup.BackupDirectory)"
                try { New-Item -ItemType File -Path (Join-Path $backup.BackupDirectory '.restored') -Force | Out-Null }
                catch { Write-Status Warning 'Не удалось пометить копию как восстановленную.' }
            }
            Write-Progress -Id 2 -Activity 'WAKFU Russian Community Localization' -Completed
            Write-Status OK 'Оригиналы восстановлены.'
        }
        default { Write-Status Warning 'Неизвестный пункт меню. Изменений нет.'; exit 1 }
    }
}
catch {
    Write-Status Error $_.Exception.Message
    exit 1
}
finally {
    Write-Progress -Id 2 -Activity 'WAKFU Russian Community Localization' -Completed
}
