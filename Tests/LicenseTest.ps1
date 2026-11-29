#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.23.0: YUMRAM is GPL-3.0-or-later. The licence text is present, every source file carries the header, the
# release zip ships the licence, and the README / About page say so.
$ErrorActionPreference='Stop'
$repoRoot=Split-Path -Parent $PSScriptRoot
function Assert-That([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}

$lic=Join-Path $repoRoot 'LICENSE'
Assert-That ([IO.File]::Exists($lic)) 'LICENSE file exists.'
$lt=[IO.File]::ReadAllText($lic)
Assert-That ($lt -match 'GNU GENERAL PUBLIC LICENSE' -and $lt -match 'Version 3, 29 June 2007' -and $lt -match 'END OF TERMS AND CONDITIONS' -and $lt.Length -gt 30000) 'LICENSE is the full GNU GPL v3 text.'

$missing=@()
foreach($f in @(Get-ChildItem (Join-Path $repoRoot 'App'),(Join-Path $repoRoot 'Core'),(Join-Path $repoRoot 'UI'),(Join-Path $repoRoot 'Tools') -Filter *.ps1 -Recurse -File)+@(Get-ChildItem (Join-Path $repoRoot 'Launcher') -Filter *.cs -Recurse -File -ErrorAction SilentlyContinue)){
    $head=(Get-Content -LiteralPath $f.FullName -TotalCount 5) -join "`n"
    if($head -notmatch 'Copyright \(C\) 2026 BMJ Software' -or $head -notmatch 'SPDX: GPL-3\.0-or-later'){ $missing+=$f.Name }
}
Assert-That ($missing.Count -eq 0) ('Copyright header missing in: {0}' -f ($missing -join ', '))

Assert-That ([IO.File]::ReadAllText((Join-Path $repoRoot 'Tools\Build-Release.ps1')) -match "'CHANGELOG\.md','LICENSE'") 'The release zip ships the licence.'
$readme=[IO.File]::ReadAllText((Join-Path $repoRoot 'README.md'))
Assert-That ($readme -match '## License' -and $readme -match 'GNU General Public License v3\.0 or later' -and $readme -notmatch 'No license has been chosen') 'README states the licence.'
Assert-That ([IO.File]::ReadAllText((Join-Path $repoRoot 'UI\Xaml\About.xaml')) -match 'GNU GPL v3 or later') 'About page states the licence.'
Write-Host 'LicenseTest passed (GPL-3.0-or-later, headers in every source file, licence in the release zip).'
