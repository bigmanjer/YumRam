#requires -Version 5.1
# 5.21.0: one-click PC health check (what CCleaner "Health Check", Microsoft PC Manager "Health check" and Advanced
# SystemCare's one-click scan do), built from YUMRAM's own checks: protection gaps, threat check, program / driver /
# firmware updates, junk, free space, startup apps, Windows bloat, broken uninstall entries, ClamAV, open Wi-Fi,
# a restart waiting for updates and long uptime. Read-only: every line opens the page that fixes it.
# Deliberately NOT included: "registry cleaning" - it gives no measurable speed-up and is a known cause of breakage.

function New-YumHealthItem {
    param([string]$Area,[string]$Name,[string]$State,[string]$Text,[string]$Advice='',[string]$Page='',[string]$StateText='',[int]$Count=0)
    if(-not $StateText){ $StateText=switch($State){'Good'{'Good'};'Warning'{'Worth a look'};'Bad'{'Fix this'};default{'Info'}} }
    $pt=if($Page -and (Get-Command Get-YumPageTitle -ErrorAction SilentlyContinue)){ Get-YumPageTitle -Key $Page }else{ $Page }
    [pscustomobject]@{Area=$Area;Name=$Name;State=$State;StateText=$StateText;Text=$Text;Advice=$Advice;Page=$Page;ActionText=$(if($Page){'Open {0} ›' -f $pt}else{''});Count=$Count}
}

function Get-YumHealthScore {
    # 100 minus 15 per real problem and 5 per thing worth a look (a single area cannot sink the score alone).
    param([object[]]$Items)
    $bad=@($Items | Where-Object { $_.State -eq 'Bad' }).Count; $warn=@($Items | Where-Object { $_.State -eq 'Warning' }).Count
    $s=100-[math]::Min(60,15*$bad)-[math]::Min(35,5*$warn)
    $label=if($s -ge 90){'Excellent'}elseif($s -ge 75){'Good'}elseif($s -ge 55){'Needs attention'}else{'Needs care'}
    return [pscustomobject]@{Score=[int][math]::Max(0,$s);Label=$label;Bad=$bad;Warning=$warn}
}

function Test-YumRestartPending {
    foreach($k in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'){ if(Test-Path -LiteralPath $k){ return $true } }
    return $false
}

function Get-YumHealthReport {
    # Runs every check; $Progress (synchronized hashtable) gets Done/Total/Step for the progress bar. Each check is
    # isolated: one that fails becomes an Info line, never a broken report. -Offline skips the internet checks.
    param($Progress,[switch]$Offline)
    $checks=New-Object System.Collections.Generic.List[object]
    $add={ param([string]$Step,[scriptblock]$Do) $checks.Add(@{Step=$Step;Do=$Do}) }
    & $add 'Protection' {
        $c=@(Get-YumSecurityChecks); $bad=@($c | Where-Object { $_.State -eq 'Bad' }); $warn=@($c | Where-Object { $_.State -eq 'Warning' })
        if($bad.Count){ New-YumHealthItem 'Security' ('{0} protection gap{1}' -f $bad.Count,$(if($bad.Count -eq 1){''}else{'s'})) 'Bad' (($bad | ForEach-Object Name) -join ', ') 'These leave the PC open to attacks. The Security page explains each one and fixes most with one button.' 'Security' -Count $bad.Count }
        elseif($warn.Count){ New-YumHealthItem 'Security' ('{0} protection setting{1} worth a look' -f $warn.Count,$(if($warn.Count -eq 1){''}else{'s'})) 'Warning' (($warn | ForEach-Object Name) -join ', ') 'Safer if you change them; each one is explained on the Security page.' 'Security' -Count $warn.Count }
        else{ New-YumHealthItem 'Security' 'Protection is on' 'Good' ('{0} checks: antivirus, firewall, administrator prompts and more.' -f $c.Count) '' 'Security' }
    }
    & $add 'Threat check' {
        $f=@(Get-YumThreatFindings | Where-Object { $_.Severity -in 'High','Medium' })
        if($f.Count){ New-YumHealthItem 'Security' ('{0} suspicious startup item{1}' -f $f.Count,$(if($f.Count -eq 1){''}else{'s'})) $(if(@($f | Where-Object { $_.Severity -eq 'High' }).Count){'Bad'}else{'Warning'}) (($f | Select-Object -First 3 | ForEach-Object { $_.What }) -join ', ') 'Something starts from a place malware likes. Look at it on the Security page and scan it with ClamAV.' 'Security' -Count $f.Count }
        else{ New-YumHealthItem 'Security' 'Nothing suspicious starts with Windows' 'Good' 'Startup entries, tasks, services, the hosts file and browser policies look normal.' '' 'Security' }
    }
    & $add 'ClamAV' {
        $cl=Find-YumClamAv
        if($null -eq $cl){ New-YumHealthItem 'Security' 'No virus scan with ClamAV yet' 'Info' 'ClamAV (open source) is not installed.' 'Install it on the Security page for a second opinion next to your antivirus.' 'Security' 'Optional' }
        else{
            $db=Get-YumClamAvDatabaseInfo; $cs=Get-YumClamAvState; $last=$null; try{ if($cs -and $cs.PSObject.Properties['LastScan'] -and $cs.LastScan){ $last=[datetime]$cs.LastScan } }catch{}
            if(-not $db.Ready -or $db.AgeDays -gt 7){ New-YumHealthItem 'Security' 'ClamAV''s virus list is old' 'Warning' $(if($db.Ready){'Virus list {0}.' -f $db.Text}else{'No virus list yet.'}) 'Update the virus list on the Security page (or turn on the daily update).' 'Security' }
            elseif($null -eq $last -or ((Get-Date)-$last).TotalDays -gt 14){ New-YumHealthItem 'Security' 'No ClamAV scan for a while' 'Warning' $(if($last){'Last scan {0:d}.' -f $last}else{'Never scanned.'}) 'Run a Quick scan on the Security page (a few minutes).' 'Security' }
            else{ New-YumHealthItem 'Security' 'ClamAV scanned recently' 'Good' ('Last scan {0:d}: {1} found.' -f $last,$(if([int]$cs.LastScanFound){[int]$cs.LastScanFound}else{'nothing'})) '' 'Security' }
        }
    }
    if(-not $Offline){
        & $add 'Program updates' {
            $o=Get-YumOutdatedApps
            if(-not $o.Available){ New-YumHealthItem 'Updates' 'Program updates not checked' 'Info' 'winget (App Installer) is not installed.' '' 'Updates' }
            elseif(@($o.Apps).Count){ New-YumHealthItem 'Updates' ('{0} program update{1} waiting' -f @($o.Apps).Count,$(if(@($o.Apps).Count -eq 1){''}else{'s'})) $(if(@($o.Apps).Count -ge 10){'Bad'}else{'Warning'}) ((@($o.Apps) | Select-Object -First 4 | ForEach-Object Name) -join ', ') 'Old versions are how most attacks get in. Tick them on the Updates page and press Update selected.' 'Updates' -Count @($o.Apps).Count }
            else{ New-YumHealthItem 'Updates' 'Programs are up to date' 'Good' 'winget found no newer versions.' '' 'Updates' }
        }
        & $add 'Drivers and firmware' {
            $w=Get-YumWindowsUpdateOffers
            $d=@($w.Items | Where-Object { $_.Kind -in 'Driver','Firmware' })
            if(-not $w.Available){ New-YumHealthItem 'Updates' 'Driver updates not checked' 'Info' ([string]$w.Note) '' 'Updates' }
            elseif($d.Count){ New-YumHealthItem 'Updates' ('{0} driver / firmware update{1} waiting' -f $d.Count,$(if($d.Count -eq 1){''}else{'s'})) 'Warning' (($d | Select-Object -First 2 | ForEach-Object Title) -join ', ') 'From the hardware makers, through Windows Update. Install the ones you pick on the Updates page.' 'Updates' -Count $d.Count }
            else{ New-YumHealthItem 'Updates' 'Drivers are up to date' 'Good' 'Windows Update has no newer drivers or firmware for this PC.' '' 'Updates' }
        }
    }
    & $add 'Restart' {
        $up=$null; try{ $up=(Get-Date)-(Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime }catch{}
        if(Test-YumRestartPending){ New-YumHealthItem 'Windows' 'A restart is waiting to finish updates' 'Warning' 'Windows installed updates that only take effect after a restart.' 'Restart when it suits you - until then some fixes are not active.' '' }
        elseif($up -and $up.TotalDays -gt 7){ New-YumHealthItem 'Windows' ('On for {0:N0} days without a restart' -f $up.TotalDays) 'Info' 'Fast Startup keeps Windows running through shut-downs; only Restart starts fresh.' 'A restart now and then clears leaks and finishes updates.' '' 'Tip' }
    }
    & $add 'Junk files' {
        $j=@(Measure-YumDiskJunk | Where-Object { $_.Advice -eq 'Clean' -and -not $_.Locked })
        $b=[long](($j | Measure-Object Bytes -Sum).Sum)
        $txt=Format-YumBytes $b
        if($b -ge 2GB){ New-YumHealthItem 'Disk' ('{0} of junk can be cleaned' -f $txt) 'Warning' 'Temporary files and caches that rebuild themselves.' 'Clean it on the Disk cleanup page - you see every size first.' 'DiskCleanup' }
        elseif($b -ge 300MB){ New-YumHealthItem 'Disk' ('{0} of junk can be cleaned' -f $txt) 'Info' 'Temporary files and caches that rebuild themselves.' '' 'DiskCleanup' 'Optional' }
        else{ New-YumHealthItem 'Disk' 'Little junk' 'Good' ('{0} of caches and temporary files.' -f $txt) '' 'DiskCleanup' }
    }
    & $add 'Free space' {
        $sd=$env:SystemDrive; $d=[IO.DriveInfo]::new($sd); $pct=100.0*$d.AvailableFreeSpace/$d.TotalSize
        $txt=('{0:N0} GB free of {1:N0} GB on {2} ({3:N0}%)' -f ($d.AvailableFreeSpace/1GB),($d.TotalSize/1GB),$sd,$pct)
        if($pct -lt 8){ New-YumHealthItem 'Disk' 'The Windows drive is almost full' 'Bad' $txt 'Below ~10% free, Windows updates fail and the PC slows down. Clean junk, then look at What''s using my disk.' 'DiskCleanup' }
        elseif($pct -lt 15){ New-YumHealthItem 'Disk' 'The Windows drive is getting full' 'Warning' $txt 'Keep at least 15% free so updates and the page file have room.' 'DiskCleanup' }
        else{ New-YumHealthItem 'Disk' 'Enough free space' 'Good' $txt '' 'DiskCleanup' }
    }
    & $add 'Startup apps' {
        $s=@(Get-YumStartupApps | Where-Object { $_.Enabled -and [string]$_.Suggestion -match '^Turn off' })
        if($s.Count){ $mb=[int](($s | Measure-Object MemoryMB -Sum).Sum); New-YumHealthItem 'Startup' ('{0} startup app{1} safe to turn off' -f $s.Count,$(if($s.Count -eq 1){''}else{'s'})) 'Warning' ('{0}{1}' -f (($s | Select-Object -First 4 | ForEach-Object Friendly) -join ', '),$(if($mb){'  •  using {0} MB now' -f $mb}else{''})) 'They start with Windows but nothing needs them then. Turning one off is reversible.' 'Startup' }
        else{ New-YumHealthItem 'Startup' 'Startup is lean' 'Good' 'Nothing YUMRAM would turn off starts with Windows.' '' 'Startup' }
    }
    & $add 'Windows bloat' {
        $a=@(Get-YumWindowsBloatApps | Where-Object { $_.Suggest -eq 'Remove' })
        $t=@(Get-YumWindowsBloatTweakRows | Where-Object { $_.Suggest -eq 'Recommended' -and [string]$_.State -ne 'Off' -and -not ($_.Scope -eq 'Machine' -and -not (Test-YumIsElevated)) })
        if($a.Count -or $t.Count){ New-YumHealthItem 'Windows' ('{0} preinstalled app{1}, {2} ad setting{3} on' -f $a.Count,$(if($a.Count -eq 1){''}else{'s'}),$t.Count,$(if($t.Count -eq 1){''}else{'s'})) 'Info' ((@($a | ForEach-Object Name)+@($t | ForEach-Object Name) | Select-Object -First 4) -join ', ') 'Remove the apps and turn off the ads in one go on the Windows bloat page - everything can be undone.' 'WindowsBloat' 'Optional' }
        else{ New-YumHealthItem 'Windows' 'No Windows bloat left' 'Good' 'The preinstalled apps and ad settings YUMRAM knows are gone or off.' '' 'WindowsBloat' }
    }
    & $add 'Installed programs' {
        $br=@(Get-YumInstalledPrograms | Where-Object { [bool]$_.Broken })
        if($br.Count){ New-YumHealthItem 'Programs' ('{0} broken uninstall entr{1}' -f $br.Count,$(if($br.Count -eq 1){'y'}else{'ies'})) 'Info' (($br | Select-Object -First 3 | ForEach-Object Name) -join ', ') 'The program is gone but its entry stayed in the list. Clean it up on the Uninstall page.' 'Uninstaller' 'Optional' }
    }
    & $add 'Network' {
        $pl=Get-YumNetworkPlace; $tun=@(Get-YumVpnTunnels)
        if($pl.Open -and -not $tun.Count){ New-YumHealthItem 'Network' 'Open Wi-Fi without a VPN' 'Warning' ('"{0}" has no password.' -f $pl.Name) 'Anyone nearby can read unencrypted traffic. Connect your VPN.' 'Security' }
    }
    if($Progress){ $Progress.Total=$checks.Count; $Progress.Done=0 }
    $items=New-Object System.Collections.Generic.List[object]
    foreach($c in $checks){
        if($Progress){ $Progress.Step=[string]$c.Step; if($Progress['Cancel']){ break } }
        try{ foreach($r in @(& $c.Do)){ if($null -ne $r){ $items.Add($r) } } }
        catch{ $items.Add((New-YumHealthItem 'YUMRAM' ('{0}: not checked' -f $c.Step) 'Info' $_.Exception.Message)) }
        if($Progress){ $Progress.Done=[int]$Progress.Done+1 }
    }
    $score=Get-YumHealthScore -Items $items.ToArray()
    return [pscustomobject]@{Items=$items.ToArray();Score=$score.Score;Label=$score.Label;Bad=$score.Bad;Warning=$score.Warning;Checked=(Get-Date)}
}
