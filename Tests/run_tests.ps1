param([string]$Plugin = 'C:\ProgramData\aviutl2\Plugin\SYNC_Hand\SYNC_Hand.auf2', [string]$SnapshotDir, [string]$SnapshotPrefix)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'Win64\Tests'
$plugin = (Resolve-Path -LiteralPath $Plugin).Path
$delphi = 'C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat'
New-Item -ItemType Directory -Path $out -Force | Out-Null
if ($SnapshotDir) {
    $SnapshotDir = (New-Item -ItemType Directory -Path $SnapshotDir -Force).FullName
}
Push-Location -LiteralPath $PSScriptRoot
try {
    cmd /c ('call "{0}" && dcc64 -B -Q -$R+ -$Q+ -E"{1}" -N0"{1}" Hand_RenderTests.dpr' -f $delphi,$out)
    if ($LASTEXITCODE -ne 0) { throw 'Hand_RenderTests のビルドに失敗しました。' }
    & (Join-Path $out 'Hand_RenderTests.exe') $plugin $SnapshotDir $SnapshotPrefix
    if ($LASTEXITCODE -ne 0) { throw '手のモデルまたは AUF2 の検査に失敗しました。' }
} finally {
    Pop-Location
}
