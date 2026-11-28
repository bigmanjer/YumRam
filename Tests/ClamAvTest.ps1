#requires -Version 5.1
# 5.19.0 ClamAV: package filter, scan targets, a real scan with a harmless test signature (when ClamAV is installed),
# quarantine move / put back / delete - all inside a throw-away settings folder.
$ErrorActionPreference='Stop'
$repoRoot=Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'App\Bootstrap.ps1')
Initialize-YumConfig
$script:Yum.Config.Logging=$false
function Assert-That([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}
$realEngine=Join-Path $script:Yum.ConfigDirectory 'clamav\engine'
$tmp=Join-Path $env:TEMP ('yum-clam-'+[guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $tmp | Out-Null
$script:Yum.ConfigDirectory=$tmp; $script:Yum.ConfigFile=(Join-Path $tmp 'config.json')
$note='ClamAV not installed here - real scan skipped'
try{
    # 1. Only program files are unpacked from the official zip.
    foreach($k in 'clamscan.exe','freshclam.exe','libclamav.dll','certs/clamav.crt','COPYING.txt'){ Assert-That (Get-YumClamAvKeepEntry -RelativePath $k) "Keep $k" }
    foreach($k in 'clamscan.pdb','clamav.lib','include/clamav.h','UserManual/index.html','conf_examples/freshclam.conf.sample'){ Assert-That (-not (Get-YumClamAvKeepEntry -RelativePath $k)) "Skip $k" }
    $p=Get-YumClamAvPaths
    Assert-That ((Get-Content $p.Config -Raw) -match [regex]::Escape($p.Database)) 'freshclam keeps the virus list in YUMRAM''s folder.'

    # 2. Scan targets.
    $q=@(Get-YumClamScanTargets -Kind Quick)
    Assert-That (@($q | Where-Object { $_ -like '*Downloads' }).Count -ge 1 -or -not [IO.Directory]::Exists((Join-Path $env:USERPROFILE 'Downloads'))) 'Quick scan covers Downloads.'
    $f=@(Get-YumClamScanTargets -Kind Folder -Folder $tmp); Assert-That ($f.Count -eq 1 -and $f[0] -eq $tmp) 'Folder scan scans the folder.'
    Assert-That (@(Get-YumClamScanTargets -Kind Full).Count -ge 1) 'Full scan covers the fixed drives.'
    Assert-That (@(ConvertFrom-YumClamScanOutput -Lines @('C:\x\bad.exe: Win.Test.A FOUND','C:\x\ok.exe: OK')).Count -eq 1) 'ClamAV output read.'

    # 3. Real scan with a harmless custom signature (MD5 of a random file) - no real malware involved.
    $box=Join-Path $tmp 'scanme'; New-Item -ItemType Directory $box | Out-Null
    $bad=Join-Path $box 'test-detect.bin'; $bytes=New-Object byte[] 4096; (New-Object Random 42).NextBytes($bytes); [IO.File]::WriteAllBytes($bad,$bytes)
    [IO.File]::WriteAllText((Join-Path $box 'fine.txt'),'nothing here')
    if([IO.File]::Exists((Join-Path $realEngine 'clamscan.exe'))){
        Copy-Item -LiteralPath $realEngine -Destination $p.Engine -Recurse   # a copy, never a link: cleaning up must not reach the real engine
        $md5=(Get-FileHash -LiteralPath $bad -Algorithm MD5).Hash.ToLowerInvariant()
        [IO.File]::WriteAllText((Join-Path $p.Database 'yumram-test.hdb'),("{0}:{1}:YUMRAM.Test.Signature`n" -f $md5,$bytes.Length))
        $sh=[hashtable]::Synchronized(@{Files=0;Current='';Phase='';Cancel=$false;Kind='Folder';Found=[System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))})
        $sw=[Diagnostics.Stopwatch]::StartNew(); $r=Invoke-YumClamScan -Targets @($box) -Shared $sh
        Assert-That ($r.Success -and $r.Files -ge 2) ("Scan ran: exit {0}, {1} files, {2}" -f $r.Exit,$r.Files,$r.Message)
        Assert-That (@($r.Found).Count -eq 1 -and $r.Found[0].Threat -match 'YUMRAM\.Test\.Signature' -and $r.Found[0].Path -eq $bad) ("Test signature found: {0}" -f (($r.Found | ForEach-Object { $_.Path+' '+$_.Threat }) -join '; '))
        $note=('real scan: {0} files, 1 found in {1} ms' -f $r.Files,$sw.ElapsedMilliseconds)
        # 3b. 5.19.2: background jobs - a new file in the watched folder is scanned once it stops changing.
        $watch=Join-Path $tmp 'watched'; New-Item -ItemType Directory $watch | Out-Null
        $script:Yum['ClamWatchFolder']=$watch; $script:Yum.Config['ClamWatchDownloads']=$true; $script:Yum.Config['ClamAutoUpdate']=$false; $script:Yum['ClamBg']=$null; $script:Yum['ClamWatchFound']=@()
        $script:Yum.Pages=@{}
        $old=Join-Path $watch 'already-here.bin'; [IO.File]::WriteAllBytes($old,$bytes)   # was there before: not scanned
        $script:Yum['LastClamBg']=[datetime]::MinValue; Invoke-YumClamBackground
        $script:Yum.ClamBg.Since=(Get-Date).AddSeconds(-1); (Get-Item $old).LastWriteTime=(Get-Date).AddMinutes(-5)
        Start-Sleep -Milliseconds 1200
        $newbad=Join-Path $watch 'new-download.bin'; [IO.File]::WriteAllBytes($newbad,$bytes)
        $script:Yum['LastClamBg']=[datetime]::MinValue; Invoke-YumClamBackground
        Assert-That ($script:Yum.ClamBg.Pending.Count -eq 1 -and $null -eq $script:Yum.ClamBg.Ps) 'A new file waits until it stops changing.'
        foreach($k in @($script:Yum.ClamBg.Pending.Keys)){ $script:Yum.ClamBg.Pending[$k].At=(Get-Date).AddSeconds(-10) }
        $script:Yum['LastClamBg']=[datetime]::MinValue; Invoke-YumClamBackground
        Assert-That ($null -ne $script:Yum.ClamBg.Ps -and @($script:Yum.ClamBg.Files).Count -eq 1 -and $script:Yum.ClamBg.Files[0] -eq $newbad) 'Finished download handed to ClamAV (only the new one).'
        $dl=(Get-Date).AddSeconds(60); while(-not $script:Yum.ClamBg.Handle.IsCompleted -and (Get-Date) -lt $dl){ Start-Sleep -Milliseconds 200 }
        $script:Yum['LastClamBg']=[datetime]::MinValue; Invoke-YumClamBackground
        Assert-That (@($script:Yum.ClamWatchFound).Count -eq 1 -and $script:Yum.ClamWatchFound[0].Path -eq $newbad) ('New download with a virus is reported: {0}' -f (@($script:Yum.ClamWatchFound) | ForEach-Object { $_.Path }))
        $script:Yum['LastClamBg']=[datetime]::MinValue; Invoke-YumClamBackground
        Assert-That ($null -eq $script:Yum.ClamBg.Ps) 'A checked file is not scanned again.'
        Remove-Item -LiteralPath $old,$newbad -Force
    }

    # 4. Quarantine: move, list, put back, move again, delete.
    $m=Move-YumToQuarantine -Path $bad -Threat 'YUMRAM.Test.Signature'
    Assert-That ($m.Success -and -not [IO.File]::Exists($bad)) ('Moved to quarantine: {0}' -f $m.Message)
    $items=@(Get-YumQuarantine); Assert-That ($items.Count -eq 1 -and $items[0].Original -eq $bad -and $items[0].Threat -eq 'YUMRAM.Test.Signature') 'Quarantine lists it.'
    Assert-That (-not [IO.File]::Exists((Join-Path $p.Quarantine ($items[0].Id+'.bin')))) 'Kept under a name that cannot run.'
    $b=Restore-YumFromQuarantine -Id $items[0].Id
    Assert-That ($b.Success -and [IO.File]::Exists($bad) -and @(Get-YumQuarantine).Count -eq 0) 'Put back where it was.'
    Assert-That ((Get-FileHash $bad -Algorithm MD5).Hash -eq ((Get-FileHash -InputStream ([IO.MemoryStream]::new($bytes)) -Algorithm MD5).Hash)) 'Put back unchanged.'
    $m2=Move-YumToQuarantine -Path $bad -Threat 'x'; $id=@(Get-YumQuarantine)[0].Id
    $d=Remove-YumQuarantineItem -Id $id
    Assert-That ($d.Success -and @(Get-YumQuarantine).Count -eq 0 -and -not [IO.File]::Exists((Join-Path $p.Quarantine ($id+'.quarantine')))) 'Deleted for good.'

    # 5. Wiring.
    $boot=[IO.File]::ReadAllText((Join-Path $repoRoot 'App\Bootstrap.ps1'))
    Assert-That ($boot -match 'Core\\ClamAv\.ps1') 'ClamAV module loads.'
    $sx=[IO.File]::ReadAllText((Join-Path $repoRoot 'UI\Xaml\Security.xaml'))
    foreach($n in 'ClamInstall','ClamQuick','ClamFull','ClamFolder','ClamUpdate','ClamStop','ClamBar','SumClam','Act2'){ Assert-That ($sx -match ('x:Name="{0}"' -f $n)) "Security page has $n" }
}finally{
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host ("ClamAvTest passed ({0})." -f $note)
