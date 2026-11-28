#requires -Version 5.1
# 5.18.0: Security page (Core\Security.ps1 does the work). Everything is read in background runspaces; the window
# thread only shows results. Nothing changes until the user presses a button (and Windows asks where it must).

function Start-YumSecurityJob {
    param([hashtable]$State,[scriptblock]$Work,$Argument,[scriptblock]$Done)
    $ps=[powershell]::Create()
    [void]$ps.AddScript({
        param([string]$Root,$Y,[string]$WorkText,$Arg)
        foreach($m in 'Core\Logging.ps1','Core\Config.ps1','Core\Elevation.ps1','Core\Uninstaller.ps1','Core\Security.ps1'){ . (Join-Path $Root $m) }
        $script:Yum=$Y
        & ([scriptblock]::Create($WorkText)) $Arg
    }.ToString()).AddArgument([string]$script:Yum.Root).AddArgument($script:Yum).AddArgument($Work.ToString()).AddArgument($Argument)
    $job=@{Ps=$ps;Handle=$ps.BeginInvoke();State=$State;Done=$Done}
    $State.Jobs=[int]$State['Jobs']+1   # 5.18.2: the shell shows the page as busy while any job runs
    $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromMilliseconds(300); $t.Tag=$job
    $t.Add_Tick({param($s,$e)
        $j=$s.Tag; if(-not $j.Handle.IsCompleted){return}; $s.Stop()
        $j.State.Jobs=[math]::Max(0,[int]$j.State['Jobs']-1)
        $res=@(); try{ $res=@($j.Ps.EndInvoke($j.Handle)) }catch{ try{Write-YumLogException -Context 'Security background work failed' -Exception $_.Exception}catch{} }
        try{$j.Ps.Dispose()}catch{}
        try{ & $j.Done $j.State $res }catch{ try{Write-YumLogException -Context 'Security page update failed' -Exception $_.Exception}catch{} }
    })
    $t.Start()
}

function Update-YumSecurityList {
    param([hashtable]$State)
    $ui=$State.Ui
    $rows=@(@($State.Checks)+@($State.Threats)+@($State.Updates) | Where-Object { $null -ne $_ })
    # Problems first, then the rest in their order.
    $rank=@{Bad=0;Warning=1;Info=2;Good=3}
    $rows=@($rows | Sort-Object @{Expression={ $rank[[string]$_.State] }},@{Expression={ [array]::IndexOf($rows,$_) }})
    $sel=$ui.Items.SelectedItem
    $ui.Items.ItemsSource=$null; $ui.Items.ItemsSource=$rows
    if($null -ne $sel){ foreach($r in $rows){ if([string]$r.Name -eq [string]$sel.Name -and [string]$r.Area -eq [string]$sel.Area){ $ui.Items.SelectedItem=$r; break } } }
    $bad=@($State.Checks | Where-Object { $_.State -eq 'Bad' }).Count; $warn=@($State.Checks | Where-Object { $_.State -eq 'Warning' }).Count
    $ui.SumState.Text=if(-not @($State.Checks).Count){'checking…'}elseif($bad){'Not protected'}elseif($warn){'Mostly'}else{'Protected'}
    $ui.SumFix.Text=('{0}' -f ($bad+$warn+@($State.Threats | Where-Object { $_.State -in 'Bad','Warning' }).Count))
    $found=@($State.Threats | Where-Object { $_.State -ne 'Good' }).Count
    $ui.SumThreat.Text=if($null -eq $State['ThreatDone']){'checking…'}elseif($found){('{0} found' -f $found)}else{'Nothing found'}
    # One status line for all three background reads (they finish in any order).
    $parts=@()
    if(@($State.Checks).Count){ $parts+=('{0} checks' -f @($State.Checks).Count) }else{ $parts+='checking protection…' }
    $parts+=$(if($null -eq $State['ThreatDone']){'threat check running…'}elseif($found){'threat check: {0} to look at' -f $found}else{'threat check: nothing suspicious'})
    $parts+=$(if($null -eq $State['UpdatesDone']){'looking for app updates…'}elseif($State.UpdatesAvailable){'{0} apps can be updated (winget)' -f @($State.Updates).Count}else{'app updates: winget not available'})
    if(-not [string]$State['Message']){ $ui.Details.Text=('{0}  •  {1:T}' -f ($parts -join '  •  '),(Get-Date)) }
    $ui.SumUpdates.Text=if($null -eq $State['UpdatesDone']){'checking…'}elseif(-not $State.UpdatesAvailable){'—'}else{('{0}' -f @($State.Updates).Count)}
}

function ConvertTo-YumThreatRow {
    param($F)
    $st=switch([string]$F.Severity){'High'{'Bad'};'Medium'{'Warning'};default{'Info'}}
    New-YumSecurityRow 'Threat check' ('{0}: {1}' -f $F.Where,$F.What) $st ('Looks suspicious: {0}.' -f $F.Why) $(if($F.Where -like 'Starts with Windows*' -or $F.Where -eq 'Startup folder'){'Turn it off in Startup apps (reversible), then scan the file with a second-opinion scanner. If you know the program, it is fine.'}elseif($F.Where -eq 'hosts file'){'Open the hosts file and remove the line if you did not add it (needs administrator).'}else{'If you do not recognise it, scan with a second-opinion scanner (links below) before removing anything.'}) $(if($F.Path){'openloc'}else{'links'}) $(if($F.Path){'Show the file'}else{'Second-opinion scanners'}) $F
}

function Start-YumSecurityLoad {
    param([hashtable]$State)
    $ui=$State.Ui
    $State.Checks=@(); $State.Threats=@(); $State.Updates=@(); $State.ThreatDone=$null; $State.UpdatesDone=$null; $State.UpdatesAvailable=$true
    $ui.Details.Text='Checking your protection and looking where malware hides…'
    Update-YumSecurityList -State $State
    Start-YumSecurityJob -State $State -Work { param($a) @(Get-YumSecurityChecks) } -Done {
        param($st,$res)
        $st.Checks=@($res | Where-Object { $null -ne $_ }); Update-YumSecurityList -State $st
    }
    Start-YumSecurityJob -State $State -Work { param($a) @(Get-YumThreatFindings) } -Done {
        param($st,$res)
        $st.Threats=@($res | Where-Object { $null -ne $_ } | ForEach-Object { ConvertTo-YumThreatRow $_ })
        if(-not $st.Threats.Count){ $st.Threats=@(New-YumSecurityRow 'Threat check' 'Threat check: nothing suspicious' 'Good' 'Startup entries, scheduled tasks, services, hidden WMI triggers, the hosts file, proxy settings and forced browser extensions look normal.' 'This is not a full virus scan - your antivirus does that. For a second opinion use one of the scanners below.' 'links' 'Second-opinion scanners') }
        $st.ThreatDone=$true; Update-YumSecurityList -State $st
    }
    Start-YumSecurityJob -State $State -Work { param($a) Get-YumOutdatedApps } -Done {
        param($st,$res)
        $r=@($res)[0]; $st.UpdatesDone=$true; $st.UpdatesAvailable=[bool]$r.Available
        $st.Updates=@($r.Apps | ForEach-Object { $row=New-YumSecurityRow 'Updates' $_.Name 'Warning' ('{0} -> {1} available' -f $_.Version,$_.Available) 'Old versions of browsers, Java, media players and the like are how most attacks get in. Updating keeps your settings.' 'update' ('Update to {0}' -f $_.Available) $_; $row.StateText='Update ready'; $row })
        Update-YumSecurityList -State $st
    }
}

function Update-YumSecurityExplanation {
    param([hashtable]$State)
    $ui=$State.Ui; $r=$ui.Items.SelectedItem
    if($null -eq $r){ return }
    $ui.ExplainTitle.Text=[string]$r.Name
    $ui.ExplainText.Text=[string]$r.Text
    $ui.ExplainAdviceLabel.Visibility=$(if([string]$r.Advice){'Visible'}else{'Collapsed'})
    $ui.ExplainAdvice.Text=[string]$r.Advice
    $ui.Act.Visibility=$(if([string]$r.Action -and $r.Action -ne 'links'){'Visible'}else{'Collapsed'})
    $ui.Act.Content=[string]$r.ActionText
    $ui.Act.Tag=$State
    $show=($r.Action -eq 'links') -or ($r.Name -in 'Antivirus','VPN') -or ($r.Area -eq 'Threat check')
    $ui.Links.ItemsSource=$(if($show){ @($script:YumSecurityLinks.GetEnumerator() | ForEach-Object { [pscustomobject]@{Name=('Open {0} website ›' -f $_.Key);Url=$_.Value} }) }else{ $null })
}

function Invoke-YumSecurityAction {
    param([hashtable]$State)
    $ui=$State.Ui; $r=$ui.Items.SelectedItem; if($null -eq $r){return}
    $a=[string]$r.Action
    try{
        if($a -like 'open:*'){ Start-Process $a.Substring(5); return }
        switch($a){
            'quickscan' {
                $mp=Join-Path $env:ProgramFiles 'Windows Defender\MpCmdRun.exe'
                if(-not [IO.File]::Exists($mp)){ $ui.Details.Text='Microsoft Defender is not available on this PC.'; return }
                Start-Process -FilePath $mp -ArgumentList '-Scan','-ScanType','1' -WindowStyle Hidden
                $ui.Details.Text='Quick scan started in the background (a few minutes). Windows Security shows the result.'
            }
            'pua' {
                # Windows asks for administrator approval; nothing happens if you say no.
                $p=Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList '-NoProfile','-WindowStyle','Hidden','-Command','Set-MpPreference -PUAProtection Enabled' -Verb RunAs -PassThru -ErrorAction Stop
                $p.WaitForExit(20000) | Out-Null
                $ui.Details.Text='Blocking of adware and bundleware turned on.'; Start-YumSecurityLoad -State $State
            }
            'openapp' {
                $d=$r.Data; $exe=[string]$d.Exe
                if($exe -and [IO.File]::Exists($exe) -and $exe -match '\.exe$'){ Start-Process -FilePath $exe } elseif([string]$d.Location -and [IO.Directory]::Exists([string]$d.Location)){ Start-Process explorer.exe -ArgumentList ('"{0}"' -f $d.Location) }
            }
            'openloc' {
                $f=[string]$r.Data.Path
                if($f -and [IO.File]::Exists($f)){ Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $f) } elseif($f){ $ui.Details.Text=('The file is not there any more: {0}' -f $f) }
            }
            'update' {
                $app=$r.Data
                $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,("Update {0} from {1} to {2}?`n`nwinget (built into Windows) downloads the official installer and runs it. The program may close while it updates; Windows may ask for permission." -f $app.Name,$app.Version,$app.Available),'YUMRAM - Update app',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Question)
                if($ans -ne [System.Windows.MessageBoxResult]::OK){ return }
                $w=(Get-Command winget.exe -ErrorAction Stop).Source
                $p=Start-Process -FilePath $w -ArgumentList 'upgrade','--id',$app.Id,'--exact','--silent','--accept-package-agreements','--accept-source-agreements','--disable-interactivity' -WindowStyle Minimized -PassThru
                $ui.Details.Text=('Updating {0}…' -f $app.Name)
                $State.UpdateProc=@{Proc=$p;App=$app}
                $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromSeconds(1); $t.Tag=$State
                $t.Add_Tick({param($s,$e) $st=$s.Tag; $u=$st.UpdateProc; if(-not $u.Proc.HasExited){ return }; $s.Stop()
                    $st.Ui.Details.Text=if($u.Proc.ExitCode -eq 0){ '{0} is updated to {1}.' -f $u.App.Name,$u.App.Available }else{ '{0} was not updated (winget code {1}). Try its own updater or the website.' -f $u.App.Name,$u.Proc.ExitCode }
                    if($u.Proc.ExitCode -eq 0){ $st.Updates=@($st.Updates | Where-Object { $_.Data.Id -ne $u.App.Id }); Update-YumSecurityList -State $st }
                })
                $t.Start()
            }
        }
    }catch{ $ui.Details.Text=('Not done: {0}' -f $_.Exception.Message) }
}

function Start-YumClamScan {
    param([hashtable]$State)
    $ui=$State.Ui
    $clam=Find-YumClamAv
    if($null -eq $clam){
        $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,"ClamAV is not installed.`n`nClamAV is a free, open-source virus scanner (Cisco Talos). YUMRAM can use it for a second-opinion scan of your Downloads folder. Honest note: it catches fewer threats than commercial antivirus (about 60% in an independent test), so it is a second opinion, not a replacement.`n`nOpen the official ClamAV download page?",'YUMRAM - ClamAV',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Information)
        if($ans -eq [System.Windows.MessageBoxResult]::OK){ Start-Process 'https://www.clamav.net/downloads' }
        return
    }
    $ui.ClamScan.IsEnabled=$false
    $ui.Details.Text='ClamAV: updating its virus list, then scanning your Downloads folder (can take several minutes)…'
    Start-YumSecurityJob -State $State -Argument $clam -Work {
        param($c)
        $p=Get-YumClamAvPaths
        & $c.FreshClam ('--config-file='+$p.Config) 2>&1 | Out-Null
        $dl=Join-Path $env:USERPROFILE 'Downloads'
        $out=@(& $c.ClamScan '-r' '-i' ('--database='+$p.Database) $dl 2>&1 | ForEach-Object { [string]$_ })
        try{ [IO.File]::WriteAllLines($p.Log,[string[]]$out) }catch{}
        [pscustomobject]@{Found=@(ConvertFrom-YumClamScanOutput -Lines $out);Summary=(($out | Where-Object { $_ -match '^(Scanned files|Infected files):' }) -join ', ');Log=$p.Log}
    } -Done {
        param($st,$res)
        $r=@($res)[0]; $st.Ui.ClamScan.IsEnabled=$true
        $hits=@($r.Found)
        foreach($h in $hits){
            $name='ClamAV: '+[IO.Path]::GetFileName([string]$h.Path)
            $text='ClamAV detected {0} in {1}.' -f $h.Threat,$h.Path
            $row=New-YumSecurityRow -Area 'Threat check' -Name $name -State 'Bad' -Text $text -Advice 'Do not open it. Delete it, or check it at virustotal.com first if you think it is a false alarm.' -Action 'openloc' -ActionText 'Show the file' -Data ([pscustomobject]@{Path=[string]$h.Path})
            $st.Threats=@(@($st.Threats | Where-Object { $_.State -ne 'Good' })+@($row))
        }
        Update-YumSecurityList -State $st
        $st.Ui.Details.Text=('ClamAV finished: {0}{1}. Full report: {2}' -f $r.Summary,$(if($hits.Count){''}else{' - nothing found'}),$r.Log)
    }
}

function Show-YumSecurity {
    try {
        [xml]$xaml=Read-YumXamlText -Path (Join-Path $script:Yum.Root 'UI\Xaml\Security.xaml')
        $window=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
        $ui=@{}
        foreach($n in 'Items','Reload','ClamScan','AdminPill','AdminText','SumState','SumFix','SumThreat','SumUpdates','ExplainTitle','ExplainText','ExplainAdviceLabel','ExplainAdvice','Act','Links','Close','Details'){ $ui[$n]=$window.FindName($n); if($null -eq $ui[$n]){ throw "Security page control missing: $n" } }
        $state=@{Window=$window;Ui=$ui;Checks=@();Threats=@();Updates=@();ThreatDone=$null;UpdatesDone=$null;UpdatesAvailable=$true;UpdateProc=$null;Jobs=0}
        $window.Tag=$state
        foreach($c in 'Items','Reload','ClamScan','Act','Close'){ $ui[$c].Tag=$state }
        if(Test-YumIsElevated){ $ui.AdminPill.Visibility='Collapsed' }else{ $ui.AdminText.Text='Not administrator: a few details are hidden' }
        if($null -eq (Find-YumClamAv)){ $ui.ClamScan.Content='Get ClamAV (open source)' }
        $ui.Items.Add_SelectionChanged({param($s,$e) try{ Update-YumSecurityExplanation -State $s.Tag }catch{} })
        $ui.Act.Add_Click({param($s,$e) try{ Invoke-YumSecurityAction -State $s.Tag }catch{} })
        $ui.Links.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent,[System.Windows.RoutedEventHandler]{param($s,$e)
            try{ $b=$e.OriginalSource; if($b -is [System.Windows.Controls.Button] -and [string]$b.Tag -match '^https://'){ Start-Process ([string]$b.Tag) } }catch{} })
        $ui.Reload.Add_Click({param($s,$e) try{ Start-YumSecurityLoad -State $s.Tag }catch{} })
        $ui.ClamScan.Add_Click({param($s,$e) try{ Start-YumClamScan -State $s.Tag }catch{} })
        $ui.Close.Add_Click({param($s,$e) $s.Tag.Window.Close() })
        Start-YumSecurityLoad -State $state
        if(-not (Enter-YumPage -Key 'Security' -Window $window -Persistent)){
            $window.Owner=$script:Yum.Window
            [void]$window.ShowDialog()
        }
    } catch { Write-YumLogException -Context 'Security page failed' -Exception $_.Exception; Show-YumMessage -Message ("Security could not be opened.`n`n{0}" -f $_.Exception.Message) -Title 'YUMRAM - Security' -Buttons 'OK' -Icon 'Error' }
}
