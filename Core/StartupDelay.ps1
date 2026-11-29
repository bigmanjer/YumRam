#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.27.0 (user: "beat the competitors"; Autoruns / Advanced SystemCare / Startup Delayer):
#  * Start later: a startup app is switched off the Windows way (StartupApproved, like Task Manager) and YUMRAM - which
#    starts with Windows - opens it itself a minute after you sign in, so the desktop is usable first. No administrator
#    and no scheduled task (Windows only lets administrators create those). "Start normally" undoes it exactly.
#  * Ready after sign-in: each time Windows starts, YUMRAM times how long after you sign in the PC settles (the
#    processor stays under 25 % for 6 seconds) and keeps the last 20, so you can see what startup changes did.

$script:YumDelayedDefaultSeconds=60

function Get-YumDelayedStartPath { return (Join-Path ([string]$script:Yum.ConfigDirectory) 'delayed-start.json') }
function Get-YumReadyHistoryPath { return (Join-Path ([string]$script:Yum.ConfigDirectory) 'ready-after-signin.json') }
function Get-YumStartupAppKey { param($App) return ('{0}|{1}|{2}' -f $App.HiveName,$App.ApprovedKey,$App.Name) }

function Get-YumDelayedStarts {
    try{ $p=Get-YumDelayedStartPath; if([IO.File]::Exists($p)){ $o=Get-Content -LiteralPath $p -Raw | ConvertFrom-Json; return @(@($o) | ForEach-Object { $_ } | Where-Object { $null -ne $_ }) } }catch{}
    return @()
}
function Save-YumDelayedStarts { param([object[]]$Items) [IO.File]::WriteAllText((Get-YumDelayedStartPath),(ConvertTo-Json -InputObject @($Items) -Depth 4),(New-Object Text.UTF8Encoding $false)) }
function Test-YumAppDelayed { param($App) $k=Get-YumStartupAppKey $App; return (@(Get-YumDelayedStarts | Where-Object { [string]$_.Key -eq $k }).Count -gt 0) }

function Test-YumCanDelay {
    # Run-key and Startup-folder apps (they have a command line); not Store tasks, sign-in tasks or locked apps.
    param($App)
    if($null -eq $App -or [bool]$App.Locked){ return $false }
    if([string]$App.ApprovedKey -in 'StoreTask','ScheduledTask'){ return $false }
    if([bool]$App.NeedsAdmin -and -not (Test-YumIsElevated)){ return $false }
    return (-not [string]::IsNullOrWhiteSpace([string]$App.Command))
}

function Set-YumStartupDelay {
    # -On: switch it off at startup (Task Manager's switch) and remember to open it later. -Off: undo exactly.
    param([Parameter(Mandatory=$true)]$App,[bool]$On=$true,[int]$Seconds=$script:YumDelayedDefaultSeconds)
    $key=Get-YumStartupAppKey $App
    $list=@(Get-YumDelayedStarts | Where-Object { [string]$_.Key -ne $key })
    if($On){
        if(-not (Test-YumCanDelay $App)){ return [pscustomobject]@{Success=$false;Reason=('{0} cannot be started later by YUMRAM (only programs from the Run list or the Startup folder can).' -f $App.Friendly)} }
        if($script:Yum.Config['StartWithWindows'] -eq $false){ return [pscustomobject]@{Success=$false;Reason='YUMRAM does not start with Windows on this PC, so it could not open the app later. Turn on "Start with Windows" in Settings first.'} }
        $r=Set-YumStartupAppEnabled -App $App -Enabled $false
        if(-not $r.Success){ return $r }
        $list+=[pscustomobject]@{Key=$key;Friendly=[string]$App.Friendly;Command=[string]$App.Command;ExePath=[string]$App.ExePath;Seconds=[math]::Max(15,[math]::Min(600,$Seconds));Added=(Get-Date).ToString('o')}
        Save-YumDelayedStarts -Items $list
        try{ Write-YumLog ('Startup: {0} now opens {1} s after sign-in (YUMRAM opens it).' -f $App.Friendly,$Seconds) }catch{}
        return [pscustomobject]@{Success=$true;Reason=('{0} now opens about {1} seconds after you sign in, once the desktop is ready. Undo: "Start normally".' -f $App.Friendly,$Seconds)}
    }
    Save-YumDelayedStarts -Items $list
    $r=Set-YumStartupAppEnabled -App $App -Enabled $true
    return [pscustomobject]@{Success=[bool]$r.Success;Reason=$(if($r.Success){'{0} starts with Windows again, straight away.' -f $App.Friendly}else{[string]$r.Reason})}
}

function Get-YumSignInTime {
    # When this Windows session's desktop started: the first Explorer of this session (no administrator needed).
    try{
        $sid=[Diagnostics.Process]::GetCurrentProcess().SessionId
        $ex=@(Get-Process -Name explorer -ErrorAction Stop | Where-Object { $_.SessionId -eq $sid } | ForEach-Object { try{ $_.StartTime }catch{} } | Where-Object { $_ } | Sort-Object)
        if($ex.Count){ return [datetime]$ex[0] }
    }catch{}
    return $null
}

function Get-YumCpuTotalPercent {
    try{ return [double](Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop).PercentProcessorTime }catch{ return -1 }
}

function Get-YumWindowsBootMs {
    # Windows' own boot time for this start (administrator only - the log is protected). 0 when not readable.
    try{
        $boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime
        $e=Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-Diagnostics-Performance/Operational';Id=100;StartTime=$boot} -MaxEvents 1 -ErrorAction Stop
        $x=[xml]$e.ToXml(); foreach($d in $x.Event.EventData.Data){ if($d.Name -eq 'BootTime'){ return [int]$d.'#text' } }
    }catch{}
    return 0
}

function Get-YumReadyHistory { try{ $p=Get-YumReadyHistoryPath; if([IO.File]::Exists($p)){ $o=Get-Content -LiteralPath $p -Raw | ConvertFrom-Json; return @(@($o) | ForEach-Object { $_ } | Where-Object { $null -ne $_ }) } }catch{}; return @() }
function Add-YumReadyHistory {
    param($Entry)
    $h=@(Get-YumReadyHistory | Where-Object { [string]$_.SignIn -ne [string]$Entry.SignIn })+@($Entry)
    $h=@($h | Select-Object -Last 20)
    try{ [IO.File]::WriteAllText((Get-YumReadyHistoryPath),(ConvertTo-Json -InputObject @($h) -Depth 3),(New-Object Text.UTF8Encoding $false)) }catch{}
}
function Get-YumReadySummary {
    # @{Last;Average;Count;Text} from the history; Text is $null when nothing was measured yet.
    $h=@(Get-YumReadyHistory | Where-Object { [int]$_.ReadySeconds -gt 0 })
    if(-not $h.Count){ return [pscustomobject]@{Last=0;Average=0;Count=0;BootMs=0;Text=$null} }
    $last=$h[-1]; $recent=@($h | Select-Object -Last 5); $avg=[math]::Round((@($recent | ForEach-Object { [int]$_.ReadySeconds }) | Measure-Object -Average).Average)
    $boot=0; try{ $boot=[int]$last.BootMs }catch{}
    $txt=('After sign-in your PC was ready in {0} s{1}{2}.' -f [int]$last.ReadySeconds,$(if($recent.Count -gt 1){' (last {0} starts: {1} s on average)' -f $recent.Count,$avg}else{''}),$(if($boot -gt 0){'; Windows itself took {0:N0} s to start' -f ($boot/1000)}else{''}))
    return [pscustomobject]@{Last=[int]$last.ReadySeconds;Average=$avg;Count=$h.Count;BootMs=$boot;Text=$txt}
}

function Invoke-YumStartupWatch {
    # Called from the window timer. Only works in the first minutes after you sign in (YUMRAM started with Windows):
    # times "ready after sign-in" and opens the delayed apps. Then it stops for the rest of the session.
    try{
        $w=$script:Yum['StartupWatch']
        if($null -eq $w){
            $signIn=Get-YumSignInTime
            $fresh=($null -ne $signIn -and ((Get-Date)-$signIn).TotalMinutes -lt 8)
            $w=@{Done=(-not $fresh);SignIn=$signIn;Calm=0;CalmSince=$null;Ready=$null;Next=0;Queue=@();Started=@();LastSample=[datetime]::MinValue}
            if($fresh){ $w.Queue=@(Get-YumDelayedStarts) }
            $script:Yum['StartupWatch']=$w
        }
        if($w.Done){ return }
        $now=Get-Date; $since=($now-[datetime]$w.SignIn).TotalSeconds
        # 1. Ready after sign-in: CPU under 25 % for three samples 2 s apart.
        if($null -eq $w.Ready -and ($now-$w.LastSample).TotalSeconds -ge 2){
            $w.LastSample=$now; $cpu=Get-YumCpuTotalPercent
            if($cpu -ge 0 -and $cpu -lt 25){ if($w.Calm -eq 0){ $w.CalmSince=$now }; $w.Calm++ }else{ $w.Calm=0 }
            if($w.Calm -ge 3){ $w.Ready=[math]::Max(1,[int](([datetime]$w.CalmSince)-[datetime]$w.SignIn).TotalSeconds) }
            elseif($since -gt 300){ $w.Ready=300 }
            if($null -ne $w.Ready){ Add-YumReadyHistory -Entry ([pscustomobject]@{SignIn=([datetime]$w.SignIn).ToString('o');ReadySeconds=[int]$w.Ready;Delayed=@($w.Queue).Count;BootMs=(Get-YumWindowsBootMs)}); try{ Write-YumLog ('Ready after sign-in: {0} s ({1} app(s) started later).' -f $w.Ready,@($w.Queue).Count) }catch{} }
        }
        # 2. Delayed apps: each one when its time has come, one every 3 seconds (never all at once).
        $q=@($w.Queue)
        if($q.Count -and ($now-[datetime]::FromBinary([int64]$w.Next)).TotalSeconds -ge 3){
            $due=$q | Where-Object { $since -ge [int]$_.Seconds } | Select-Object -First 1
            if($due){
                $w.Queue=@($q | Where-Object { $_ -ne $due }); $w.Next=$now.ToBinary()
                Start-YumDelayedApp -Item $due
            }
        }
        if($null -ne $w.Ready -and -not @($w.Queue).Count){ $w.Done=$true }
    }catch{ try{ Write-YumLogException -Context 'Startup watch failed' -Exception $_.Exception }catch{} }
}

function Start-YumDelayedApp {
    # Opens one delayed app exactly as its startup entry would have (same program and arguments), unless it already runs.
    param($Item)
    try{
        $cmd=Split-YumCommandLine -Command ([Environment]::ExpandEnvironmentVariables([string]$Item.Command))
        $file=[string]$cmd.File
        if(-not $file){ return }
        $running=$false; try{ if([string]$Item.ExePath){ $running=(@(Get-Process -ErrorAction SilentlyContinue | Where-Object { try{ [string]$_.Path -ieq [string]$Item.ExePath }catch{ $false } }).Count -gt 0) } }catch{}
        if($running){ return }
        $wd=$null; try{ if([IO.File]::Exists($file)){ $wd=[IO.Path]::GetDirectoryName($file) } }catch{}
        $p=@{FilePath=$file;ErrorAction='Stop'}; if([string]$cmd.Arguments){ $p.ArgumentList=[string]$cmd.Arguments }; if($wd){ $p.WorkingDirectory=$wd }
        Start-Process @p
        try{ Write-YumLog ('Startup: opened {0} after sign-in (delayed by YUMRAM).' -f $Item.Friendly) }catch{}
    }catch{ try{ Write-YumLog ('Startup: could not open {0} later: {1}' -f $Item.Friendly,$_.Exception.Message) }catch{} }
}
