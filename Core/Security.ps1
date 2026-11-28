#requires -Version 5.1
# 5.18.0: Security - is this PC protected, and is anything hiding where malware hides?
#
# Research (Docs/COMPETITIVE-REVIEW.md, November 2026):
#   - YUMRAM is not an antivirus or a VPN (those need a kernel driver, daily signatures and servers). It reads the
#     protection you have - ANY brand, through Windows Security Center - and says what to fix.
#   - Own threat check (no outside engine): the persistence places malware uses (MITRE ATT&CK T1547.001 Run keys /
#     Startup folder, T1053.005 scheduled tasks, T1543.003 services, T1546.003 WMI event subscriptions), a hijacked
#     hosts file or proxy, browser policies that force extensions. Like Sysinternals Autoruns / FRST, in plain words.
#     It only reports - nothing is deleted; "Startup apps" turns startup items off reversibly.
#   - Open-source second opinion: ClamAV (Cisco Talos, GPL). Honest note: ~60% detection of commodity malware in
#     Splunk's 2022 test, far below commercial engines - a second opinion, not your only protection.
#   - Memory integrity is shown as "your call" only: it blocks undervolting tools such as ThrottleStop.

$script:YumSecurityVpnApps=@(
    @{M='(?i)^Proton ?VPN';N='Proton VPN';Url='https://protonvpn.com/download';Note='Open-source apps, audited no-logs policy, free plan without a data cap.'}
    @{M='(?i)^Mullvad VPN';N='Mullvad VPN';Url='https://mullvad.net/download';Note='Open-source app (audited by Cure53), no account email needed.'}
    @{M='(?i)^WireGuard';N='WireGuard';Url='https://www.wireguard.com/install/';Note='Open-source VPN protocol and app; works with configs from Proton, Mullvad and others.'}
    @{M='(?i)^Windscribe';N='Windscribe';Url='https://windscribe.com/download';Note='Free plan with 10 GB a month.'}
    @{M='(?i)^NordVPN';N='NordVPN';Url='';Note=''}
    @{M='(?i)^ExpressVPN';N='ExpressVPN';Url='';Note=''}
    @{M='(?i)^Surfshark';N='Surfshark';Url='';Note=''}
    @{M='(?i)Private Internet Access';N='Private Internet Access';Url='';Note=''}
    @{M='(?i)^OpenVPN';N='OpenVPN';Url='';Note=''}
)

# Non-Microsoft recommendations shown on the page (owner's preference; research above).
$script:YumSecurityAdvice=[ordered]@{
    Antivirus='Want something other than Microsoft Defender? Bitdefender Antivirus Free uses the same engine as Bitdefender''s paid suites and scores at the top of independent lab tests. Avoid Avast / AVG (fined $16.5M by the US FTC in 2024 for selling users'' browsing data) and Kaspersky (banned in the US since 2024 - no updates there). Only ever run ONE real-time antivirus.'
    SecondOpinion='Free second-opinion scanners (scan only, next to your antivirus): Emsisoft Emergency Kit, ESET Online Scanner, Malwarebytes AdwCleaner (adware), Trellix Stinger, and ClamAV (open source).'
    Vpn='A VPN hides your traffic on public Wi-Fi and from your internet provider. Proton VPN (free, no data cap, open-source apps, audited) or Mullvad (paid, open-source app audited by Cure53, best for privacy).'
}
$script:YumSecurityLinks=[ordered]@{
    'Bitdefender Antivirus Free'='https://www.bitdefender.com/en-us/solutions/free'
    'Emsisoft Emergency Kit'='https://www.emsisoft.com/en/home/emergency-kit/'
    'ESET Online Scanner'='https://www.eset.com/int/home/online-scanner/'
    'Malwarebytes AdwCleaner'='https://www.malwarebytes.com/adwcleaner'
    'ClamAV (open source)'='https://www.clamav.net/downloads'
    'Proton VPN'='https://protonvpn.com/download'
    'Mullvad VPN'='https://mullvad.net/download'
}

function New-YumSecurityRow {
    param([string]$Area,[string]$Name,[string]$State,[string]$Text,[string]$Advice='',[string]$Action='',[string]$ActionText='',$Data=$null)
    # State: Good / Warning / Bad / Info. Action: an id the page knows how to run (never runs by itself).
    [pscustomobject]@{Area=$Area;Name=$Name;State=$State;Text=$Text;Advice=$Advice;Action=$Action;ActionText=$ActionText;Data=$Data
        StateText=$(switch($State){'Good'{'Good'};'Warning'{'Worth a look'};'Bad'{'Fix this'};default{'Info'}})}
}

function ConvertFrom-YumProductState {
    # Windows Security Center productState: bits 12-15 scanner on (1 or 3), bits 4-7 definitions out of date.
    param([uint32]$State)
    $scanner=($State -shr 12) -band 0xF; $defs=($State -shr 4) -band 0xF
    [pscustomobject]@{On=($scanner -eq 1 -or $scanner -eq 3);UpToDate=($defs -eq 0)}
}

function Get-YumAntivirusProducts {
    # Every antivirus registered with Windows Security Center (Bitdefender, ESET, Norton, Defender...).
    $out=@()
    try{
        foreach($p in @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction Stop)){
            $s=ConvertFrom-YumProductState ([uint32]$p.productState)
            $out+=[pscustomobject]@{Name=[string]$p.displayName;On=$s.On;UpToDate=$s.UpToDate;Exe=[string]$p.pathToSignedProductExe;IsMicrosoft=([string]$p.displayName -match '(?i)Windows Defender|Microsoft Defender')}
        }
    }catch{}
    return $out
}

function Get-YumSecurityChecks {
    # The status rows. Read-only, ~1-3 s (runs in the background). Works without administrator; a few details need it.
    $rows=New-Object System.Collections.Generic.List[object]
    $admin=$false; try{ $admin=Test-YumIsElevated }catch{}
    # --- Antivirus (any brand)
    $av=@(Get-YumAntivirusProducts)
    $on=@($av | Where-Object On)
    if($on.Count -eq 0){
        [void]$rows.Add((New-YumSecurityRow 'Protection' 'Antivirus' 'Bad' 'No antivirus is protecting this PC right now.' $script:YumSecurityAdvice.Antivirus 'links' 'Choose an antivirus'))
    } else {
        $stale=@($on | Where-Object { -not $_.UpToDate })
        $names=($on | ForEach-Object { if($_.IsMicrosoft){'Microsoft Defender (built into Windows)'}else{$_.Name} }) -join ', '
        $state=if($stale.Count){'Warning'}elseif($on.Count -gt 1 -and @($on | Where-Object { -not $_.IsMicrosoft }).Count -gt 1){'Warning'}else{'Good'}
        $text=('On: {0}.{1}{2}' -f $names,$(if($stale.Count){' Its virus list is out of date - open it and update.'}else{' Virus list up to date.'}),$(if(@($on | Where-Object { -not $_.IsMicrosoft }).Count -gt 1){' Two real-time antivirus programs fight each other and slow the PC - keep one.'}else{''}))
        $adv=if(@($on | Where-Object { -not $_.IsMicrosoft }).Count -eq 0){ $script:YumSecurityAdvice.Antivirus }else{ 'A third-party antivirus is protecting you; Windows turns Defender''s real-time scanning off by itself.' }
        [void]$rows.Add((New-YumSecurityRow 'Protection' 'Antivirus' $state $text $adv 'links' 'Other antivirus options'))
    }
    # --- Microsoft Defender details (only when it is the one protecting you)
    if(@($on | Where-Object IsMicrosoft).Count -and -not @($on | Where-Object { -not $_.IsMicrosoft }).Count){
        try{
            $m=Get-MpComputerStatus -ErrorAction Stop
            $age=[int]$m.AntivirusSignatureAge; $scan=[int]$m.QuickScanAge
            $st=if(-not $m.RealTimeProtectionEnabled){'Bad'}elseif($age -gt 3 -or $scan -gt 14){'Warning'}else{'Good'}
            [void]$rows.Add((New-YumSecurityRow 'Protection' 'Real-time scanning' $st ('Real-time protection {0} • virus list {1} • last quick scan {2}' -f $(if($m.RealTimeProtectionEnabled){'on'}else{'OFF'}),$(if($age -le 0){'from today'}else{"$age day(s) old"}),$(if($scan -gt 3650){'never'}elseif($scan -le 0){'today'}else{"$scan day(s) ago"})) '' 'quickscan' 'Run a quick scan'))
            if($m.PSObject.Properties['IsTamperProtected']){ [void]$rows.Add((New-YumSecurityRow 'Protection' 'Tamper protection' $(if($m.IsTamperProtected){'Good'}else{'Warning'}) $(if($m.IsTamperProtected){'On: malware cannot switch your protection off.'}else{'Off: malware could switch protection off.'}) $(if($m.IsTamperProtected){''}else{'Turn it on in Windows Security > Virus & threat protection settings.'}) 'open:windowsdefender://threatsettings' 'Open the setting')) }
            $pref=Get-MpPreference -ErrorAction Stop
            $pua=[int]$pref.PUAProtection
            [void]$rows.Add((New-YumSecurityRow 'Protection' 'Block adware and bundleware (PUA)' $(if($pua -eq 1){'Good'}else{'Warning'}) $(if($pua -eq 1){'On: unwanted apps (adware, toolbars, bundled junk) are blocked.'}elseif($pua -eq 2){'Audit only: unwanted apps are noted but not blocked.'}else{'Off: adware and bundled junk are not blocked.'}) 'Blocks the junk that installers sneak in - the same kind IObit and others warn about.' $(if($pua -ne 1){'pua'}else{''}) $(if($pua -ne 1){'Turn on (administrator)'}else{''})))
            $cfa=[int]$pref.EnableControlledFolderAccess
            [void]$rows.Add((New-YumSecurityRow 'Protection' 'Ransomware protection' $(if($cfa -eq 1){'Good'}else{'Info'}) $(if($cfa -eq 1){'Controlled folder access is on: unknown apps cannot change your documents and pictures.'}else{'Controlled folder access is off (the Windows default).'}) 'Your call: it stops ransomware from encrypting your folders, but you may need to allow some apps (games saving to Documents) once.' 'open:windowsdefender://ransomwareprotection' 'Open the setting'))
            if($admin -and @($pref.ExclusionPath).Count){
                $wide=@($pref.ExclusionPath | Where-Object { $_ -match '^[A-Za-z]:\\?$' -or $_ -match '(?i)\\(Temp|Downloads|AppData)\\?$' })
                [void]$rows.Add((New-YumSecurityRow 'Protection' 'Antivirus exclusions' $(if($wide.Count){'Bad'}else{'Info'}) ('{0} folder(s) are skipped by the scanner{1}' -f @($pref.ExclusionPath).Count,$(if($wide.Count){': '+($wide -join ', ')+' - malware adds exclusions like these to hide.'}else{'.'})) 'Check that you added every exclusion yourself.' 'open:windowsdefender://threatsettings' 'Open the setting'))
            }
        }catch{}
    }
    # --- Firewall
    try{
        $fw=@(Get-NetFirewallProfile -ErrorAction Stop)
        $off=@($fw | Where-Object { -not $_.Enabled } | ForEach-Object { [string]$_.Name })
        [void]$rows.Add((New-YumSecurityRow 'Protection' 'Firewall' $(if($off.Count){'Bad'}else{'Good'}) $(if($off.Count){'Off for: '+($off -join ', ')+'.'}else{'On for every network (home, work and public Wi-Fi).'}) $(if($off.Count){'Turn it back on - it blocks attacks from the network.'}else{''}) 'open:windowsdefender://network' 'Open firewall settings'))
    }catch{}
    # --- Administrator prompts
    try{
        $sys=Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction Stop
        $uac=[int]$sys.EnableLUA; $level=[int]$sys.ConsentPromptBehaviorAdmin
        $st=if($uac -ne 1){'Bad'}elseif($level -eq 0){'Bad'}else{'Good'}
        [void]$rows.Add((New-YumSecurityRow 'Windows' 'Administrator prompts (UAC)' $st $(if($uac -ne 1){'Off: any program can change Windows without asking.'}elseif($level -eq 0){'Set to "never notify": programs get administrator rights silently.'}else{'On: programs must ask before changing Windows.'}) $(if($st -ne 'Good'){'Set User Account Control back to the default level.'}else{''}) 'open:useraccountcontrolsettings' 'Open the setting'))
    }catch{}
    # --- Secure Boot, disk encryption, memory integrity
    try{ $sb=(Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction Stop).UEFISecureBootEnabled
         [void]$rows.Add((New-YumSecurityRow 'Windows' 'Secure Boot' $(if([int]$sb -eq 1){'Good'}else{'Warning'}) $(if([int]$sb -eq 1){'On: only signed software can start before Windows (stops boot-level malware).'}else{'Off: turn it on in the BIOS/UEFI settings.'}))) }catch{}
    try{
        $shell=New-Object -ComObject Shell.Application
        $bl=$shell.NameSpace(($env:SystemDrive+'\')).Self.ExtendedProperty('System.Volume.BitLockerProtection')
        # 1 = on, 2 = off, 3 = encrypting/decrypting or suspended, $null = not available on this edition/PC.
        $txt=switch([int]$bl){1{'On: the Windows drive is encrypted - a stolen laptop does not give your files away.'};3{'Paused or in progress.'};2{'Off: anyone with the drive can read your files.'};default{'Not available on this PC.'}}
        [void]$rows.Add((New-YumSecurityRow 'Windows' 'Disk encryption' $(switch([int]$bl){1{'Good'};2{'Warning'};default{'Info'}}) $txt $(if([int]$bl -eq 2){'Laptops: turn on Device encryption / BitLocker (Settings > Privacy & security). Keep the recovery key somewhere safe.'}else{''}) 'open:ms-settings:deviceencryption' 'Open the setting'))
    }catch{}
    try{
        $hv=Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' -ErrorAction SilentlyContinue
        $on2=($null -ne $hv -and [int]$hv.Enabled -eq 1)
        [void]$rows.Add((New-YumSecurityRow 'Windows' 'Memory integrity (core isolation)' 'Info' $(if($on2){'On.'}else{'Off.'}) 'Your call. It makes kernel malware harder, but it also blocks undervolting / overclocking tools such as ThrottleStop and some old drivers. If you tune your CPU or GPU, leaving it off is normal.' 'open:windowsdefender://coreisolation' 'Open the setting'))
    }catch{}
    # --- Network exposure
    try{ $rdp=[int](Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -ErrorAction Stop).fDenyTSConnections
         [void]$rows.Add((New-YumSecurityRow 'Network' 'Remote Desktop' $(if($rdp -eq 0){'Warning'}else{'Good'}) $(if($rdp -eq 0){'On: this PC accepts remote sign-ins from the network.'}else{'Off: nobody can sign in to this PC remotely.'}) $(if($rdp -eq 0){'Turn it off unless you use it (scammers and attackers target it).'}else{''}) $(if($rdp -eq 0){'open:ms-settings:remotedesktop'}else{''}) $(if($rdp -eq 0){'Open the setting'}else{''}))) }catch{}
    try{ $smb=Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\mrxsmb10' -ErrorAction SilentlyContinue
         if($null -ne $smb){ [void]$rows.Add((New-YumSecurityRow 'Network' 'Old file sharing (SMBv1)' $(if([int]$smb.Start -ne 4){'Bad'}else{'Good'}) $(if([int]$smb.Start -ne 4){'SMBv1 is installed and can run - the protocol WannaCry spread through.'}else{'SMBv1 is installed but disabled.'}) $(if([int]$smb.Start -ne 4){'Remove "SMB 1.0/CIFS File Sharing Support" in Windows Features.'}else{''}))) } }catch{}
    # --- Updates
    try{
        $last=@(Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1)
        if($last.Count){ $days=[int]((Get-Date)-[datetime]$last[0].InstalledOn).TotalDays
            [void]$rows.Add((New-YumSecurityRow 'Windows' 'Windows updates' $(if($days -gt 60){'Bad'}elseif($days -gt 35){'Warning'}else{'Good'}) ('Last update installed {0} ({1} days ago).' -f ([datetime]$last[0].InstalledOn).ToString('d MMM yyyy'),$days) $(if($days -gt 35){'Open Windows Update and install what is waiting - most attacks use holes that updates already fixed.'}else{''}) 'open:ms-settings:windowsupdate' 'Open Windows Update')) }
    }catch{}
    # --- VPN
    foreach($r in @(Get-YumVpnStatus)){ [void]$rows.Add($r) }
    return $rows.ToArray()
}

function Get-YumVpnStatus {
    # Connected VPN tunnels (any brand) and VPN apps installed but not connected.
    $rows=@()
    $up=@()
    try{
        foreach($n in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()){
            if($n.OperationalStatus -ne 'Up'){continue}
            $t=('{0} {1}' -f $n.Name,$n.Description)
            if($n.NetworkInterfaceType -eq 'Ppp' -or $t -match '(?i)\b(vpn|wireguard|wintun|openvpn|tap-windows|proton|nordlynx|mullvad|expressvpn|surfshark|windscribe|tailscale|zerotier)\b'){ $up+=$n.Description }
        }
    }catch{}
    $apps=@()
    try{ foreach($p in @(Get-YumInstalledPrograms)){ foreach($v in $script:YumSecurityVpnApps){ if([string]$p.Name -match $v.M){ $apps+=[pscustomobject]@{Name=$v.N;Exe=[string]$p.DisplayIcon;Location=[string]$p.InstallLocation} } } } }catch{}
    $apps=@($apps | Sort-Object Name -Unique)
    if($up.Count){
        $rows+=New-YumSecurityRow 'Network' 'VPN' 'Good' ('Connected: {0}.' -f (($up | Select-Object -Unique) -join ', ')) $script:YumSecurityAdvice.Vpn
    } elseif($apps.Count){
        $a=$apps[0]
        $rows+=New-YumSecurityRow 'Network' 'VPN' 'Info' ('{0} is installed but not connected.' -f (($apps | ForEach-Object Name) -join ', ')) ('Connect on public Wi-Fi (cafés, hotels, airports) or whenever you want privacy. '+$script:YumSecurityAdvice.Vpn) 'openapp' ('Open '+$a.Name) $a
    } else {
        $rows+=New-YumSecurityRow 'Network' 'VPN' 'Info' 'No VPN installed.' $script:YumSecurityAdvice.Vpn 'links' 'VPN options'
    }
    return $rows
}

# ------------------------------------------------------------------ own threat check
$script:YumThreatPathRx='(?i)\\(AppData\\Local\\Temp|Windows\\Temp|Downloads|Users\\Public|\$Recycle\.Bin|ProgramData)\\[^\\]+\.(exe|dll|scr|bat|cmd|vbs|js|ps1|hta)\b|\\AppData\\Roaming\\[^\\]+\.(exe|dll|scr|vbs|js|ps1|hta)\b'
$script:YumThreatCmdRx='(?i)(powershell|pwsh)(\.exe)?\b.*\s-(e|ec|en|enc|enco|encodedcommand)\s|\bmshta(\.exe)?\b.*(http|javascript|vbscript)|\bregsvr32(\.exe)?\b.*/i:\s*http|\brundll32(\.exe)?\b.*javascript|\bcertutil(\.exe)?\b.*-urlcache|\bbitsadmin(\.exe)?\b.*/transfer|(wscript|cscript)(\.exe)?\b.*\\(Temp|AppData|Downloads)\\'

function Test-YumThreatCommand {
    # Why a startup command looks like malware ('' = it does not). Pure text check, used by the tests too.
    param([string]$Command)
    if([string]::IsNullOrWhiteSpace($Command)){ return '' }
    if($Command -match $script:YumThreatCmdRx){ return 'runs a hidden or downloaded script (a trick malware uses)' }
    if($Command -match $script:YumThreatPathRx){ return 'starts a program straight from a temporary, download or shared folder (where malware drops itself)' }
    return ''
}

function Get-YumFileSigner {
    param([string]$Path)
    try{ $s=Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop; if($s.Status -eq 'Valid'){ return ([string]$s.SignerCertificate.Subject -replace '^CN="?([^",]+).*$','$1') } }catch{}
    return ''
}

function Get-YumExeFromCommand {
    param([string]$Command)
    $c=[Environment]::ExpandEnvironmentVariables($Command.Trim())
    if($c.StartsWith('"')){ $e=$c.IndexOf('"',1); if($e -gt 1){ return $c.Substring(1,$e-1) } }
    $m=[regex]::Match($c,'(?i)^(.+?\.(exe|com|bat|cmd|vbs|js|ps1|scr))(\s|$)'); if($m.Success){ return $m.Groups[1].Value }
    return ($c -split '\s+')[0]
}

function Get-YumThreatFindings {
    # Looks where malware hides. Returns findings with Severity (High / Medium / Low), Where, What, Why. Read-only.
    $out=New-Object System.Collections.Generic.List[object]
    function Add-Finding([string]$Sev,[string]$Where,[string]$What,[string]$Why,[string]$Path=''){ [void]$out.Add([pscustomobject]@{Severity=$Sev;Where=$Where;What=$What;Why=$Why;Path=$Path}) }
    # 1. Run / RunOnce keys and Startup folders (T1547.001).
    foreach($k in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run','HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce','HKLM:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'){
        try{
            $props=Get-ItemProperty -Path $k -ErrorAction Stop
            foreach($p in $props.PSObject.Properties){
                if($p.Name -like 'PS*'){continue}
                $cmd=[string]$p.Value; $why=Test-YumThreatCommand $cmd
                if($why){ $exe=Get-YumExeFromCommand $cmd; $sig=if([IO.File]::Exists($exe)){Get-YumFileSigner $exe}else{''}
                    Add-Finding $(if($sig){'Low'}else{'High'}) ('Starts with Windows ({0})' -f ($k -replace '^HK(CU|LM):\\Software\\','')) ('{0}: {1}' -f $p.Name,$cmd) ($why+$(if($sig){" - but it is signed by $sig"}else{' and it is not signed'})) $exe }
            }
        }catch{}
    }
    foreach($dir in @([Environment]::GetFolderPath('Startup'),[Environment]::GetFolderPath('CommonStartup'))){
        try{ foreach($f in [IO.Directory]::GetFiles($dir)){
            $ext=[IO.Path]::GetExtension($f).ToLowerInvariant()
            if($ext -in '.vbs','.js','.jse','.wsf','.hta','.ps1','.bat','.cmd','.scr'){ Add-Finding 'Medium' 'Startup folder' ([IO.Path]::GetFileName($f)) 'a script that runs at every sign-in (normal programs use shortcuts here)' $f }
            elseif($ext -eq '.lnk'){ try{ $t=(New-Object -ComObject WScript.Shell).CreateShortcut($f); $why=Test-YumThreatCommand ('"{0}" {1}' -f $t.TargetPath,$t.Arguments); if($why){ Add-Finding 'High' 'Startup folder' ([IO.Path]::GetFileName($f)) $why $t.TargetPath } }catch{} }
        } }catch{}
    }
    # 2. Scheduled tasks outside Microsoft's own folder (T1053.005).
    try{
        foreach($t in @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and $_.State -ne 'Disabled' })){
            foreach($a in @($t.Actions)){
                if(-not $a.PSObject.Properties['Execute']){continue}
                $cmd=('"{0}" {1}' -f [Environment]::ExpandEnvironmentVariables([string]$a.Execute),[string]$a.Arguments); $why=Test-YumThreatCommand $cmd
                if($why){ $exe=[Environment]::ExpandEnvironmentVariables([string]$a.Execute); $sig=if([IO.File]::Exists($exe)){Get-YumFileSigner $exe}else{''}
                    Add-Finding $(if($sig){'Low'}else{'High'}) 'Scheduled task' ('{0}{1}' -f $t.TaskPath,$t.TaskName) ($why+$(if($sig){" - signed by $sig"}else{''})) $exe }
            }
        }
    }catch{}
    # 3. Services running from user / temp folders (T1543.003).
    try{
        foreach($s in @(Get-CimInstance -ClassName Win32_Service -ErrorAction Stop)){
            $pn=[string]$s.PathName; if(-not $pn){continue}
            if($pn -match '(?i)\\(Users\\[^\\]+\\(AppData|Downloads|Desktop)|Windows\\Temp|ProgramData\\[^\\]+\.exe)'){
                $exe=Get-YumExeFromCommand $pn; $sig=if([IO.File]::Exists($exe)){Get-YumFileSigner $exe}else{''}
                Add-Finding $(if($sig){'Low'}else{'High'}) 'Windows service' ('{0} ({1})' -f $s.DisplayName,$s.Name) ('a service that runs from a user or temporary folder'+$(if($sig){" - signed by $sig"}else{' and is not signed'})) $exe
            }
        }
    }catch{}
    # 4. WMI event subscriptions that run commands or scripts (T1546.003) - almost never legitimate on a home PC.
    try{
        foreach($c in @(Get-CimInstance -Namespace 'root/subscription' -ClassName __EventConsumer -ErrorAction Stop)){
            $cls=[string]$c.CimClass.CimClassName
            if($cls -in 'CommandLineEventConsumer','ActiveScriptEventConsumer'){
                $what=if($cls -eq 'CommandLineEventConsumer'){[string]$c.CommandLineTemplate}else{'script: '+([string]$c.ScriptText).Substring(0,[Math]::Min(80,([string]$c.ScriptText).Length))}
                if($c.Name -match '(?i)^SCM Event Log Consumer$'){continue}
                Add-Finding 'High' 'Hidden WMI trigger' ('{0}: {1}' -f $c.Name,$what) 'a hidden trigger that runs a command by itself - a classic way malware survives restarts'
            }
        }
    }catch{}
    # 5. Hosts file redirecting well-known sites.
    try{
        $hosts=Join-Path $env:windir 'System32\drivers\etc\hosts'
        foreach($line in [IO.File]::ReadAllLines($hosts)){
            $l=$line.Trim(); if(-not $l -or $l.StartsWith('#')){continue}
            $parts=$l -split '\s+'; if($parts.Count -lt 2){continue}
            $ip=$parts[0]; $names=$parts[1..($parts.Count-1)] | Where-Object { $_ -notmatch '^#' }
            foreach($n in $names){
                if($n -match '(?i)(^|\.)(google|bing|microsoft|windowsupdate|update\.microsoft|bitdefender|malwarebytes|eset|kaspersky|avast|norton|mcafee|paypal|bank|amazon|apple|facebook|steam|discord|virustotal)\.' -and $ip -notin '0.0.0.0','127.0.0.1','::1'){
                    Add-Finding 'High' 'hosts file' ('{0} -> {1}' -f $n,$ip) 'sends a well-known site to a different address (used to fake bank or update sites)' $hosts
                }
            }
        }
    }catch{}
    # 6. A proxy or proxy script set for your account (redirects all web traffic).
    try{
        $is=Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop
        if([int]$is.ProxyEnable -eq 1 -and [string]$is.ProxyServer){ Add-Finding 'Medium' 'Web proxy' ([string]$is.ProxyServer) 'all your web traffic goes through this proxy - fine if you or your work set it up, a hijack if not' }
        if($is.PSObject.Properties['AutoConfigURL'] -and [string]$is.AutoConfigURL){ Add-Finding 'Medium' 'Web proxy script' ([string]$is.AutoConfigURL) 'a script decides where your web traffic goes - fine at work, a hijack at home' }
    }catch{}
    # 7. Browser policies that force extensions (adware installs itself this way).
    foreach($pk in 'HKLM:\SOFTWARE\Policies\Google\Chrome\ExtensionInstallForcelist','HKCU:\SOFTWARE\Policies\Google\Chrome\ExtensionInstallForcelist','HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist','HKCU:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist','HKLM:\SOFTWARE\Policies\BraveSoftware\Brave\ExtensionInstallForcelist'){
        try{ $p=Get-ItemProperty -Path $pk -ErrorAction Stop
             foreach($v in $p.PSObject.Properties){ if($v.Name -like 'PS*'){continue}; Add-Finding 'Medium' ('Browser policy ({0})' -f $(if($pk -match 'Edge'){'Edge'}elseif($pk -match 'Brave'){'Brave'}else{'Chrome'})) ([string]$v.Value) 'an extension the browser is forced to install and you cannot remove - adware does this; fine only on a work PC' } }catch{}
    }
    return @($out.ToArray() | Sort-Object @{Expression={ switch($_.Severity){'High'{0};'Medium'{1};default{2}} }})
}

# ------------------------------------------------------------------ ClamAV (open source, optional)
function Find-YumClamAv {
    foreach($d in @((Join-Path $env:ProgramFiles 'ClamAV'),(Join-Path ${env:ProgramFiles(x86)} 'ClamAV'))){ $f=Join-Path $d 'clamscan.exe'; if($d -and [IO.File]::Exists($f)){ return [pscustomobject]@{Folder=$d;ClamScan=$f;FreshClam=(Join-Path $d 'freshclam.exe')} } }
    $c=Get-Command clamscan.exe -ErrorAction SilentlyContinue
    if($c){ $d=Split-Path $c.Source; return [pscustomobject]@{Folder=$d;ClamScan=$c.Source;FreshClam=(Join-Path $d 'freshclam.exe')} }
    return $null
}

function Get-YumClamAvPaths {
    # YUMRAM keeps ClamAV's virus list in its own folder, so no administrator rights are needed to update it.
    $base=Join-Path $script:Yum.ConfigDirectory 'clamav'
    $db=Join-Path $base 'database'
    foreach($d in $base,$db){ if(-not [IO.Directory]::Exists($d)){ [void][IO.Directory]::CreateDirectory($d) } }
    $conf=Join-Path $base 'freshclam.conf'
    if(-not [IO.File]::Exists($conf)){ [IO.File]::WriteAllLines($conf,[string[]]@(('DatabaseDirectory "{0}"' -f $db),'DatabaseMirror database.clamav.net','Checks 1')) }
    return [pscustomobject]@{Base=$base;Database=$db;Config=$conf;Log=(Join-Path $base 'last-scan.txt')}
}

function ConvertFrom-YumClamScanOutput {
    # clamscan prints "C:\path\file.exe: Win.Trojan.Agent-123 FOUND" for each detection.
    param([string[]]$Lines)
    @($Lines | ForEach-Object { $m=[regex]::Match([string]$_,'^(.+?):\s+(.+?)\s+FOUND\s*$'); if($m.Success){ [pscustomobject]@{Path=$m.Groups[1].Value;Threat=$m.Groups[2].Value} } })
}

# ------------------------------------------------------------------ software updates (winget)
function ConvertFrom-YumWingetUpgradeTable {
    # Parses "winget upgrade" output: a header line (Name Id Version Available Source), a dashed line, then rows.
    # Columns are found from the header positions (the text is aligned), so names with spaces work.
    param([string[]]$Lines)
    $rows=@()
    $hi=-1; for($i=0;$i -lt $Lines.Count;$i++){ if($Lines[$i] -match '^\s*Name\s+Id\s+Version\s+Available'){ $hi=$i; break } }
    if($hi -lt 0){ return $rows }
    $h=$Lines[$hi]; $cId=$h.IndexOf('Id'); $cVer=$h.IndexOf('Version'); $cAv=$h.IndexOf('Available'); $cSrc=$h.IndexOf('Source')
    for($i=$hi+2;$i -lt $Lines.Count;$i++){
        $l=$Lines[$i]; if($l.Length -lt $cAv -or $l -match '^\d+ upgrades? available' -or $l -match '^-+$'){ continue }
        try{
            $name=$l.Substring(0,$cId).Trim(); $id=$l.Substring($cId,$cVer-$cId).Trim(); $ver=$l.Substring($cVer,$cAv-$cVer).Trim()
            $av=if($cSrc -gt 0 -and $l.Length -gt $cSrc){ $l.Substring($cAv,$cSrc-$cAv).Trim() }else{ $l.Substring($cAv).Trim() }
            if($name -and $id -and $id -notmatch '\s' -and $av){ $rows+=[pscustomobject]@{Name=$name;Id=$id;Version=$ver;Available=$av} }
        }catch{}
    }
    return $rows
}

function Get-YumOutdatedApps {
    # Programs with a newer version (winget, built into Windows 10/11). ~5-15 s; runs in the background.
    $w=Get-Command winget.exe -ErrorAction SilentlyContinue
    if(-not $w){ return [pscustomobject]@{Available=$false;Apps=@();Note='winget (App Installer) is not installed.'} }
    try{
        $prev=[Console]::OutputEncoding; [Console]::OutputEncoding=[Text.Encoding]::UTF8
        $out=@(& $w.Source upgrade --accept-source-agreements --disable-interactivity 2>$null)
        [Console]::OutputEncoding=$prev
        # winget prints progress with carriage returns; keep the last part of each line.
        $lines=@($out | ForEach-Object { ([string]$_ -split "`r")[-1] })
        return [pscustomobject]@{Available=$true;Apps=@(ConvertFrom-YumWingetUpgradeTable -Lines $lines);Note=''}
    }catch{ return [pscustomobject]@{Available=$false;Apps=@();Note=$_.Exception.Message} }
}
