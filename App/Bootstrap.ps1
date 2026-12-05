#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$script:Root=Split-Path -Parent $PSScriptRoot
$modules=@('Core\TypeCache.ps1','Core\Logging.ps1','Core\Config.ps1','Core\Intelligence.ps1','Core\Native.ps1','Core\MemoryReclaim.ps1','Core\Games.ps1','Core\Safety.ps1','Core\Bloatware.ps1','Core\Scanner.ps1','Core\Telemetry.ps1','Core\Cleanup.ps1','Core\Controller.ps1','Core\ProcessGuide.ps1','Core\Purpose.ps1','Core\Startup.ps1','Core\StartupDelay.ps1','Core\CpuBalance.ps1','Core\LeakWatch.ps1','Core\Elevation.ps1','Core\Updates.ps1','Core\Report.ps1','Core\WindowsBloat.ps1','Core\Community.ps1','Core\LiveReadings.ps1','Core\Vram.ps1','Core\DiskCleanup.ps1','Core\DiskSpace.ps1','Core\Duplicates.ps1','Core\Uninstaller.ps1','Core\Security.ps1','Core\Vpn.ps1','Core\ClamAv.ps1','Core\Dns.ps1','Core\DeviceUpdates.ps1','Core\HealthCheck.ps1','UI\Dialogs.ps1','UI\Tray.ps1','UI\WindowChrome.ps1','UI\MiniBar.ps1','UI\StartupPage.ps1','UI\WindowsBloatPage.ps1','UI\DiskCleanupPage.ps1','UI\DiskSpacePage.ps1','UI\UninstallerPage.ps1','UI\SecurityPage.ps1','UI\UpdatesPage.ps1','UI\HealthPage.ps1','UI\CommunityDialog.ps1','UI\Shell.ps1','UI\Themes.ps1','UI\MainWindow.ps1')
foreach($relative in $modules){$path=Join-Path $script:Root $relative; try { Add-Content -LiteralPath (Join-Path $script:Root 'YUMRAM.log') -Value ('[{0}] Bootstrap module: {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$relative) -Encoding UTF8 } catch {}; if(-not(Test-Path -LiteralPath $path)){throw "Missing module: $path"}; . $path}

