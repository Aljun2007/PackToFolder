# 卸载“打包”右键菜单
$ErrorActionPreference = 'Stop'

$root = [Microsoft.Win32.Registry]::CurrentUser
$removed = $false
foreach ($keyPath in @('Software\Classes\*\shell\PackToFolder', 'Software\Classes\lnkfile\shell\PackToFolder', 'Software\Classes\Directory\shell\PackToFolder', 'Software\Classes\AllFilesystemObjects\shell\PackToFolder')) {
    $existing = $root.OpenSubKey($keyPath)
    if ($existing) {
        $existing.Close()
        $root.DeleteSubKeyTree($keyPath, $false)
        $removed = $true
    }
}
if ($removed) {
    Write-Host '已移除右键菜单。' -ForegroundColor Green
} else {
    Write-Host '没有找到已安装的右键菜单。' -ForegroundColor Yellow
}

$installDir = Join-Path $env:LOCALAPPDATA 'PackToFolder'
if (Test-Path -LiteralPath $installDir) {
    Remove-Item -LiteralPath $installDir -Recurse -Force
}

Add-Type -Namespace PackToFolder -Name NativeNotify -MemberDefinition @'
[DllImport("shell32.dll", CharSet = CharSet.Unicode)]
public static extern void SHChangeNotify(int eventId, uint flags, string item1, System.IntPtr item2);
'@
[PackToFolder.NativeNotify]::SHChangeNotify(0x08000000, 0x0000, $null, [IntPtr]::Zero)

Write-Host ''
Write-Host '卸载完成。' -ForegroundColor Green
