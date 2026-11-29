#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.19.0: Updates page - programs (winget), drivers, firmware (BIOS/UEFI) and waiting Windows updates in one list.
# Drivers and firmware come from the same catalogue Windows Update uses (the hardware makers publish them there and
# Microsoft signs them); YUMRAM reads it directly, shows what is waiting and installs only what you pick. Firmware
# that is not in that catalogue is the PC maker's job: YUMRAM shows your BIOS version and age and opens the
# maker's support page.

function Get-YumVendorSupportUrl {
    param([string]$Manufacturer,[string]$Model)
    $m=[string]$Manufacturer
    $url=switch -Regex ($m){
        'ASUS'      {'https://www.asus.com/support/download-center/'}
        'Dell'      {'https://www.dell.com/support/home/'}
        'HP|Hewlett'{'https://support.hp.com/drivers'}
        'Lenovo'    {'https://pcsupport.lenovo.com/'}
        'Acer'      {'https://www.acer.com/support'}
        'Micro-Star|MSI'{'https://www.msi.com/support/download'}
        'Gigabyte'  {'https://www.gigabyte.com/Support'}
        'ASRock'    {'https://www.asrock.com/support/'}
        'Microsoft' {'https://support.microsoft.com/surface'}
        'Samsung'   {'https://www.samsung.com/support/'}
        'Razer'     {'https://mysupport.razer.com/'}
        default     {''}
    }
    if(-not $url){ $url='https://duckduckgo.com/?q='+[uri]::EscapeDataString(('{0} {1} BIOS driver download' -f $m,$Model).Trim()) }
    return $url
}

function Get-YumGpuVendorUrl {
    param([string]$Name)
    switch -Regex ([string]$Name){
        'NVIDIA' { return 'https://www.nvidia.com/en-us/drivers/' }
        'AMD|Radeon' { return 'https://www.amd.com/en/support/download/drivers.html' }
        'Intel' { return 'https://www.intel.com/content/www/us/en/support/detect.html' }
        default { return '' }
    }
}

function Get-YumFirmwareInfo {
    # BIOS/UEFI version and date, the PC model, and where its maker publishes firmware.
    $b=$null;$cs=$null;$bb=$null
    try{ $b=Get-CimInstance Win32_BIOS -ErrorAction Stop }catch{}
    try{ $cs=Get-CimInstance Win32_ComputerSystem -ErrorAction Stop }catch{}
    try{ $bb=Get-CimInstance Win32_BaseBoard -ErrorAction Stop }catch{}
    $maker=[string]$cs.Manufacturer; if(-not $maker -or $maker -match 'To be filled|System manufacturer'){ $maker=[string]$bb.Manufacturer }
    $model=[string]$cs.Model; if(-not $model -or $model -match 'To be filled|System Product'){ $model=[string]$bb.Product }
    $date=$null; try{ $date=[datetime]$b.ReleaseDate }catch{}
    return [pscustomobject]@{Maker=$maker;Model=$model;Board=[string]$bb.Product;BiosVersion=[string]$b.SMBIOSBIOSVersion;BiosVendor=[string]$b.Manufacturer;BiosDate=$date;SupportUrl=(Get-YumVendorSupportUrl -Manufacturer $maker -Model $model)}
}

function Get-YumGraphicsDrivers {
    @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -and $_.Name -notmatch 'Basic Display|Remote|Virtual|Parsec|Meta' } | ForEach-Object {
        $d=$null; try{ $d=[datetime]$_.DriverDate }catch{}
        [pscustomobject]@{Name=[string]$_.Name;Version=[string]$_.DriverVersion;Date=$d;Url=(Get-YumGpuVendorUrl -Name $_.Name)}
    })
}

function Get-YumWindowsUpdateOffers {
    # What Windows Update has waiting for this PC: drivers, firmware and Windows' own updates. Read-only; works
    # without administrator. ~5-30 s (it asks Microsoft's servers). Returns @{Available;Items;Note}.
    try{
        $s=New-Object -ComObject Microsoft.Update.Session; $s.ClientApplicationID='YUMRAM'
        $q=$s.CreateUpdateSearcher(); $q.Online=$true
        $r=$q.Search('IsInstalled=0 and IsHidden=0')
        $items=foreach($u in $r.Updates){
            $isDriver=([int]$u.Type -eq 2)
            $cls=''; try{ $cls=[string]$u.DriverClass }catch{}
            $kind=if($isDriver -and ($cls -match 'Firmware' -or [string]$u.Title -match 'Firmware|BIOS|UEFI')){'Firmware'}elseif($isDriver){'Driver'}else{'Windows'}
            $cats=@(); try{ $cats=@($u.Categories | ForEach-Object { [string]$_.Name }) }catch{}
            $date=$null; try{ $date=if($isDriver){[datetime]$u.DriverVerDate}else{[datetime]$u.LastDeploymentChangeTime} }catch{}
            [pscustomobject]@{Kind=$kind;Title=[string]$u.Title;UpdateId=[string]$u.Identity.UpdateID;Class=$cls;Maker=$(try{[string]$u.DriverManufacturer}catch{''});Date=$date;SizeMB=[math]::Round([double]$u.MaxDownloadSize/1MB,1);Severity=[string]$u.MsrcSeverity;Categories=($cats -join ', ');Description=[string]$u.Description;RebootLikely=([int]$u.InstallationBehavior.RebootBehavior -ne 0)}
        }
        return [pscustomobject]@{Available=$true;Items=@($items);Note=''}
    }catch{
        $msg=$_.Exception.Message
        if($msg -match '8024402C|80072EE7|80072EFD'){ $msg='No internet connection to Windows Update.' }
        return [pscustomobject]@{Available=$false;Items=@();Note=$msg}
    }
}

function Get-YumWuInstallScript {
    # A small script run as administrator (Windows asks first): installs exactly the picked updates by their ID.
    return @'
param([string]$Ids,[string]$ResultFile)
$res=[ordered]@{Done=0;Failed=0;Reboot=$false;Message=''}
try{
    $s=New-Object -ComObject Microsoft.Update.Session; $s.ClientApplicationID='YUMRAM'
    $q=$s.CreateUpdateSearcher(); $q.Online=$true
    $coll=New-Object -ComObject Microsoft.Update.UpdateColl
    foreach($id in ($Ids -split ',')){ if(-not $id){continue}; $r=$q.Search("UpdateID='$id'"); foreach($u in $r.Updates){ if(-not $u.EulaAccepted){ $u.AcceptEula() }; [void]$coll.Add($u) } }
    if($coll.Count -eq 0){ $res.Message='Windows Update no longer offers it (already installed?).' }
    else{
        $d=$s.CreateUpdateDownloader(); $d.Updates=$coll; [void]$d.Download()
        $i=$s.CreateUpdateInstaller(); $i.Updates=$coll; $r=$i.Install()
        for($k=0;$k -lt $coll.Count;$k++){ $c=$r.GetUpdateResult($k).ResultCode; if($c -eq 2 -or $c -eq 3){ $res.Done++ }else{ $res.Failed++ } }
        $res.Reboot=[bool]$r.RebootRequired
    }
}catch{ $res.Message=$_.Exception.Message }
($res | ConvertTo-Json) | Set-Content -LiteralPath $ResultFile -Encoding UTF8
'@
}

function Start-YumWuInstall {
    # Returns @{Proc;ResultFile} - the caller waits for Proc and reads the result file.
    param([Parameter(Mandatory=$true)][string[]]$UpdateIds)
    $dir=Join-Path $env:TEMP 'YUMRAM-wu'; [void][IO.Directory]::CreateDirectory($dir)
    $script=Join-Path $dir 'install.ps1'; [IO.File]::WriteAllText($script,(Get-YumWuInstallScript),(New-Object Text.UTF8Encoding $true))
    $result=Join-Path $dir ('result-'+[guid]::NewGuid().ToString('N')+'.json')
    $ids=($UpdateIds | Where-Object { $_ -match '^[0-9a-fA-F-]{36}$' }) -join ','
    if(-not $ids){ throw 'No valid update to install.' }
    $p=Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"{0}"' -f $script),'-Ids',$ids,'-ResultFile',('"{0}"' -f $result) -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
    return [pscustomobject]@{Proc=$p;ResultFile=$result}
}

function New-YumUpdateRow {
    param([string]$Area,[string]$Name,[string]$State,[string]$Text,[string]$Advice,[string]$Action='',[string]$ActionText='',$Data=$null,[string]$StateText='')
    if(-not $StateText){ $StateText=switch($State){'Good'{'Up to date'};'Warning'{'Update ready'};'Bad'{'Needs update'};default{'Info'}} }
    # 5.19.2: Pickable rows get a tick-box (programs, drivers, firmware); Key identifies the row across list refreshes.
    $key=('{0}|{1}' -f $Area,$(try{ if($Data -and $Data.PSObject.Properties['UpdateId']){[string]$Data.UpdateId}elseif($Data -and $Data.PSObject.Properties['Id']){[string]$Data.Id}else{$Name} }catch{$Name}))
    [pscustomobject]@{Area=$Area;Name=$Name;State=$State;StateText=$StateText;Text=$Text;Advice=$Advice;Action=$Action;ActionText=$ActionText;Data=$Data;Key=$key;Pickable=($Action -in 'update','wu');Selected=$false}
}

function ConvertTo-YumDeviceUpdateRows {
    # Turns the Windows Update offers, the firmware info and the graphics drivers into rows for the list.
    param($Offers,$Firmware,[object[]]$Gpus)
    $rows=@()
    foreach($o in @($Offers.Items | Where-Object { $_.Kind -in 'Driver','Firmware' })){
        $isFw=($o.Kind -eq 'Firmware')
        $txt=('{0}{1}  •  {2} MB' -f $(if($o.Maker){$o.Maker+'  •  '}else{''}),$(if($o.Date){'version from {0:d}' -f $o.Date}else{'new version'}),$o.SizeMB)
        $adv=if($isFw){'Firmware updates fix bugs and security holes in the hardware itself. Plug in the charger, close your work and do not turn the PC off while it installs - it usually restarts.'}else{'Published by the hardware maker through Windows Update and signed by Microsoft. Windows may need a restart.'}
        $rows+=New-YumUpdateRow -Area $o.Kind -Name $o.Title -State 'Warning' -Text $txt -Advice $adv -Action 'wu' -ActionText $(if($isFw){'Install firmware update…'}else{'Install driver update…'}) -Data $o
    }
    if($Firmware -and $Firmware.BiosVersion){
        $age=if($Firmware.BiosDate){ ((Get-Date)-$Firmware.BiosDate).TotalDays }else{ -1 }
        $st=if($age -gt 730){'Info'}else{'Good'}
        $when=if($Firmware.BiosDate){ '{0:d} ({1})' -f $Firmware.BiosDate,$(if($age -lt 60){'recent'}elseif($age -lt 365){'{0:N0} months old' -f ($age/30)}else{'{0:N1} years old' -f ($age/365)}) }else{'date unknown'}
        $rows+=New-YumUpdateRow -Area 'Firmware' -Name ('BIOS / UEFI {0}' -f $Firmware.BiosVersion) -State $st -StateText $(if($st -eq 'Good'){'Recent'}else{'Check maker'}) -Text ('{0} {1}  •  {2}' -f $Firmware.Maker,$Firmware.Model,$when) -Advice ('If Windows Update has a firmware update for this PC it is listed above. Otherwise {0} publishes BIOS updates on its support page (look up "{1}"). Only update the BIOS if the maker lists a fix you need, with the charger plugged in.' -f $(if($Firmware.Maker){$Firmware.Maker}else{'the maker'}),$Firmware.Model) -Action ('open:'+$Firmware.SupportUrl) -ActionText ('Open {0} support ›' -f $(if($Firmware.Maker -match 'ASUS'){'ASUS'}elseif($Firmware.Maker){($Firmware.Maker -split '\s')[0]}else{'maker'})) -Data $Firmware
    }
    foreach($g in @($Gpus)){
        $age=if($g.Date){ ((Get-Date)-$g.Date).TotalDays }else{ -1 }
        $st=if($age -gt 365){'Info'}else{'Good'}
        $rows+=New-YumUpdateRow -Area 'Driver' -Name ('Graphics: {0}' -f $g.Name) -State $st -StateText $(if($st -eq 'Good'){'Recent'}else{'Check maker'}) -Text ('driver {0}{1}' -f $g.Version,$(if($g.Date){'  •  {0:d}' -f $g.Date}else{''})) -Advice 'Game-ready graphics drivers come from the chip maker''s own site or app first, Windows Update later. New games often need a newer driver; if everything runs fine there is no rush.' -Action $(if($g.Url){'open:'+$g.Url}else{''}) -ActionText 'Open driver download page ›' -Data $g
    }
    $win=@($Offers.Items | Where-Object { $_.Kind -eq 'Windows' })
    if($win.Count){
        $sec=@($win | Where-Object { $_.Severity -or $_.Categories -match 'Security' }).Count
        $rows+=New-YumUpdateRow -Area 'Windows' -Name ('{0} Windows update{1} waiting' -f $win.Count,$(if($win.Count -eq 1){''}else{'s'})) -State $(if($sec){'Warning'}else{'Info'}) -StateText $(if($sec){'Security fix'}else{'Waiting'}) -Text (($win | Select-Object -First 3 | ForEach-Object { $_.Title }) -join '  •  ') -Advice 'Windows'' own fixes - the security ones close holes attackers use. Windows Update installs them; YUMRAM does not change how Windows updates itself.' -Action 'open:ms-settings:windowsupdate' -ActionText 'Open Windows Update ›' -Data $win
    }
    return $rows
}
