#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.19.0: Updates page (Core\DeviceUpdates.ps1 + Get-YumOutdatedApps in Core\Security.ps1 do the work).
# Programs (winget), drivers and firmware (Windows Update's hardware catalogue), BIOS age, graphics drivers and
# waiting Windows updates - read in background runspaces; nothing is installed until a button is pressed.

function Start-YumUpdatesJob {
    param([hashtable]$State,[scriptblock]$Work,$Argument,[scriptblock]$Done)
    $ps=[powershell]::Create()
    [void]$ps.AddScript({
        param([string]$Root,$Y,[string]$WorkText,$Arg)
        foreach($m in 'Core\Logging.ps1','Core\Config.ps1','Core\Elevation.ps1','Core\Uninstaller.ps1','Core\Security.ps1','Core\DeviceUpdates.ps1'){ . (Join-Path $Root $m) }
        $script:Yum=$Y
        & ([scriptblock]::Create($WorkText)) $Arg
    }.ToString()).AddArgument([string]$script:Yum.Root).AddArgument($script:Yum).AddArgument($Work.ToString()).AddArgument($Argument)
    $job=@{Ps=$ps;Handle=$ps.BeginInvoke();State=$State;Done=$Done}
    $State.Jobs=[int]$State['Jobs']+1
    $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromMilliseconds(300); $t.Tag=$job
    $t.Add_Tick({param($s,$e)
        $j=$s.Tag; if(-not $j.Handle.IsCompleted){return}; $s.Stop()
        $j.State.Jobs=[math]::Max(0,[int]$j.State['Jobs']-1)
        $res=@(); try{ $res=@($j.Ps.EndInvoke($j.Handle)) }catch{ try{Write-YumLogException -Context 'Updates background work failed' -Exception $_.Exception}catch{} }
        try{$j.Ps.Dispose()}catch{}
        try{ & $j.Done $j.State $res }catch{ try{Write-YumLogException -Context 'Updates page update failed' -Exception $_.Exception}catch{} }
    })
    $t.Start()
}

function Update-YumUpdatesList {
    param([hashtable]$State)
    $ui=$State.Ui
    $rows=@(@($State.Apps)+@($State.Devices) | Where-Object { $null -ne $_ })
    $rank=@{Bad=0;Warning=1;Info=2;Good=3}
    # Waiting updates first - firmware, then drivers, then Windows, then programs - then the information lines.
    $kind=@{Firmware=0;Driver=1;Windows=2;Program=3}
    # A row that is updating / just updated keeps its place (its colour changes, not its position).
    $rows=@($rows | Sort-Object @{Expression={ if([string]$_.Action -in 'update','wu'){ 1 }else{ $rank[[string]$_.State] } }},@{Expression={ $kind[[string]$_.Area] }},@{Expression={ [array]::IndexOf($rows,$_) }})
    $sel=$ui.Items.SelectedItem
    foreach($r in $rows){ try{ if([bool]$r.Pickable){ $r.Selected=[bool]$State.Picked.ContainsKey([string]$r.Key) } }catch{} }
    $ui.Items.ItemsSource=$null; $ui.Items.ItemsSource=$rows
    $pick=@($rows | Where-Object { [bool]$_.Pickable }); $chosen=@($pick | Where-Object { [bool]$_.Selected })
    $ui.UpdatePicked.Content=$(if($chosen.Count){'Update selected ({0})' -f $chosen.Count}else{'Update selected'}); $ui.UpdatePicked.IsEnabled=($chosen.Count -gt 0 -and -not [bool]$State['Busy'])
    $ui.PickAll.IsChecked=($pick.Count -gt 0 -and $chosen.Count -eq $pick.Count); $ui.PickAll.IsEnabled=($pick.Count -gt 0 -and -not [bool]$State['Busy'])
    if($null -ne $sel){ foreach($r in $rows){ if([string]$r.Name -eq [string]$sel.Name -and [string]$r.Area -eq [string]$sel.Area){ $ui.Items.SelectedItem=$r; break } } }
    $ui.SumApps.Text=if($null -eq $State['AppsDone']){'checking…'}elseif(-not $State.AppsAvailable){'—'}else{('{0}' -f @($State.Apps | Where-Object { $_.Action -eq 'update' -and $_.StateText -ne 'Updated ✓' }).Count)}
    $drv=@($State.Devices | Where-Object { $_.Area -eq 'Driver' -and $_.Action -eq 'wu' }).Count
    $fw=@($State.Devices | Where-Object { $_.Area -eq 'Firmware' -and $_.Action -eq 'wu' }).Count
    $bios=$State.Devices | Where-Object { $_.Area -eq 'Firmware' -and $_.Action -ne 'wu' } | Select-Object -First 1
    $ui.SumDrivers.Text=if($null -eq $State['DevicesDone']){'checking…'}else{('{0}' -f $drv)}
    $ui.SumFirmware.Text=if($null -eq $State['DevicesDone']){'checking…'}elseif($fw){('{0} update{1}' -f $fw,$(if($fw -eq 1){''}else{'s'}))}elseif($bios){('{0}' -f $bios.Data.BiosVersion)}else{'—'}
    $win=$State.Devices | Where-Object { $_.Area -eq 'Windows' } | Select-Object -First 1
    $ui.SumWindows.Text=if($null -eq $State['DevicesDone']){'checking…'}elseif($win){('{0} waiting' -f @($win.Data).Count)}else{'Up to date'}
    $ui.UpdateAll.IsEnabled=(-not [bool]$State['Busy']) -and (@($State.Apps | Where-Object { $_.Action -eq 'update' }).Count -gt 0)
    if(-not [bool]$State['Busy'] -and -not [string]$State['Message']){
        $parts=@()
        $parts+=$(if($null -eq $State['AppsDone']){'looking for program updates…'}elseif($State.AppsAvailable){'{0} programs can be updated' -f @($State.Apps | Where-Object { $_.Action -eq 'update' }).Count}else{'program updates: winget is not installed'})
        $parts+=$(if($null -eq $State['DevicesDone']){'asking Windows Update for drivers and firmware…'}elseif([string]$State['DevicesNote']){'drivers: '+[string]$State.DevicesNote}else{'{0} driver and {1} firmware updates' -f $drv,$fw})
        $ui.Details.Text=('{0}  •  {1:T}' -f ($parts -join '  •  '),(Get-Date))
    }
}

function Start-YumUpdatesLoad {
    param([hashtable]$State)
    $State.Apps=@(); $State.Devices=@(); $State.AppsDone=$null; $State.DevicesDone=$null; $State.AppsAvailable=$true; $State.DevicesNote=''; $State.Message=''
    Update-YumUpdatesList -State $State
    Start-YumUpdatesJob -State $State -Work { param($a) Get-YumOutdatedApps } -Done {
        param($st,$res)
        $r=$res | Select-Object -First 1; if($null -eq $r){ $r=[pscustomobject]@{Available=$false;Apps=@();Note='The program check stopped.'} }; $st.AppsDone=$true; $st.AppsAvailable=[bool]$r.Available
        $st.Apps=@($r.Apps | ForEach-Object { New-YumUpdateRow -Area 'Program' -Name $_.Name -State 'Warning' -Text ('{0} -> {1} available' -f $_.Version,$_.Available) -Advice 'winget downloads the official installer from the program''s publisher and runs it quietly. Your settings stay. The program may close while it updates.' -Action 'update' -ActionText ('Update to {0}' -f $_.Available) -Data $_ })
        if(-not $st.AppsAvailable){ $st.Apps=@(New-YumUpdateRow -Area 'Program' -Name 'Program updates need winget' -State 'Info' -Text 'winget (App Installer) is not on this PC.' -Advice 'winget is free and open source. Install "App Installer" from the Microsoft Store to let YUMRAM update programs.' -Action 'open:https://apps.microsoft.com/detail/9NBLGGH4NNS1' -ActionText 'Get App Installer ›') }
        elseif(-not $st.Apps.Count){ $st.Apps=@(New-YumUpdateRow -Area 'Program' -Name 'Every program is up to date' -State 'Good' -Text 'winget found no newer versions.' -Advice 'Programs winget does not know (some games and tools) update themselves.' -StateText 'Up to date') }
        Update-YumUpdatesList -State $st
    }
    Start-YumUpdatesJob -State $State -Work { param($a) [pscustomobject]@{Offers=(Get-YumWindowsUpdateOffers);Firmware=(Get-YumFirmwareInfo);Gpus=@(Get-YumGraphicsDrivers)} } -Done {
        param($st,$res)
        $r=$res | Select-Object -First 1; $st.DevicesDone=$true; if($null -eq $r){ $st.DevicesNote='the check stopped - press Check again'; Update-YumUpdatesList -State $st; return }
        $st.DevicesNote=if(-not $r.Offers.Available){[string]$r.Offers.Note}else{''}
        $st.Devices=@(ConvertTo-YumDeviceUpdateRows -Offers $r.Offers -Firmware $r.Firmware -Gpus $r.Gpus)
        if($r.Offers.Available -and -not @($st.Devices | Where-Object { $_.Action -eq 'wu' }).Count){ $st.Devices=@(@(New-YumUpdateRow -Area 'Driver' -Name 'No driver or firmware updates waiting' -State 'Good' -Text 'Windows Update''s hardware catalogue has nothing newer for this PC.' -Advice 'The graphics driver and BIOS lines below show what you have; the makers'' pages may have newer versions sooner.' -StateText 'Up to date')+$st.Devices) }
        Update-YumUpdatesList -State $st
    }
}

function Update-YumUpdatesExplanation {
    param([hashtable]$State)
    $ui=$State.Ui; $r=$ui.Items.SelectedItem
    if($null -eq $r){ return }
    $ui.ExplainTitle.Text=[string]$r.Name
    $extra=''
    try{ if($r.Action -eq 'wu' -and [string]$r.Data.Description){ $extra="`n`n"+[string]$r.Data.Description } }catch{}
    $ui.ExplainText.Text=[string]$r.Text+$extra
    $ui.ExplainAdviceLabel.Visibility=$(if([string]$r.Advice){'Visible'}else{'Collapsed'})
    $ui.ExplainAdvice.Text=[string]$r.Advice
    $ui.Act.Visibility=$(if([string]$r.Action){'Visible'}else{'Collapsed'})
    $ui.Act.Content=[string]$r.ActionText
    $ui.Act.IsEnabled=-not [bool]$State['Busy']
    $ui.Act.Tag=$State
    Update-YumUpdateBusyUi -State $State
}

function Update-YumUpdateBusyUi {
    # 5.19.1 (user: the "Update to ..." button should turn into a loading bar showing the update): while something
    # installs, the action button is replaced by a bar with what is being installed, "n of N" and the time so far.
    param([hashtable]$State)
    $ui=$State.Ui
    if(-not [bool]$State['Busy']){ if($ui.ActBusy.Visibility -ne 'Collapsed'){ $ui.ActBusy.Visibility='Collapsed' }; return }
    $ui.Act.Visibility='Collapsed'; $ui.ActBusy.Visibility='Visible'
    $ui.ActBusyText.Text=[string]$State['BusyText']
    $secs=0; try{ $secs=[int]((Get-Date)-[datetime]$State['BusyStarted']).TotalSeconds }catch{}
    $time=if($secs -ge 60){'{0}:{1:00}' -f [int][math]::Floor($secs/60),($secs%60)}else{'{0} s' -f $secs}
    $p=$State['Progress']
    if($null -ne $p -and [int]$p.Total -gt 1){
        $ui.ActBusyBar.IsIndeterminate=$false; $ui.ActBusyBar.Value=[math]::Min(99,100.0*([int]$p.Done+0.5)/[int]$p.Total)
        $ui.ActBusyCount.Text=('{0} of {1}  •  {2}' -f [math]::Min([int]$p.Total,[int]$p.Done+1),[int]$p.Total,$time)
    } else {
        if(-not $ui.ActBusyBar.IsIndeterminate){ $ui.ActBusyBar.IsIndeterminate=$true }
        $ui.ActBusyCount.Text=$time
    }
}

function Set-YumUpdateRowState {
    # Shows in the list which program is updating now, and which are done or failed.
    param($Row,[string]$State,[string]$Text)
    if($null -eq $Row){ return }
    try{ $Row.State=$State; $Row.StateText=$Text }catch{}
}

function Start-YumProgramUpdates {
    # One or more winget updates, one after another, in the background; the shared progress bar shows Done/Total.
    param([hashtable]$State,[object[]]$Apps)
    $Apps=@($Apps | Where-Object { $null -ne $_ }); if(-not $Apps.Count){ return }
    $w=(Get-Command winget.exe -ErrorAction Stop).Source
    $State.Busy=$true; $State.BusyStarted=Get-Date
    $prog=[hashtable]::Synchronized(@{Done=0;Total=$Apps.Count;Current='';Finished=$false;Ok=0;Failed=@();Results=[System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))})
    $State.Progress=$prog
    $State.BusyText=('Updating {0} to {1}…' -f $Apps[0].Data.Name,$Apps[0].Data.Available)
    Set-YumUpdateRowState -Row $Apps[0] -State 'Info' -Text 'Updating…'
    $ui=$State.Ui; $ui.UpdateAll.IsEnabled=$false; $ui.Act.IsEnabled=$false
    Update-YumUpdatesList -State $State; Update-YumUpdateBusyUi -State $State
    $ui.Details.Text=('Updating {0} program{1}…' -f $Apps.Count,$(if($Apps.Count -eq 1){''}else{'s'}))
    $ps=[powershell]::Create()
    [void]$ps.AddScript({
        param([string]$Winget,$List,$P)
        foreach($a in $List){
            $P.Current=[string]$a.Name
            $proc=Start-Process -FilePath $Winget -ArgumentList 'upgrade','--id',([string]$a.Id),'--exact','--silent','--accept-package-agreements','--accept-source-agreements','--disable-interactivity' -WindowStyle Hidden -PassThru -Wait
            if($proc.ExitCode -eq 0){ $P.Ok=[int]$P.Ok+1 }else{ $P.Failed+=('{0} (code {1})' -f $a.Name,$proc.ExitCode) }
            [void]$P.Results.Add(($proc.ExitCode -eq 0))
            $P.Done=[int]$P.Done+1
        }
        $P.Finished=$true
    }).AddArgument($w).AddArgument(@($Apps | ForEach-Object { [pscustomobject]@{Name=[string]$_.Data.Name;Id=[string]$_.Data.Id} })).AddArgument($prog)
    $h=$ps.BeginInvoke()
    $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromMilliseconds(500); $t.Tag=@{State=$State;Ps=$ps;Handle=$h;Prog=$prog;Rows=$Apps;Shown=0}
    $t.Add_Tick({param($s,$e)
        $c=$s.Tag; $st=$c.State; $p=$c.Prog
        # Mark finished rows and the one now updating (only when it changes - no flicker).
        $n=@($p.Results).Count
        if($n -ne [int]$c.Shown){
            for($i=[int]$c.Shown;$i -lt $n -and $i -lt @($c.Rows).Count;$i++){ if($p.Results[$i]){ Set-YumUpdateRowState -Row $c.Rows[$i] -State 'Good' -Text 'Updated ✓' }else{ Set-YumUpdateRowState -Row $c.Rows[$i] -State 'Bad' -Text 'Not updated' } }
            if($n -lt @($c.Rows).Count){ $nx=$c.Rows[$n]; Set-YumUpdateRowState -Row $nx -State 'Info' -Text 'Updating…'; $st.BusyText=('Updating {0} to {1}…' -f $nx.Data.Name,$nx.Data.Available) }
            $c.Shown=$n; Update-YumUpdatesList -State $st
        }
        if(-not $c.Handle.IsCompleted){ $st.Ui.Details.Text=('Updating {0} ({1} of {2})…' -f $p.Current,([int]$p.Done+1),$p.Total); Update-YumUpdateBusyUi -State $st; return }
        $s.Stop(); try{ $c.Ps.EndInvoke($c.Handle) }catch{}; try{ $c.Ps.Dispose() }catch{}
        $st.Busy=$false; $st.Progress=$null
        Update-YumUpdateBusyUi -State $st; Update-YumUpdatesExplanation -State $st
        $msg=('{0} of {1} updated.' -f $p.Ok,$p.Total); if(@($p.Failed).Count){ $msg+=(' Not updated: {0}. Try the program''s own updater.' -f ($p.Failed -join ', ')) }
        $st.Message=$msg; $st.Ui.Details.Text=$msg
        try{ Show-YumToast -Text ('{0} of {1} programs updated' -f $p.Ok,$p.Total) }catch{}
        $p.Finished=$true
        foreach($r in @($c.Rows)){ if([string]$r.StateText -eq 'Updated ✓'){ [void]$st.Picked.Remove([string]$r.Key) } }
        # Ticked driver / firmware updates go next (one Windows permission prompt).
        $wu=@($st['PendingWu'] | Where-Object { $null -ne $_ }); $st.PendingWu=@(); if($wu.Count){ Start-YumWuInstallRun -State $st -Rows $wu }
        # Read the list again so updated programs drop off.
        Start-YumUpdatesJob -State $st -Work { param($a) Get-YumOutdatedApps } -Done { param($st2,$res) $r=$res | Select-Object -First 1; if($null -eq $r){ return }; $keep=$st2.Message; $st2.Apps=@($r.Apps | ForEach-Object { New-YumUpdateRow -Area 'Program' -Name $_.Name -State 'Warning' -Text ('{0} -> {1} available' -f $_.Version,$_.Available) -Advice 'winget downloads the official installer from the program''s publisher and runs it quietly. Your settings stay. The program may close while it updates.' -Action 'update' -ActionText ('Update to {0}' -f $_.Available) -Data $_ }); if(-not $st2.Apps.Count){ $st2.Apps=@(New-YumUpdateRow -Area 'Program' -Name 'Every program is up to date' -State 'Good' -Text 'winget found no newer versions.' -Advice '' -StateText 'Up to date') }; Update-YumUpdatesList -State $st2; $st2.Ui.Details.Text=$keep }
    })
    $t.Start()
}

function Start-YumWuInstallRun {
    # Driver / firmware updates from the Windows Update catalogue - one or several in one go (Windows asks for
    # administrator permission once). The action button turns into the progress bar while it works.
    param([hashtable]$State,[object[]]$Rows)
    $Rows=@($Rows | Where-Object { $null -ne $_ -and $_.Action -eq 'wu' }); if(-not $Rows.Count){ return }
    $ui=$State.Ui
    $job=Start-YumWuInstall -UpdateIds @($Rows | ForEach-Object { [string]$_.Data.UpdateId })
    $hasFw=@($Rows | Where-Object { $_.Area -eq 'Firmware' }).Count -gt 0
    $State.Busy=$true; $State.WuJob=$job; $ui.Act.IsEnabled=$false; $State.BusyStarted=Get-Date; $State.Progress=$null
    $State.BusyText=$(if($hasFw){'Installing - keep the charger plugged in…'}elseif($Rows.Count -eq 1){'Installing {0}…' -f $Rows[0].Name}else{'Installing {0} driver updates…' -f $Rows.Count})
    foreach($r in $Rows){ Set-YumUpdateRowState -Row $r -State 'Info' -Text 'Installing…' }
    Update-YumUpdatesList -State $State; Update-YumUpdateBusyUi -State $State
    $ui.Details.Text='Downloading and installing through Windows Update…'
    $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromSeconds(1); $t.Tag=@{State=$State;Rows=$Rows}
    $t.Add_Tick({param($s,$e) $c=$s.Tag; $st=$c.State; $j=$st.WuJob; if(-not $j.Proc.HasExited){ Update-YumUpdateBusyUi -State $st; return }; $s.Stop(); $st.Busy=$false; Update-YumUpdateBusyUi -State $st
        $res=$null; try{ $res=Get-Content -LiteralPath $j.ResultFile -Raw | ConvertFrom-Json; Remove-Item -LiteralPath $j.ResultFile -Force -ErrorAction SilentlyContinue }catch{}
        $n=@($c.Rows).Count
        $msg=if($null -eq $res){ 'Not installed (administrator permission was not given, or Windows Update stopped).' }elseif([int]$res.Done -gt 0){ '{0} of {1} installed.{2}' -f [int]$res.Done,$n,$(if($res.Reboot){' Restart the PC to finish.'}else{''}) }else{ 'Not installed: {0}' -f $(if([string]$res.Message){[string]$res.Message}else{'Windows Update reported an error.'}) }
        $st.Message=$msg; $st.Ui.Details.Text=$msg; try{ Show-YumToast -Text $msg }catch{}
        if($null -ne $res -and [int]$res.Done -ge $n){
            $ids=@($c.Rows | ForEach-Object { [string]$_.Data.UpdateId })
            $st.Devices=@($st.Devices | Where-Object { -not ($_.Action -eq 'wu' -and $ids -contains [string]$_.Data.UpdateId) })
            foreach($k in @($c.Rows | ForEach-Object { $_.Key })){ [void]$st.Picked.Remove($k) }
        } else { foreach($r in $c.Rows){ Set-YumUpdateRowState -Row $r -State 'Warning' -Text 'Update ready' } }
        Update-YumUpdatesList -State $st; Update-YumUpdatesExplanation -State $st
    })
    $t.Start()
}

function Set-YumUpdatesPickAll {
    param([hashtable]$State,[bool]$On)
    foreach($r in @(@($State.Apps)+@($State.Devices) | Where-Object { $null -ne $_ -and [bool]$_.Pickable })){ $r.Selected=$On; if($On){ $State.Picked[[string]$r.Key]=$true }else{ [void]$State.Picked.Remove([string]$r.Key) } }
    Update-YumUpdatesList -State $State
}

function Invoke-YumUpdatesAction {
    param([hashtable]$State)
    $ui=$State.Ui; $r=$ui.Items.SelectedItem; if($null -eq $r){return}
    $a=[string]$r.Action
    try{
        if($a -like 'open:*'){ Start-Process $a.Substring(5); return }
        switch($a){
            'update' {
                $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,("Update {0} from {1} to {2}?`n`nwinget downloads the official installer and runs it quietly. The program may close while it updates." -f $r.Data.Name,$r.Data.Version,$r.Data.Available),'YUMRAM - Update program',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Question)
                if($ans -eq [System.Windows.MessageBoxResult]::OK){ Start-YumProgramUpdates -State $State -Apps @($r) }
            }
            'wu' {
                $isFw=($r.Area -eq 'Firmware')
                $text=if($isFw){"Install this firmware update?`n`n{0}`n`nPlug in the charger and save your work. Do not turn the PC off while it installs; it will probably restart. Windows asks for administrator permission first." -f $r.Name}else{"Install this driver update?`n`n{0}`n`nWindows asks for administrator permission first; a restart may be needed." -f $r.Name}
                $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,$text,'YUMRAM - Install update',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Question)
                if($ans -eq [System.Windows.MessageBoxResult]::OK){ Start-YumWuInstallRun -State $State -Rows @($r) }
            }
        }
    }catch{ $ui.Details.Text=('Not done: {0}' -f $_.Exception.Message); $State.Busy=$false }
}

function Show-YumUpdates {
    try {
        [xml]$xaml=Read-YumXamlText -Path (Join-Path $script:Yum.Root 'UI\Xaml\Updates.xaml')
        $window=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
        $ui=@{}
        foreach($n in 'Items','Reload','UpdateAll','UpdatePicked','PickAll','AdminPill','AdminText','SumApps','SumDrivers','SumFirmware','SumWindows','ExplainTitle','ExplainText','ExplainAdviceLabel','ExplainAdvice','Act','ActBusy','ActBusyText','ActBusyBar','ActBusyCount','Close','Details'){ $ui[$n]=$window.FindName($n); if($null -eq $ui[$n]){ throw "Updates page control missing: $n" } }
        $state=@{Window=$window;Ui=$ui;Apps=@();Devices=@();AppsDone=$null;DevicesDone=$null;AppsAvailable=$true;DevicesNote='';Busy=$false;Jobs=0;Progress=$null;Message='';WuJob=$null;BusyText='';BusyStarted=(Get-Date);Picked=@{};PendingWu=@()}
        $window.Tag=$state
        foreach($c in 'Items','Reload','UpdateAll','UpdatePicked','PickAll','Act','Close'){ $ui[$c].Tag=$state }
        if(Test-YumIsElevated){ $ui.AdminPill.Visibility='Collapsed' }else{ $ui.AdminText.Text='Drivers and firmware ask Windows for permission' }
        $ui.Items.Add_SelectionChanged({param($s,$e) try{ Update-YumUpdatesExplanation -State $s.Tag }catch{} })
        $ui.Act.Add_Click({param($s,$e) try{ Invoke-YumUpdatesAction -State $s.Tag }catch{} })
        $ui.Reload.Add_Click({param($s,$e) try{ if(-not [bool]$s.Tag.Busy){ $s.Tag.Progress=$null; Start-YumUpdatesLoad -State $s.Tag } }catch{} })
        $ui.Items.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent,[System.Windows.RoutedEventHandler]{param($s,$e)
            try{ $cb=$e.OriginalSource; if($cb -is [System.Windows.Controls.CheckBox]){ $st=$s.Tag; $k=[string]$cb.Tag
                if([bool]$cb.IsChecked){ $st.Picked[$k]=$true }else{ [void]$st.Picked.Remove($k) }
                foreach($r in @(@($st.Apps)+@($st.Devices))){ if($null -ne $r -and [string]$r.Key -eq $k){ $r.Selected=[bool]$cb.IsChecked } }
                $sel=@(@($st.Apps)+@($st.Devices) | Where-Object { $null -ne $_ -and [bool]$_.Pickable -and [bool]$_.Selected }).Count
                $st.Ui.UpdatePicked.Content=$(if($sel){'Update selected ({0})' -f $sel}else{'Update selected'}); $st.Ui.UpdatePicked.IsEnabled=($sel -gt 0 -and -not [bool]$st.Busy)
                $all=@(@($st.Apps)+@($st.Devices) | Where-Object { $null -ne $_ -and [bool]$_.Pickable }).Count; $st.Ui.PickAll.IsChecked=($all -gt 0 -and $sel -eq $all) } }catch{} })
        $ui.PickAll.Add_Click({param($s,$e) try{ Set-YumUpdatesPickAll -State $s.Tag -On ([bool]$s.IsChecked) }catch{} })
        $ui.UpdatePicked.Add_Click({param($s,$e) try{
            $st=$s.Tag; if($st.Busy){ return }
            $rows=@(@($st.Apps)+@($st.Devices) | Where-Object { $null -ne $_ -and [bool]$_.Pickable -and [bool]$_.Selected })
            if(-not $rows.Count){ return }
            $apps=@($rows | Where-Object { $_.Action -eq 'update' }); $wu=@($rows | Where-Object { $_.Action -eq 'wu' })
            $fw=@($wu | Where-Object { $_.Area -eq 'Firmware' }).Count
            $txt=("Install {0} update{1}?`n`n{2}{3}`n`nPrograms update one after another, quietly (winget); drivers and firmware install together afterwards (Windows asks for permission once).{4}" -f $rows.Count,$(if($rows.Count -eq 1){''}else{'s'}),(($rows | Select-Object -First 14 | ForEach-Object { '• '+$_.Name }) -join "`n"),$(if($rows.Count -gt 14){"`n• …and {0} more" -f ($rows.Count-14)}else{''}),$(if($fw){"`n`nFirmware: plug in the charger and do not turn the PC off; it will probably restart."}else{''}))
            $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,$txt,'YUMRAM - Update selected',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Question)
            if($ans -ne [System.Windows.MessageBoxResult]::OK){ return }
            if($apps.Count){ $st.PendingWu=$wu; Start-YumProgramUpdates -State $st -Apps $apps } else { Start-YumWuInstallRun -State $st -Rows $wu } }catch{ $s.Tag.Ui.Details.Text=('Not done: {0}' -f $_.Exception.Message) } })
        $ui.UpdateAll.Add_Click({param($s,$e) try{
            $st=$s.Tag; $apps=@($st.Apps | Where-Object { $_.Action -eq 'update' }); if(-not $apps.Count -or $st.Busy){ return }
            $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,("Update {0} programs now?`n`n{1}`n`nOne after another, quietly, with the official installers (winget). Programs may close while they update." -f $apps.Count,(($apps | Select-Object -First 12 | ForEach-Object { '• '+$_.Name }) -join "`n")),'YUMRAM - Update all programs',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Question)
            if($ans -eq [System.Windows.MessageBoxResult]::OK){ Start-YumProgramUpdates -State $st -Apps $apps } }catch{ $s.Tag.Ui.Details.Text=('Not done: {0}' -f $_.Exception.Message) } })
        $ui.Close.Add_Click({param($s,$e) $s.Tag.Window.Close() })
        Start-YumUpdatesLoad -State $state
        if(-not (Enter-YumPage -Key 'Updates' -Window $window -Persistent)){
            $window.Owner=$script:Yum.Window
            [void]$window.ShowDialog()
        }
    } catch { Write-YumLogException -Context 'Updates page failed' -Exception $_.Exception; Show-YumMessage -Message ("Updates could not be opened.`n`n{0}" -f $_.Exception.Message) -Title 'YUMRAM - Updates' -Buttons 'OK' -Icon 'Error' }
}
