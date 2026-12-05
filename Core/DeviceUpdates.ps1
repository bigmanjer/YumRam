#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.19.0: Updates page - programs (winget), drivers, firmware (BIOS/UEFI) and waiting Windows updates in one list.
# Drivers and firmware come from the same catalogue Windows Update uses (the hardware makers publish them there and
# Microsoft signs them); YUMRAM reads it directly, shows what is waiting and installs only what you pick. Firmware
# that is not in that catalogue is the PC maker's job: YUMRAM shows your BIOS version and age and opens the
# maker's support page.

function Get-YumVendorSupportUrl {
    # 5.24.0 (user: "BIOS update brings you to the download centre, not the page for the PC"): straight to this
    # model's BIOS downloads where the maker has such a page - ASUS by model code (FA706IC -> its BIOS page),
    # Dell and Lenovo by the PC's service tag / serial number (what their own support tools do).
    param([string]$Manufacturer,[string]$Model,[string]$Board='',[string]$Serial='')
    $m=[string]$Manufacturer
    $code=([string]$Board).Trim(); if(-not $code -or $code -match '\s'){ $code=(([string]$Model) -split '[\s_]' | Where-Object { $_ -match '^[A-Z]{1,3}\d{3,4}[A-Z0-9]{0,4}$' } | Select-Object -Last 1) }
    $sn=([string]$Serial).Trim(); if($sn -match '(?i)to be filled|default|^0+$|^none$' -or $sn -notmatch '^[A-Za-z0-9-]{4,30}$'){ $sn='' }
    $esc={ param($s) [uri]::EscapeDataString([string]$s) }
    $url=switch -Regex ($m){
        'ASUS'      { if($code -and $code -match '^[A-Za-z0-9-]+$'){ 'https://www.asus.com/supportonly/{0}/helpdesk_bios/' -f $code.ToLowerInvariant() }else{ 'https://www.asus.com/support/search-result/?searchType=support&searchKey={0}' -f (& $esc $(if($Board){$Board}else{$Model})) } }
        'Dell'      { if($sn){ 'https://www.dell.com/support/home/product-support/servicetag/{0}/drivers' -f $sn }else{ 'https://www.dell.com/support/home/' } }
        'Lenovo'    { if($sn){ 'https://pcsupport.lenovo.com/search?query={0}' -f (& $esc $sn) }else{ 'https://pcsupport.lenovo.com/' } }
        'HP|Hewlett'{ 'https://support.hp.com/drivers' }
        'Acer'      { 'https://www.acer.com/support' }
        'Micro-Star|MSI'{ 'https://www.msi.com/search/{0}' -f (& $esc $(if($Model){$Model}else{$Board})) }
        'Gigabyte'  { 'https://www.gigabyte.com/Search?kw={0}' -f (& $esc $(if($Board){$Board}else{$Model})) }
        'ASRock'    { 'https://www.asrock.com/support/index.asp?cat=BIOS' }
        'Microsoft' { 'https://support.microsoft.com/surface' }
        'Samsung'   { 'https://www.samsung.com/support/' }
        'Razer'     { 'https://mysupport.razer.com/' }
        default     { '' }
    }
    if(-not $url){ $url='https://duckduckgo.com/?q='+[uri]::EscapeDataString(('{0} {1} BIOS download' -f $m,$Model).Trim()) }
    return $url
}

function Get-YumAsusBiosLatest {
    # 5.27.3 (user: "BIOS update doesn't take you to the direct updating page, just the download centre"): ASUS's own
    # support data for this model (the list its BIOS tab shows) - newest version, date and the direct link to ASUS's
    # Windows BIOS updater (or the BIOS file when there is no updater). Only ASUS's download server is accepted.
    param([string]$Code,[int]$TimeoutSec=12)
    if(-not $Code -or $Code -notmatch '^[A-Za-z0-9-]{4,20}$'){ return $null }
    $m=$Code.ToLowerInvariant()
    $u='https://www.asus.com/support/webapi/ProductV2/GetPDBIOS?website=global&model={0}&pdhashedid=&pdid=99999&cpu={1}&siteID=www&sitelang=' -f $m,$Code.ToUpperInvariant()
    try{
        [Net.ServicePointManager]::SecurityProtocol=[Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $r=Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec $TimeoutSec -UserAgent 'YUMRAM'
        $j=$r.Content | ConvertFrom-Json
        if([string]$j.Status -ne 'SUCCESS' -or $null -eq $j.Result){ return $null }
        $groups=@($j.Result.Obj)
        $pick=$null; $kind=''
        foreach($pref in @('BIOS Update (Windows)','BIOS')){
            $g=$groups | Where-Object { [string]$_.Name -eq $pref } | Select-Object -First 1
            if($g -and @($g.Files).Count){ $pick=@($g.Files)[0]; $kind=$(if($pref -eq 'BIOS'){'BIOS file (for the BIOS''s own EZ Flash)'}else{'Windows BIOS updater'}); break }
        }
        if($null -eq $pick){ return $null }
        $path=[string]$pick.DownloadUrl.Global
        $url=if($path -match '^/pub/'){ 'https://dlcdnets.asus.com'+$path }elseif($path -match '^https://dlcdnets\.asus\.com/pub/'){ $path }else{ '' }
        if(-not $url){ return $null }
        $date=$null; try{ $date=[datetime]::ParseExact([string]$pick.ReleaseDate,'yyyy/MM/dd',[Globalization.CultureInfo]::InvariantCulture) }catch{}
        return [pscustomobject]@{Version=[string]$pick.Version;Date=$date;Size=[string]$pick.FileSize;Url=$url;Kind=$kind;Title=[string]$pick.Title}
    }catch{ return $null }
}

function Compare-YumBiosVersion {
    # ASUS: "FA706IC.500.TPMB" vs "302" -> compares 500 with 302. Returns -1 (older), 0 (same), 1 (newer), $null (unknown).
    param([string]$Installed,[string]$Latest)
    $a=$null; $b=$null
    if($Installed -match '(?:^|\.)(\d{3,4})(?:\.|$)'){ $a=[int]$Matches[1] }
    if($Latest -match '^\s*(\d{1,5})\s*$'){ $b=[int]$Matches[1] }
    if($null -eq $a -or $null -eq $b){ return $null }
    return [math]::Sign($a-$b)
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

function ConvertFrom-YumSmbiosDate {
    # SMBIOS release dates are "MM/DD/YYYY" (old firmware: "MM/DD/YY"). Returns a date, or $null.
    param([string]$Text)
    $t=([string]$Text).Trim()
    foreach($f in 'MM/dd/yyyy','M/d/yyyy','MM/dd/yy','yyyyMMdd'){ $d=[datetime]::MinValue; if([datetime]::TryParseExact($t,$f,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$d)){ return $d.Date } }
    if($t -match '^(\d{8})\d{6}\.\d+[+-]\d+$'){ return [datetime]::ParseExact($Matches[1],'yyyyMMdd',[Globalization.CultureInfo]::InvariantCulture) }
    return $null
}

function Get-YumBiosDate {
    # The firmware's own date: registry text first, then the raw WMI (DMTF) text - never the time-zone-shifted value.
    param($Cim=$null)
    try{ $r=(Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\BIOS' -ErrorAction Stop).BIOSReleaseDate; $d=ConvertFrom-YumSmbiosDate $r; if($d){ return $d } }catch{}
    try{ $w=Get-WmiObject Win32_BIOS -ErrorAction Stop; $d=ConvertFrom-YumSmbiosDate ([string]$w.ReleaseDate); if($d){ return $d } }catch{}
    try{ if($Cim -and $Cim.ReleaseDate){ return ([datetime]$Cim.ReleaseDate).ToUniversalTime().Date } }catch{}
    return $null
}

function Get-YumFirmwareInfo {
    # BIOS/UEFI version and date, the PC model, and where its maker publishes firmware.
    # 5.27.3: -NoOnline skips asking the maker (ASUS) for its newest BIOS.
    param([switch]$NoOnline)
    $b=$null;$cs=$null;$bb=$null
    try{ $b=Get-CimInstance Win32_BIOS -ErrorAction Stop }catch{}
    try{ $cs=Get-CimInstance Win32_ComputerSystem -ErrorAction Stop }catch{}
    try{ $bb=Get-CimInstance Win32_BaseBoard -ErrorAction Stop }catch{}
    $maker=[string]$cs.Manufacturer; if(-not $maker -or $maker -match 'To be filled|System manufacturer'){ $maker=[string]$bb.Manufacturer }
    $model=[string]$cs.Model; if(-not $model -or $model -match 'To be filled|System Product'){ $model=[string]$bb.Product }
    # 5.24.0 (user: "BIOS date incorrect"): Win32_BIOS gives UTC midnight, which became the day before in local time;
    # and a numeric short date (06/03 vs 03/06) read as months off. The firmware's own text (SMBIOS: always
    # MM/DD/YYYY) is the exact date; it is shown spelled out ("16 Jun 2026").
    $date=Get-YumBiosDate -Cim $b
    # 5.27.3: ASUS - ask ASUS's support data for this model's newest BIOS (version, date, direct updater link).
    $latest=$null
    if($maker -match 'ASUS' -and -not $NoOnline){
        $code=([string]$bb.Product).Trim(); if(-not $code -or $code -match '\s'){ $code=(([string]$model) -split '[\s_]' | Where-Object { $_ -match '^[A-Z]{1,3}\d{3,4}[A-Z0-9]{0,4}$' } | Select-Object -Last 1) }
        $latest=Get-YumAsusBiosLatest -Code ([string]$code)
    }
    return [pscustomobject]@{Latest=$latest;Maker=$maker;Model=$model;Board=[string]$bb.Product;BiosVersion=[string]$b.SMBIOSBIOSVersion;BiosVendor=[string]$b.Manufacturer;BiosDate=$date;SupportUrl=(Get-YumVendorSupportUrl -Manufacturer $maker -Model $model -Board ([string]$bb.Product) -Serial ([string]$b.SerialNumber))}
}

function Get-YumGraphicsDrivers {
    @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -and $_.Name -notmatch 'Basic Display|Remote|Virtual|Parsec|Meta' } | ForEach-Object {
        $d=$null; try{ $d=([datetime]$_.DriverDate).ToUniversalTime().Date }catch{}   # 5.24.0: UTC midnight, not the local day before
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

# 5.24.0 (user: "open office wont update", "TranslucentTB ... attempted 3 times ... showed wasn't updated then gone",
# "wait for response before confirming completion"). winget's own result code is read and explained, installers that
# need administrator rights (per-machine MSI: OpenOffice failed with 1603 because it ran without them) are retried
# together behind one Windows permission prompt, and nothing is marked updated until the installed version is re-read.
function Get-YumWingetResult {
    # Turns winget's exit code (+ the installer's own code from its output) into plain words and what to do next.
    param([int]$Code,[int]$InstallerCode=0)
    $hex='0x{0:X8}' -f $Code
    $r=[ordered]@{Code=$Code;Hex=$hex;InstallerCode=$InstallerCode;Ok=$false;Reboot=$false;TryAdmin=$false;Text=''}
    switch($hex){
        '0x00000000' { $r.Ok=$true; $r.Text='The installer finished.' }
        '0x8A150109' { $r.Ok=$true; $r.Reboot=$true; $r.Text='Installed - restart the PC to finish.' }
        '0x8A15010A' { $r.Reboot=$true; $r.Text='Windows needs a restart before this can install. Restart, then update again.' }
        '0x8A15010B' { $r.Ok=$true; $r.Reboot=$true; $r.Text='Installed - the installer is restarting the PC.' }
        { $_ -in '0x8A150101','0x8A150103','0x8A150111' } { $r.Text='The program (or a file of it) is open. Close it - also in the tray - and update again.' }
        '0x8A150102' { $r.Text='Another installation is running. Wait for it to finish and update again.' }
        '0x8A150105' { $r.Text='The disk is full. Free some space (Disk cleanup) and update again.' }
        '0x8A150107' { $r.Text='No internet connection while downloading.' }
        '0x8A15010C' { $r.Text='The installer was cancelled.' }
        '0x8A15010D' { $r.Ok=$true; $r.Text='This version is already installed.' }
        '0x8A15010E' { $r.Text='A newer version is already installed.' }
        '0x8A15010F' { $r.Text='Blocked by a policy on this PC.' }
        '0x8A150114' { $r.Text='The maker does not allow updating over the old version - uninstall it, then install the new version.' }
        '0x8A15002B' { $r.Text='winget has no update that fits this installation (it was probably installed another way). Use the program''s own updater.' }
        '0x8A150011' { $r.Text='The download did not match the expected file (the maker changed it). Try again later.' }
        '0x8A150014' { $r.Text='winget no longer finds this program.' }
        { $_ -in '0x80070005','0x8A150056' } { $r.TryAdmin=$true; $r.Text='Access denied - it needs administrator rights.' }
        '0x8A150006' {
            # The installer itself failed; its own code says why. 1603 / 1925 / 1730 / 5 / 740 = it needed administrator rights.
            $r.TryAdmin=($InstallerCode -in 1603,1925,1730,5,740,1632)
            $r.Text=switch($InstallerCode){ 1603{'The installer failed (1603) - usually it needs administrator rights or the program is open.'}; 1618{'Another installation is running. Wait and update again.'}; 1638{'Another version is installed in a way this installer cannot replace.'}; 3010{'Installed - restart the PC to finish.'}; default{ if($InstallerCode){'The installer failed (code {0}).' -f $InstallerCode}else{'The installer failed.'} } }
            if($InstallerCode -eq 3010){ $r.Ok=$true; $r.Reboot=$true }
        }
        default { $r.TryAdmin=$true; $r.Text=('winget reported {0}.' -f $hex) }
    }
    return [pscustomobject]$r
}

function Get-YumWingetInstallerCode {
    # The installer's own exit code, from winget's output ("Installer failed with exit code: 1603").
    param([string]$Text)
    $m=[regex]::Match([string]$Text,'(?i)exit code:\s*(-?\d+)')
    if($m.Success){ return [int]$m.Groups[1].Value }
    return 0
}

function Test-YumWingetId { param([string]$Id) return ([string]$Id -match '^[A-Za-z0-9][A-Za-z0-9.+_-]{0,127}$') }

function Invoke-YumWingetUpgrade {
    # One "winget upgrade" with its output kept, so the result can be explained. Returns Get-YumWingetResult.
    param([Parameter(Mandatory=$true)][string]$Winget,[Parameter(Mandatory=$true)][string]$Id)
    if(-not (Test-YumWingetId $Id)){ return (Get-YumWingetResult -Code 0x8A150014) }
    $out=Join-Path $env:TEMP ('yumram-winget-{0}.txt' -f [guid]::NewGuid().ToString('N'))
    try{
        $p=Start-Process -FilePath $Winget -ArgumentList 'upgrade','--id',$Id,'--exact','--silent','--accept-package-agreements','--accept-source-agreements','--disable-interactivity' -WindowStyle Hidden -PassThru -Wait -RedirectStandardOutput $out
        $text=''; try{ $text=[IO.File]::ReadAllText($out) }catch{}
        return (Get-YumWingetResult -Code $p.ExitCode -InstallerCode (Get-YumWingetInstallerCode $text))
    } finally { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue }
}

function Get-YumWingetHomepage {
    # The program's official page from winget's catalogue (Homepage, else Publisher Url) - https only. '' when unknown.
    param([Parameter(Mandatory=$true)][string]$Winget,[Parameter(Mandatory=$true)][string]$Id)
    if(-not (Test-YumWingetId $Id)){ return '' }
    try{
        $prev=[Console]::OutputEncoding; [Console]::OutputEncoding=[Text.Encoding]::UTF8
        $out=@(& $Winget show --id $Id --exact --accept-source-agreements --disable-interactivity 2>$null); [Console]::OutputEncoding=$prev
        foreach($label in 'Homepage','Publisher Url'){
            foreach($l in $out){ $m=[regex]::Match([string]$l,('^\s*{0}:\s*(https://\S+)\s*$' -f [regex]::Escape($label))); if($m.Success){ return $m.Groups[1].Value } }
        }
    }catch{}
    return ''
}

function Get-YumWingetElevatedScript {
    # Runs as administrator (Windows asks once): the same winget upgrades for the programs that needed it.
    return @'
param([string]$Ids,[string]$ResultFile,[string]$Winget)
$res=@()
if(-not $Winget -or -not (Test-Path -LiteralPath $Winget)){ $c=Get-Command winget.exe -ErrorAction SilentlyContinue; if($c){ $Winget=$c.Source } }
if(-not $Winget){ $w=Get-ChildItem "$env:ProgramFiles\WindowsApps\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\winget.exe" -ErrorAction SilentlyContinue | Sort-Object FullName | Select-Object -Last 1; if($w){ $Winget=$w.FullName } }
foreach($id in ($Ids -split ',')){
    if($id -notmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]{0,127}$'){ continue }
    $code=-1; $inst=0; $out=Join-Path $env:TEMP ('yumram-winget-{0}.txt' -f [guid]::NewGuid().ToString('N'))
    try{
        $p=Start-Process -FilePath $Winget -ArgumentList 'upgrade','--id',$id,'--exact','--silent','--accept-package-agreements','--accept-source-agreements','--disable-interactivity' -WindowStyle Hidden -PassThru -Wait -RedirectStandardOutput $out
        $code=$p.ExitCode; $m=[regex]::Match([IO.File]::ReadAllText($out),'(?i)exit code:\s*(-?\d+)'); if($m.Success){ $inst=[int]$m.Groups[1].Value }
    }catch{} finally{ Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue }
    $res+=[pscustomobject]@{Id=$id;Code=$code;InstallerCode=$inst}
}
(ConvertTo-Json -InputObject @($res) -Depth 3) | Set-Content -LiteralPath $ResultFile -Encoding UTF8
'@
}

function Start-YumWingetElevated {
    # Returns @{Proc;ResultFile}; throws when Windows' permission prompt is refused.
    param([Parameter(Mandatory=$true)][string[]]$Ids,[string]$Winget='')
    $ok=@($Ids | Where-Object { Test-YumWingetId $_ }); if(-not $ok.Count){ throw 'No valid program to update.' }
    $dir=Join-Path $env:TEMP 'YUMRAM-winget'; [void][IO.Directory]::CreateDirectory($dir)
    $script=Join-Path $dir 'upgrade.ps1'; [IO.File]::WriteAllText($script,(Get-YumWingetElevatedScript),(New-Object Text.UTF8Encoding $true))
    $result=Join-Path $dir ('result-'+[guid]::NewGuid().ToString('N')+'.json')
    $a=@('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"{0}"' -f $script),'-Ids',($ok -join ','),'-ResultFile',('"{0}"' -f $result))
    if($Winget){ $a+=@('-Winget',('"{0}"' -f $Winget)) }
    $p=Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $a -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
    return [pscustomobject]@{Proc=$p;ResultFile=$result}
}

function Get-YumWingetInstalledVersion {
    # The installed version winget sees now ("winget list --id X --exact"): '' when it is no longer installed,
    # $null when winget could not answer.
    param([Parameter(Mandatory=$true)][string]$Winget,[Parameter(Mandatory=$true)][string]$Id)
    if(-not (Test-YumWingetId $Id)){ return $null }
    try{
        $prev=[Console]::OutputEncoding; [Console]::OutputEncoding=[Text.Encoding]::UTF8
        $out=@(& $Winget list --id $Id --exact --accept-source-agreements --disable-interactivity 2>$null); [Console]::OutputEncoding=$prev
        $lines=@($out | ForEach-Object { ([string]$_ -split "`r")[-1] })
        if(@($lines | Where-Object { $_ -match 'No installed package found' }).Count){ return '' }
        for($i=0;$i -lt $lines.Count;$i++){
            if($lines[$i] -notmatch '^\s*Name\s+Id\s+Version'){ continue }
            $h=$lines[$i]; $cId=$h.IndexOf('Id'); $cVer=$h.IndexOf('Version'); $cNext=@(@($h.IndexOf('Available'),$h.IndexOf('Source')) | Where-Object { $_ -gt $cVer } | Sort-Object) | Select-Object -First 1
            foreach($l in @($lines | Select-Object -Skip ($i+2))){
                if($l.Length -le $cVer -or $l.Substring($cId,[math]::Min($cVer,$l.Length)-$cId).Trim() -ne $Id){ continue }
                return $(if($cNext -and $l.Length -gt $cNext){ $l.Substring($cVer,$cNext-$cVer).Trim() }else{ $l.Substring($cVer).Trim() })
            }
        }
    }catch{}
    return $null
}

function Resolve-YumUpdateOutcome {
    # After the run, the fresh "winget upgrade" list is the proof: a program counts as updated only when the update is
    # gone from the list AND winget sees a different installed version. $Installed: the version now ('' = no longer
    # installed, $null = unknown). Returns 'Updated' | 'NotChanged' | 'Failed' | 'Removed'.
    param($Result,[string]$Id,[string]$OldVersion,[object[]]$Fresh,$Installed=$null)
    $still=@($Fresh | Where-Object { [string]$_.Id -eq $Id }) | Select-Object -First 1
    if($null -ne $Installed -and [string]$Installed -eq ''){ return 'Removed' }
    if($null -eq $still){
        if($null -ne $Installed -and [string]$Installed -eq $OldVersion){ if($Result -and $Result.Ok){ return 'NotChanged' }; return 'Failed' }
        if($Result -and -not $Result.Ok -and $null -eq $Installed){ return 'Failed' }
        return 'Updated'
    }
    if([string]$still.Version -ne $OldVersion -and $Result -and $Result.Ok){ return 'Updated' }
    if($Result -and $Result.Ok){ return 'NotChanged' }
    return 'Failed'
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
        $when=if($Firmware.BiosDate){ 'built {0} ({1})' -f $Firmware.BiosDate.ToString('d MMM yyyy',[Globalization.CultureInfo]::InvariantCulture),$(if($age -lt 60){'recent'}elseif($age -lt 365){'{0:N0} months old' -f ($age/30)}else{'{0:N1} years old' -f ($age/365)}) }else{'date unknown'}
        $rows+=New-YumUpdateRow -Area 'Firmware' -Name ('BIOS / UEFI {0}' -f $Firmware.BiosVersion) -State $st -StateText $(if($st -eq 'Good'){'Recent'}else{'Check maker'}) -Text ('{0} {1}  •  {2}' -f $Firmware.Maker,$Firmware.Model,$when) -Advice ('If Windows Update has a firmware update for this PC it is listed above. Otherwise {0} publishes BIOS updates on this model''s support page - the button opens it. The date here is the firmware''s build date; the maker''s site often lists a release date a few weeks or months later for the same version, so compare the version number ({2}). Only update the BIOS if the maker lists a fix you need, with the charger plugged in.' -f $(if($Firmware.Maker){$Firmware.Maker}else{'the maker'}),$Firmware.Model,$Firmware.BiosVersion) -Action ('open:'+$Firmware.SupportUrl) -ActionText ('Open {0} support ›' -f $(if($Firmware.Maker -match 'ASUS'){'ASUS'}elseif($Firmware.Maker){($Firmware.Maker -split '\s')[0]}else{'maker'})) -Data $Firmware
        # 5.27.3: what ASUS lists as newest for this model - "Latest", or "Update available" with ASUS's own updater.
        $lt=$null; if($Firmware.PSObject.Properties['Latest']){ $lt=$Firmware.Latest }
        if($null -ne $lt -and [string]$lt.Version){
            $r=$rows[-1]; $cmp=Compare-YumBiosVersion -Installed ([string]$Firmware.BiosVersion) -Latest ([string]$lt.Version)
            $ld=if($lt.Date){ $lt.Date.ToString('d MMM yyyy',[Globalization.CultureInfo]::InvariantCulture) }else{ 'date not given' }
            if($cmp -eq -1){
                $r.State='Warning'; $r.StateText='Update available'
                $r.Text=('{0}  •  ASUS has BIOS {1} ({2}, {3})' -f $r.Text,$lt.Version,$ld,$lt.Size)
                $r.Action=('open:'+[string]$lt.Url); $r.ActionText=('Download BIOS {0} from ASUS ›' -f $lt.Version)
                $r.Advice=('ASUS lists BIOS {0} ({1}) for this {2}; this PC has {3}. The button downloads ASUS''s own {4} straight from ASUS''s server (dlcdnets.asus.com). Before running it: plug in the charger, close your work, and do not turn the PC off while it updates - it restarts by itself. Only update if you want the fixes ASUS lists on the model''s BIOS page ({5}).' -f $lt.Version,$ld,$Firmware.Model,$Firmware.BiosVersion,$lt.Kind,$Firmware.SupportUrl)
            } elseif($null -ne $cmp){
                $r.State='Good'; $r.StateText='Latest'
                $r.Text=('{0}  •  newest on ASUS''s site: {1} ({2})' -f $r.Text,$lt.Version,$ld)
            }
        }
    }
    foreach($g in @($Gpus)){
        $age=if($g.Date){ ((Get-Date)-$g.Date).TotalDays }else{ -1 }
        $st=if($age -gt 365){'Info'}else{'Good'}
        $rows+=New-YumUpdateRow -Area 'Driver' -Name ('Graphics: {0}' -f $g.Name) -State $st -StateText $(if($st -eq 'Good'){'Recent'}else{'Check maker'}) -Text ('driver {0}{1}' -f $g.Version,$(if($g.Date){'  •  {0}' -f $g.Date.ToString('d MMM yyyy',[Globalization.CultureInfo]::InvariantCulture)}else{''})) -Advice 'Game-ready graphics drivers come from the chip maker''s own site or app first, Windows Update later. New games often need a newer driver; if everything runs fine there is no rush.' -Action $(if($g.Url){'open:'+$g.Url}else{''}) -ActionText 'Open driver download page ›' -Data $g
    }
    $win=@($Offers.Items | Where-Object { $_.Kind -eq 'Windows' })
    if($win.Count){
        $sec=@($win | Where-Object { $_.Severity -or $_.Categories -match 'Security' }).Count
        $rows+=New-YumUpdateRow -Area 'Windows' -Name ('{0} Windows update{1} waiting' -f $win.Count,$(if($win.Count -eq 1){''}else{'s'})) -State $(if($sec){'Warning'}else{'Info'}) -StateText $(if($sec){'Security fix'}else{'Waiting'}) -Text (($win | Select-Object -First 3 | ForEach-Object { $_.Title }) -join '  •  ') -Advice 'Windows'' own fixes - the security ones close holes attackers use. Windows Update installs them; YUMRAM does not change how Windows updates itself.' -Action 'open:ms-settings:windowsupdate' -ActionText 'Open Windows Update ›' -Data $win
    }
    return $rows
}
