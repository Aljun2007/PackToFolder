# 安装“打包”右键菜单（仅当前用户，无需管理员权限）
$ErrorActionPreference = 'Stop'

# 想改菜单文字/图标时，只改这两行，然后重新运行安装
$menuLabel = '打包'
$menuIcon = '%SystemRoot%\System32\shell32.dll,3'

$source = Join-Path $PSScriptRoot 'PackToFolder.ps1'
$launcherSource = Join-Path $PSScriptRoot 'launch.vbs'
if (-not (Test-Path -LiteralPath $source)) {
    throw "找不到 PackToFolder.ps1，请确保它与本安装脚本在同一目录。"
}
if (-not (Test-Path -LiteralPath $launcherSource)) {
    throw "找不到 launch.vbs，请确保它与本安装脚本在同一目录。"
}

$installDir = Join-Path $env:LOCALAPPDATA 'PackToFolder'
New-Item -ItemType Directory -Path $installDir -Force | Out-Null
$target = Join-Path $installDir 'PackToFolder.ps1'
$launcher = Join-Path $installDir 'launch.vbs'
Copy-Item -LiteralPath $source -Destination $target -Force
Copy-Item -LiteralPath $launcherSource -Destination $launcher -Force

$wscriptExe = Join-Path $env:SystemRoot 'System32\wscript.exe'
$command = '"' + $wscriptExe + '" //nologo "' + $launcher + '"'

$root = [Microsoft.Win32.Registry]::CurrentUser
$keyPaths = @(
    'Software\Classes\*\shell\PackToFolder',
    'Software\Classes\lnkfile\shell\PackToFolder',
    'Software\Classes\Directory\shell\PackToFolder',
    'Software\Classes\AllFilesystemObjects\shell\PackToFolder'
)

foreach ($keyPath in $keyPaths) {
    $existing = $root.OpenSubKey($keyPath)
    if ($existing) {
        $existing.Close()
        $root.DeleteSubKeyTree($keyPath, $false)
    }

    $key = $root.CreateSubKey($keyPath)
    $key.SetValue('', $menuLabel)
    $key.SetValue('Icon', $menuIcon)
    $key.SetValue('MultiSelectModel', 'Player')
    $commandKey = $key.CreateSubKey('command')
    $commandKey.SetValue('', $command)
    $commandKey.Close()
    $key.Close()
}

Add-Type -Namespace PackToFolder -Name NativeNotify -MemberDefinition @'
[DllImport("shell32.dll", CharSet = CharSet.Unicode)]
public static extern void SHChangeNotify(int eventId, uint flags, string item1, System.IntPtr item2);
'@
[PackToFolder.NativeNotify]::SHChangeNotify(0x08000000, 0x0000, $null, [IntPtr]::Zero)

Write-Host ''
Write-Host '安装完成。' -ForegroundColor Green
Write-Host '右键选中文件，在菜单中点击“打包”即可。' -ForegroundColor Gray
Write-Host 'Windows 11 若只看到精简菜单，请先点“显示更多选项”（或按 Shift+F10）。' -ForegroundColor DarkGray
Write-Host ''
Write-Host ('脚本位置：' + $target)
