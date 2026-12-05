#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.15.2: Disk cleanup page (Core\DiskCleanup.ps1 does the work). Measuring, cleaning and folder analysis run in a
# background runspace; the UI thread only polls and renders, like the Windows bloat page.

function Start-YumDiskWork {
    param([hashtable]$State,[scriptblock]$Work,$Argument,[scriptblock]$Done,[string]$Busy='Working…',[scriptblock]$Tick)
    $ps=[powershell]::Create()
    [void]$ps.AddScript({
        param($Shared,[string]$Root,$Arg,[string]$WorkText)
        foreach($m in 'Core\Logging.ps1','Core\Config.ps1','Core\Native.ps1','Core\DiskCleanup.ps1'){ . (Join-Path $Root $m) }
        $script:Yum=$Shared
        & ([scriptblock]::Create($WorkText)) $Arg
    }.ToString()).AddArgument($script:Yum).AddArgument([string]$script:Yum.Root).AddArgument($Argument).AddArgument($Work.ToString())
    $job=@{Ps=$ps;Handle=$ps.BeginInvoke();State=$State;Done=$Done;Tick=$Tick}
    $t=New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval=[TimeSpan]::FromMilliseconds(250)
    $t.Tag=$job
    $t.Add_Tick({param($s,$e)
        $j=$s.Tag
        if(-not $j.Handle.IsCompleted){ if($null -ne $j.Tick){ try{ & $j.Tick $j.State }catch{} }; return }
        $s.Stop()
        $res=$null
        try{ $res=$j.Ps.EndInvoke($j.Handle) }catch{ try{Write-YumLogException -Context 'Disk cleanup background work failed' -Exception $_.Exception}catch{} }
        try{$j.Ps.Dispose()}catch{}
        try{ & $j.Done $j.State $res }catch{ try{Write-YumLogException -Context 'Disk cleanup page update failed' -Exception $_.Exception}catch{} }
    })
    if($null -ne $State){ $State.Busy=$true; $State.Ui.Details.Text=$Busy; Update-YumDiskButtons -State $State }
    $t.Start()
}

function Set-YumCleanProgress {
    # 5.17.1 (user: "loading bar indicating when clean is finished, then update automatically"): a progress strip above
    # the list - which category is being cleaned, how many are done, time so far; then "finished", the list re-measures
    # by itself and the strip says when it is up to date.
    param([hashtable]$State)
    $p=$State['Progress']; $ui=$State.Ui
    $m=$State['Measure']
    if($null -eq $p -and $null -ne $m){
        # Measuring (opening the page, "Check again"): which category, how many of how many, found so far.
        $ui.CleanProgress.Visibility='Visible'
        $ui.CleanProgress.ToolTip='Measuring every category - nothing is removed. The list fills in when it is done.'
        $mt=[math]::Max(1,[int]$m.Total); $md=[math]::Min($mt,[int]$m.Done); $ms=[int]([DateTime]::Now-[datetime]$m.Started).TotalSeconds
        $ui.CleanProgressBar.IsIndeterminate=$false
        $ui.CleanProgressBar.Foreground=Get-YumBrush '#A855F7'
        $ui.CleanProgressBar.Value=$(if([int]$m.Total -gt 0){[math]::Min(99,100*($md+0.3)/$mt)}else{2})
        $ui.CleanProgressText.Text=('Measuring: {0}…' -f $(if([string]$m.Current){[string]$m.Current}else{'getting ready'}))
        $ui.CleanProgressCount.Text=$(if([int]$m.Total -gt 0){'{0} of {1}  •  {2} found  •  {3} s' -f $md,$mt,(Format-YumBytes ([double]$m.Found)),$ms}else{'{0} s' -f $ms})
        return
    }
    if($null -eq $p){ $ui.CleanProgress.Visibility='Collapsed'; return }
    $ui.CleanProgress.Visibility='Visible'
    $ui.CleanProgress.ToolTip=if([bool]$p.Finished){'Every ticked category is done; the list above was measured again. Details are under LAST CLEAN.'}else{'Cleaning one category at a time. Windows'' own tools (component store, Windows Disk Cleanup) can take a few minutes.'}
    $total=[math]::Max(1,[int]$p.Total); $done=[math]::Min($total,[int]$p.Done)
    $secs=[int]([DateTime]::Now-[datetime]$p.Started).TotalSeconds
    $time=if($secs -ge 60){'{0}:{1:00}' -f [int][math]::Floor($secs/60),($secs%60)}else{'{0} s' -f $secs}
    if(-not [bool]$p.Finished){
        $ui.CleanProgressBar.Foreground=Get-YumBrush '#A855F7'
        # Part of a step while a category runs, so the bar moves from the start.
        $ui.CleanProgressBar.Value=[math]::Min(99,100*($done+0.15)/$total)
        $now=if([string]$p.Current){[string]$p.Current}else{'Starting'}
        $ui.CleanProgressText.Text=('Cleaning: {0}{1}' -f $now,$(if([bool]$p.Slow){' (Windows tool, a few minutes)'}else{'…'}))
        $ui.CleanProgressCount.Text=('{0} of {1}  •  {2}  •  {3}' -f $done,$total,(Format-YumBytes ([double]$p.Freed)),$time)
        return
    }
    $ui.CleanProgressBar.Value=100
    $ui.CleanProgressBar.Foreground=Get-YumBrush '#34D399'
    if([bool]$p['Refreshing']){
        $ui.CleanProgressText.Text=('Finished - freed {0}. Updating the list…' -f (Format-YumBytes ([double]$p.Freed)))
    } else {
        $ui.CleanProgressText.Text=(' Finished - freed {0}. List updated.' -f (Format-YumBytes ([double]$p.Freed)))
    }
    if(-not $p['Took']){ $p.Took=$time }
    $ui.CleanProgressCount.Text=('took {1}' -f $total,$p.Took)
}

function Start-YumDiskClean {
    # Cleans the given categories in the background with the progress strip; then re-measures the list by itself.
    param([hashtable]$State,[string[]]$Keys)
    $st=$State; $rows=@($Keys)
    $prog=[hashtable]::Synchronized(@{Done=0;Total=$rows.Count;Current='';Slow=$false;Freed=0L;Finished=$false;Started=[DateTime]::Now})
    $st.Progress=$prog
    Set-YumCleanProgress -State $st
    Start-YumDiskWork -State $st -Busy ('Cleaning {0} categories…' -f $rows.Count) -Argument @{Keys=[string[]]$rows;Progress=$prog} -Work { param($a) Invoke-YumDiskCleanup -Keys $a.Keys -Progress $a.Progress } -Tick { param($st1) Set-YumCleanProgress -State $st1 } -Done {
        param($st2,$res)
        $st2.Busy=$false
        $x=@($res)[0]
        if($null -ne $st2['Progress']){ $st2.Progress.Finished=$true; $st2.Progress.Done=$st2.Progress.Total; $st2.Progress.Freed=[long]$x.Freed; $st2.Progress.Refreshing=$true; Set-YumCleanProgress -State $st2 }
        $lines=@($x.Rows | ForEach-Object { '{0}: {1}{2}' -f $_.Name,(Format-YumBytes $_.Freed),$(if($_.Skipped -gt 0){(' ({0:N0} in use, skipped)' -f $_.Skipped)}elseif($_.Note){' ('+$_.Note+')'}else{''}) })
        $msg=('Freed {0}. Windows drive free: {1} -> {2}.' -f (Format-YumBytes $x.Freed),(Format-YumBytes $x.DriveFreeBefore),(Format-YumBytes $x.DriveFreeAfter))
        $st2.Ui.LastResult.Text=($msg+[Environment]::NewLine+($lines -join [Environment]::NewLine))
        try{ Show-YumToast -Text $msg }catch{}
        Start-YumDiskMeasure -State $st2 -After $msg
    }
}

function Update-YumDiskButtons {
    param([hashtable]$State)
    $b=[bool]$State.Busy
    foreach($n in 'Reload','CleanSelected','UsageScan','UsageUp'){ $State.Ui[$n].IsEnabled=-not $b }
}

function Update-YumDiskSummary {
    param([hashtable]$State)
    $ui=$State.Ui
    $sel=@($State.Rows | Where-Object { -not $_.Locked })
    $ui.SumJunk.Text=Format-YumBytes (Get-YumSum $sel 'Bytes')
    try{ $d=New-Object IO.DriveInfo ($env:SystemDrive); $usedPct=100*(1-$d.AvailableFreeSpace/[double]$d.TotalSize); $ui.SumDrive.Text=('{0} of {1}' -f (Format-YumBytes $d.AvailableFreeSpace),(Format-YumBytes $d.TotalSize)); $ui.SumDriveBar.Value=$usedPct
         $ui.SumDriveBar.Foreground=Get-YumBrush $(if($usedPct -ge 90){'#F87171'}elseif($usedPct -ge 80){'#FBBF24'}else{'#7DD3FC'}) }catch{}
    # 5.27.3 (user: "disk cleanup for more than one drive"): the other drives' free space under the Windows drive.
    try{
        $sys=([string]$env:SystemDrive).TrimEnd('\').ToUpperInvariant()
        $others=@([IO.DriveInfo]::GetDrives() | Where-Object { try{ $_.IsReady -and $_.DriveType -in 'Fixed','Removable' -and $_.TotalSize -gt 0 -and $_.Name.TrimEnd('\').ToUpperInvariant() -ne $sys }catch{$false} })
        if($others.Count){
            $ui.SumDrivesMore.Text=(($others | ForEach-Object { '{0} {1} free' -f $_.Name.TrimEnd('\'),(Format-YumBytes $_.AvailableFreeSpace) }) -join '  •  ')
            $ui.SumDrivesMore.ToolTip=(($others | ForEach-Object { $pct=[math]::Round(100*(1-$_.AvailableFreeSpace/[double]$_.TotalSize)); '{0} {1}: {2} free of {3} ({4}% full)' -f $_.Name.TrimEnd('\'),$(if($_.VolumeLabel){$_.VolumeLabel}else{'Local disk'}),(Format-YumBytes $_.AvailableFreeSpace),(Format-YumBytes $_.TotalSize),$pct }) -join "`n")
            $ui.SumDrivesMore.Visibility='Visible'
        } else { $ui.SumDrivesMore.Visibility='Collapsed' }
    }catch{}
    $ui.SumFreed.Text=Format-YumBytes ([double]$script:Yum.Config['DiskCleanupFreedTotal'])
    $ui.AutoClean.IsChecked=[bool]$script:Yum.Config['DiskAutoClean']
    $last=[string]$script:Yum.Config['DiskCleanupLast']
    $ui.AutoLast.Text=if($last){'last clean '+([datetime]$last).ToString('d MMM HH:mm')}else{'never cleaned yet'}
}

function Get-YumDiskPickable {
    # Rows a tick can apply to: every category that is not locked (locked = needs administrator).
    # 5.16.3 (user: "Select all doesn't tick everything"): empty categories are ticked too - cleaning them does nothing.
    param([hashtable]$State)
    return @(@($State.Rows) | Where-Object { -not [bool]$_.Locked })
}
function Set-YumDiskPickAll {
    param([hashtable]$State,[bool]$On)
    foreach($r in Get-YumDiskPickable -State $State){ $r.Selected=$On; if($On){ $State.Picked[[string]$r.Key]=$true }else{ [void]$State.Picked.Remove([string]$r.Key) } }
    # Rebuild the list so every tick box shows its row again (a plain refresh did not always redraw them).
    try{ $sel=$State.Ui.Junk.SelectedIndex; $State.Ui.Junk.ItemsSource=$null; $State.Ui.Junk.ItemsSource=$State.Rows; $State.Ui.Junk.SelectedIndex=$sel }catch{}
    Update-YumDiskPickAll -State $State
}
function Update-YumDiskPickAll {
    param([hashtable]$State)
    try{ $p=@(Get-YumDiskPickable -State $State); $State.Ui.PickAll.IsChecked=($p.Count -gt 0 -and @($p | Where-Object { -not [bool]$_.Selected }).Count -eq 0) }catch{}
}

function Set-YumDiskRows {
    param([hashtable]$State,$Rows)
    $State.Rows=@($Rows | Where-Object { $null -ne $_ })
    $State.Picked=@{}; foreach($r in $State.Rows){ if([bool]$r.Selected){ $State.Picked[$r.Key]=$true } }
    $State.Ui.Junk.ItemsSource=$null
    $State.Ui.Junk.ItemsSource=$State.Rows
    Update-YumDiskPickAll -State $State
    Update-YumDiskSummary -State $State
}

function Start-YumDiskMeasure {
    param([hashtable]$State,[string]$After='')
    $State.After=$After
    # 5.27.3 (user: "loading bar on disk cleanup page"): measuring shows the same strip as cleaning, category by category.
    $State.Measure=[hashtable]::Synchronized(@{Total=0;Done=0;Current='';Found=0.0;Started=[DateTime]::Now})
    Set-YumCleanProgress -State $State
    Start-YumDiskWork -State $State -Busy 'Measuring caches and leftovers…' -Work { param($a) Measure-YumDiskJunk -Progress $a.Progress } -Argument @{Progress=$State.Measure} -Tick { param($st1) Set-YumCleanProgress -State $st1 } -Done {
        param($st,$res)
        $st.Busy=$false
        $st.Measure=$null; Set-YumCleanProgress -State $st
        Set-YumDiskRows -State $st -Rows @($res)
        # 5.17.1: the list is up to date again after a clean - say so on the progress strip.
        if($null -ne $st['Progress'] -and [bool]$st.Progress['Refreshing']){ $st.Progress.Refreshing=$false; Set-YumCleanProgress -State $st }
        $st.Ui.Details.Text=if($st.After){[string]$st.After}else{('Measured {0:T}. Tick what to clean, or click a line to read what it is.' -f (Get-Date))}
        Update-YumDiskButtons -State $st
    }
}

function Update-YumDiskExplanation {
    param([hashtable]$State)
    $ui=$State.Ui;$it=$ui.Junk.SelectedItem
    if($null -eq $it){ $ui.ExplainBody.Visibility='Collapsed'; return }
    $ui.ExplainBody.Visibility='Visible'
    $ui.ExplainTitle.Text=[string]$it.Name
    $ui.ExplainSub.Text=('{0}  •  {1}  •  advice: {2}' -f $it.SizeText,$it.SubTitle,$(if($it.Advice -eq 'Clean'){'Clean (recommended)'}else{'Your call'}))
    $ui.ExplainWhy.Text=[string]$it.Why
    $ui.ExplainEffect.Text=[string]$it.Effect
    $ui.ExplainUndo.Text=if($it.Key -eq 'Recycle'){'No. Emptying the Recycle Bin is permanent.'}else{'Nothing to undo: these are copies and leftovers that Windows or the program creates again when it needs them. Your own files are never in these folders.'}
}

function Start-YumDiskUsage {
    # 5.16.4 (user: "What's using my disk - that whole section doesn't really work"). Measured: a scan of C:\ took 85 s
    # on the test PC (983,000 files) and showed nothing until the very end. Now the folders below the path appear
    # at once and each one gets its size as soon as it is measured (biggest first), with progress, a Stop button,
    # and the last result is remembered (also after a restart).
    param([hashtable]$State,[string]$Path)
    if([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Container)){ $State.Ui.UsageStatus.Text='That folder does not exist.'; return }
    Stop-YumDiskUsage -State $State
    $State.Ui.UsagePath.Text=$Path
    $shared=[hashtable]::Synchronized(@{Path=$Path;Items=$null;Top=$null;Done=$false;Cancel=$false;Count=0;Measured=0;Denied=0;Error='';Started=(Get-Date);Types=[hashtable]::Synchronized(@{})})
    $ps=[powershell]::Create()
    [void]$ps.AddScript({
        param($S,[string]$Root)
        try{
            foreach($m in 'Core\Logging.ps1','Core\Config.ps1','Core\Native.ps1','Core\DiskCleanup.ps1'){ . (Join-Path $Root $m) }
            Initialize-YumDiskWalkType
            $path=[string]$S.Path
            $items=New-Object System.Collections.ArrayList
            $dirs=@(); try{ $dirs=@([IO.Directory]::GetDirectories($path)) }catch{}
            foreach($d in $dirs){
                try{ $a=[IO.File]::GetAttributes($d); if(($a -band [IO.FileAttributes]::ReparsePoint) -ne 0){ continue } }catch{ continue }
                [void]$items.Add(@{Name=[IO.Path]::GetFileName($d);Path=$d;IsFolder=$true;Bytes=[int64]-1;Files=[int64]0})
            }
            # Files directly in the folder (one quick pass, no sub-folders).
            $rootBytes=[int64]0;$rootFiles=[int64]0;$top=New-Object System.Collections.ArrayList
            # 5.24.0: kinds of files (TreeSize-style) - name -> @(bytes, files), filled as folders finish.
            $addKind={ param([string]$K,[int64]$B,[int64]$N) $cur=$S.Types[$K]; if($null -eq $cur){ $S.Types[$K]=@([int64]$B,[int64]$N) }else{ $S.Types[$K]=@(([int64]$cur[0]+$B),([int64]$cur[1]+$N)) } }
            try{ foreach($f in [IO.Directory]::GetFiles($path)){ try{ $fi=New-Object IO.FileInfo($f); $rootBytes+=$fi.Length; $rootFiles++; [void]$top.Add(@{Name=$fi.Name;Path=$fi.FullName;Bytes=[int64]$fi.Length;Modified=$fi.LastWriteTime}); & $addKind ([YumDiskWalk]::KindOf($fi.Extension)) ([int64]$fi.Length) 1 }catch{} } }catch{}
            [void]$items.Add(@{Name='(files directly in this folder)';Path=$path;IsFolder=$false;Bytes=$rootBytes;Files=$rootFiles})
            $S.Count=$items.Count-1; $S.Items=$items; $S.Top=$top
            foreach($it in @($items)){
                if($S.Cancel){ break }
                if(-not [bool]$it.IsFolder){ continue }
                try{
                    $u=[YumDiskWalk]::Analyze([string]$it.Path,50)
                    $it.Bytes=[int64]$u.Bytes; $it.Files=[int64]$u.Files; $S.Denied=[int]$S.Denied+[int]$u.Denied
                    foreach($kv in $u.TypeBytes.GetEnumerator()){ & $addKind ([string]$kv.Key) ([int64]$kv.Value) ([int64]$u.TypeFiles[$kv.Key]) }
                    foreach($tf in @($u.TopFiles)){ [void]$top.Add(@{Name=[string]$tf.Name;Path=[string]$tf.Path;Bytes=[int64]$tf.Bytes;Modified=$tf.Modified}) }
                    if($top.Count -gt 400){ $keep=@($top | Sort-Object { [int64]$_.Bytes } -Descending | Select-Object -First 50); $top.Clear(); foreach($k in $keep){ [void]$top.Add($k) } }
                }catch{ $it.Bytes=[int64]0 }
                $S.Measured=[int]$S.Measured+1
            }
        }catch{ $S.Error=$_.Exception.Message }
        $S.Done=$true
    }).AddArgument($shared).AddArgument([string]$script:Yum.Root)
    $State.Usage=@{Shared=$shared;Ps=$ps;Handle=$ps.BeginInvoke()}
    $State.Ui.UsageScan.Content='Stop'
    $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromMilliseconds(500); $t.Tag=$State
    $t.Add_Tick({param($s,$e)
        $st=$s.Tag; $u=$st.Usage
        if($null -eq $u){ $s.Stop(); return }
        try{ Show-YumDiskUsageResult -State $st -Shared $u.Shared }catch{}
        if([bool]$u.Shared.Done){ $s.Stop(); try{ Show-YumDiskUsageResult -State $st -Shared $u.Shared }catch{}; try{$u.Ps.Dispose()}catch{}; $st.Usage=$null; $st.Ui.UsageScan.Content='Scan'; try{ Save-YumDiskUsageResult -Shared $u.Shared }catch{} }
    })
    $t.Start()
    try{ Show-YumDiskUsageResult -State $State -Shared $shared }catch{}
}

function Stop-YumDiskUsage {
    param([hashtable]$State)
    try{ $u=$State['Usage']; if($null -ne $u){ $u.Shared.Cancel=$true } }catch{}
}

function Show-YumDiskUsageResult {
    # Draws the folder / file lists from a running or finished scan (or a saved one).
    param([hashtable]$State,$Shared,[string]$SavedNote='')
    $items=@($Shared.Items); if($items.Count -eq 0 -and -not [bool]$Shared.Done){ $State.Ui.UsageStatus.Text=('Listing {0} …' -f $Shared.Path); return }
    $known=[int64]0; foreach($it in $items){ if([int64]$it.Bytes -gt 0){ $known+=[int64]$it.Bytes } }
    $total=[math]::Max([double]1,[double]$known)
    $rows=@($items | Sort-Object @{Expression={ if([int64]$_.Bytes -lt 0){ -1 }else{ [int64]$_.Bytes } };Descending=$true} | ForEach-Object {
        $b=[int64]$_.Bytes
        [pscustomobject]@{Name=[string]$_.Name;Path=[string]$_.Path;IsFolder=[bool]$_.IsFolder;Bytes=$b
            SizeText=$(if($b -lt 0){'measuring…'}else{Format-YumBytes $b});Share=$(if($b -gt 0){[math]::Round(100*$b/$total,1)}else{0})
            FilesText=$(if($b -lt 0){''}else{'{0:N0} files' -f [int64]$_.Files})}
    })
    $State.Ui.UsageFolders.ItemsSource=$rows
    $files=@(@($Shared.Top) | Sort-Object { [int64]$_.Bytes } -Descending | Select-Object -First 50 | ForEach-Object {
        [pscustomobject]@{Name=[string]$_.Name;Path=[string]$_.Path;Folder=[IO.Path]::GetDirectoryName([string]$_.Path);Bytes=[int64]$_.Bytes;SizeText=(Format-YumBytes ([int64]$_.Bytes));Modified=$(try{([datetime]$_.Modified).ToString('yyyy-MM-dd')}catch{''})}
    })
    $State.Ui.UsageFiles.ItemsSource=$files
    # 5.24.0: kinds of files (TreeSize-style "what is it all?").
    try{
        $ty=$null; if($Shared -is [hashtable] -and $Shared.ContainsKey('Types')){ $ty=$Shared['Types']; if($ty -is [hashtable]){ $ty=$ty.Clone() } }   # Clone: a locked copy - the scan may still be adding to it elseif($null -ne $Shared.PSObject.Properties['Types']){ $ty=$Shared.Types }
        $kinds=@(); if($null -ne $ty){ $pairs=if($ty -is [hashtable]){ @($ty.GetEnumerator() | ForEach-Object { ,@([string]$_.Key,[int64]$_.Value[0],[int64]$_.Value[1]) }) }else{ @($ty.PSObject.Properties | ForEach-Object { ,@([string]$_.Name,[int64]$_.Value[0],[int64]$_.Value[1]) }) }
            $sum=[double]0; foreach($p in $pairs){ $sum+=[double]$p[1] }; $sum=[math]::Max([double]1,$sum)
            $kinds=@($pairs | Sort-Object { -[int64]$_[1] } | ForEach-Object { [pscustomobject]@{Name=$_[0];Bytes=$_[1];SizeText=(Format-YumBytes $_[1]);FilesText=('{0:N0} files' -f $_[2]);Share=[math]::Round(100*[double]$_[1]/$sum,1);ShareText=('{0:N0}%' -f (100*[double]$_[1]/$sum))} }) }
        $State.Ui.UsageTypes.ItemsSource=$kinds
    }catch{ try{ Write-YumLogException -Context 'File types view failed' -Exception $_.Exception }catch{} }
    $secs=[int]((Get-Date)-[datetime]$Shared.Started).TotalSeconds
    $denied=if([int]$Shared.Denied -gt 0){' {0} places Windows keeps private were skipped{1}.' -f $Shared.Denied,$(if(Test-YumIsElevated){''}else{' (run as administrator to include them)'})}else{''}
    $State.Ui.UsageStatus.Text=if($SavedNote){ $SavedNote }
        elseif(-not [bool]$Shared.Done){ 'Measuring {0} … {1} of {2} folders done ({3}, {4} s so far). The biggest appear at the top as they finish.' -f $Shared.Path,$Shared.Measured,$Shared.Count,(Format-YumBytes $known),$secs }
        elseif([bool]$Shared.Cancel){ 'Stopped. {0}: {1} measured so far.{2}' -f $Shared.Path,(Format-YumBytes $known),$denied }
        else{ '{0}: {1} in {2} folders, measured in {3} s.{4} Double-click a folder to look inside.' -f $Shared.Path,(Format-YumBytes $known),$Shared.Count,$secs,$denied }
}

function Get-YumDiskUsageSavePath { return (Join-Path $script:Yum.ConfigDirectory 'disk-usage-last.json') }

function Save-YumDiskUsageResult {
    param($Shared)
    if([bool]$Shared.Cancel){ return }
    $o=[ordered]@{Path=[string]$Shared.Path;Measured=(Get-Date).ToString('o');Count=[int]$Shared.Count;Denied=[int]$Shared.Denied
        Items=@(@($Shared.Items) | ForEach-Object { [ordered]@{Name=[string]$_.Name;Path=[string]$_.Path;IsFolder=[bool]$_.IsFolder;Bytes=[int64]$_.Bytes;Files=[int64]$_.Files} })
        Top=@(@($Shared.Top) | Sort-Object { [int64]$_.Bytes } -Descending | Select-Object -First 50 | ForEach-Object { [ordered]@{Name=[string]$_.Name;Path=[string]$_.Path;Bytes=[int64]$_.Bytes;Modified=$(try{([datetime]$_.Modified).ToString('o')}catch{''})} })
        Types=$(try{ $h=[ordered]@{}; foreach($kv in @($Shared['Types'].GetEnumerator())){ $h[[string]$kv.Key]=@([int64]$kv.Value[0],[int64]$kv.Value[1]) }; $h }catch{ [ordered]@{} })}
    [IO.File]::WriteAllText((Get-YumDiskUsageSavePath),($o | ConvertTo-Json -Depth 5),(New-Object Text.UTF8Encoding $false))
}

function Restore-YumDiskUsageResult {
    # The last finished scan, shown when the page opens (no new scan needed).
    param([hashtable]$State)
    try{
        $f=Get-YumDiskUsageSavePath; if(-not [IO.File]::Exists($f)){ return $false }
        $o=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        $sh=@{Path=[string]$o.Path;Items=@($o.Items | ForEach-Object { @{Name=$_.Name;Path=$_.Path;IsFolder=[bool]$_.IsFolder;Bytes=[int64]$_.Bytes;Files=[int64]$_.Files} });Top=@($o.Top | ForEach-Object { @{Name=$_.Name;Path=$_.Path;Bytes=[int64]$_.Bytes;Modified=$_.Modified} });Done=$true;Cancel=$false;Count=[int]$o.Count;Measured=[int]$o.Count;Denied=[int]$o.Denied;Started=(Get-Date);Types=@{}}
        try{ if($null -ne $o.PSObject.Properties['Types'] -and $o.Types){ foreach($p in $o.Types.PSObject.Properties){ $sh.Types[[string]$p.Name]=@([int64]$p.Value[0],[int64]$p.Value[1]) } } }catch{}
        $when=[datetime]$o.Measured
        $ago=((Get-Date)-$when); $agoText=if($ago.TotalMinutes -lt 60){'{0:N0} minutes ago' -f [math]::Max(1,$ago.TotalMinutes)}elseif($ago.TotalHours -lt 48){'{0:N0} hours ago' -f $ago.TotalHours}else{'on {0:d MMM}' -f $when}
        $State.Ui.UsagePath.Text=[string]$o.Path
        Show-YumDiskUsageResult -State $State -Shared $sh -SavedNote ('{0}: last measured {1}. Click Scan to measure again; double-click a folder to look inside.' -f $o.Path,$agoText)
        return $true
    }catch{ return $false }
}

# ------------------------------------------------------------------ 5.21.0: duplicate files
function Start-YumDuplicateScan {
    param([hashtable]$State)
    if($null -ne $State['DupPs']){ $State.DupShared.Cancel=$true; $State.Ui.DupStatus.Text='Stopping…'; return }
    $path=([string]$State.Ui.UsagePath.Text).Trim()
    if(-not $path -or -not [IO.Directory]::Exists($path)){ $State.Ui.DupStatus.Text='Type or pick a folder above first (for example your user folder).'; return }
    $sh=[hashtable]::Synchronized(@{Phase='Starting';Files=0;Total=0;Done=0;Groups=0;Cancel=$false})
    $State.DupShared=$sh; $State.Ui.DupScan.Content='Stop'; $State.Ui.DupRemove.IsEnabled=$false; $State.Ui.DupList.ItemsSource=$null
    $ps=[powershell]::Create()
    [void]$ps.AddScript({ param([string]$Root,[string]$Path,$S) foreach($m in 'Core\Logging.ps1','Core\DiskCleanup.ps1','Core\Duplicates.ps1'){ try{ . (Join-Path $Root $m) }catch{} }; $g=@(Find-YumDuplicateFiles -Path $Path -Shared $S); ,$g }).AddArgument([string]$script:Yum.Root).AddArgument($path).AddArgument($sh)
    $State.DupPs=$ps; $State.DupHandle=$ps.BeginInvoke(); $State.DupPath=$path
    $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromMilliseconds(400); $t.Tag=$State
    $t.Add_Tick({param($s,$e)
        $st=$s.Tag; $sh=$st.DupShared
        if(-not $st.DupHandle.IsCompleted){
            $st.Ui.DupStatus.Text=if($sh.Phase -eq 'Comparing files'){'Comparing files with the same size… {0} of {1} sizes checked, {2} duplicate groups so far.' -f $sh.Done,$sh.Total,$sh.Groups}else{'Listing files in {0}… {1:N0} files of 1 MB or more.' -f $st.DupPath,$sh.Files}
            return
        }
        $s.Stop(); $groups=@(); try{ $groups=@($st.DupPs.EndInvoke($st.DupHandle) | ForEach-Object { $_ }) }catch{}; try{ $st.DupPs.Dispose() }catch{}; $st.DupPs=$null
        $st.Ui.DupScan.Content='Find duplicates'
        $rows=@(ConvertTo-YumDuplicateRows -Groups $groups); $st.DupRows=$rows; $st.Ui.DupList.ItemsSource=$rows
        $waste=[long](($groups | Measure-Object Wasted -Sum).Sum)
        $st.Ui.DupStatus.Text=if([bool]$sh.Cancel){'Stopped. {0} duplicate groups found so far.' -f $groups.Count}elseif($groups.Count){'{0} file{2} exact copies - {1} could be freed. The oldest copy of each is kept; the others are ticked. Untick anything you want to keep.' -f $groups.Count,(Format-YumBytes $waste),$(if($groups.Count -eq 1){' has'}else{'s have'})}else{'No duplicate files of 1 MB or more in {0}.' -f $st.DupPath}
        Update-YumDupButton -State $st
    })
    $t.Start()
}

function Update-YumDupButton {
    param([hashtable]$State)
    $sel=@($State['DupRows'] | Where-Object { $null -ne $_ -and [bool]$_.Selected })
    $b=[long](($sel | Measure-Object Size -Sum).Sum)
    $State.Ui.DupRemove.IsEnabled=($sel.Count -gt 0 -and $null -eq $State['DupPs'])
    $State.Ui.DupRemove.Content=if($sel.Count){'Move {0} cop{1} to Recycle Bin ({2})' -f $sel.Count,$(if($sel.Count -eq 1){'y'}else{'ies'}),(Format-YumBytes $b)}else{'Move ticked copies to Recycle Bin'}
}
# ------------------------------------------------------------------ 5.22.1: tidy up (broken shortcuts, empty folders)
function Start-YumTidyScan {
    param([hashtable]$State)
    if($null -ne $State['TidyPs']){ return }
    $path=([string]$State.Ui.UsagePath.Text).Trim()
    $State.Ui.TidyScan.IsEnabled=$false; $State.Ui.TidyRemove.IsEnabled=$false; $State.Ui.TidyStatus.Text='Looking for broken shortcuts and empty folders…'
    $ps=[powershell]::Create()
    [void]$ps.AddScript({ param([string]$Root,[string]$Path) foreach($m in 'Core\Logging.ps1','Core\DiskCleanup.ps1','Core\Duplicates.ps1'){ try{ . (Join-Path $Root $m) }catch{} }
        $rows=New-Object System.Collections.Generic.List[object]
        foreach($r in @(Find-YumBrokenShortcuts)){ $r | Add-Member Selected $true -Force; $rows.Add($r) }
        if($Path -and [IO.Directory]::Exists($Path)){ foreach($r in @(Find-YumEmptyFolders -Path $Path)){ $r | Add-Member Selected $false -Force; $rows.Add($r) } }
        $rows.ToArray() }).AddArgument([string]$script:Yum.Root).AddArgument($path)
    $State.TidyPs=$ps; $State.TidyHandle=$ps.BeginInvoke(); $State.TidyPath=$path
    $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromMilliseconds(400); $t.Tag=$State
    $t.Add_Tick({param($s,$e)
        $st=$s.Tag; if(-not $st.TidyHandle.IsCompleted){ return }
        $s.Stop(); $rows=@(); try{ $rows=@($st.TidyPs.EndInvoke($st.TidyHandle) | ForEach-Object { $_ }) }catch{}; try{ $st.TidyPs.Dispose() }catch{}; $st.TidyPs=$null
        $st.TidyRows=$rows; $st.Ui.TidyList.ItemsSource=$rows; $st.Ui.TidyScan.IsEnabled=$true
        $b=@($rows | Where-Object { $_.Kind -eq 'Broken shortcut' }).Count; $f=@($rows | Where-Object { $_.Kind -eq 'Empty folder' }).Count
        $st.Ui.TidyStatus.Text=('{0} broken shortcut{1} (ticked) and {2} empty folder{3} in {4} (not ticked - programs sometimes expect their empty folders; tick only ones you recognise).' -f $b,$(if($b -eq 1){''}else{'s'}),$f,$(if($f -eq 1){''}else{'s'}),$(if($st.TidyPath){$st.TidyPath}else{'-'}))
        Update-YumTidyButton -State $st
    })
    $t.Start()
}

function Update-YumTidyButton {
    param([hashtable]$State)
    $n=@($State['TidyRows'] | Where-Object { $null -ne $_ -and [bool]$_.Selected }).Count
    $State.Ui.TidyRemove.IsEnabled=($n -gt 0); $State.Ui.TidyRemove.Content=$(if($n){'Move {0} to Recycle Bin' -f $n}else{'Move ticked to Recycle Bin'})
}
function Show-YumDiskCleanup {
    try {
        [xml]$xaml=Read-YumXamlText -Path (Join-Path $script:Yum.Root 'UI\Xaml\DiskCleanup.xaml')
        $window=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
        $ui=@{}
        foreach($n in 'UsageTypes','TidyScan','TidyRemove','TidyStatus','TidyList','DupScan','DupRemove','DupStatus','DupList','CleanProgress','CleanProgressText','CleanProgressCount','CleanProgressBar','PickAll','Junk','Reload','AdminPill','AdminText','RestartAdmin','SumJunk','SumDrive','SumDriveBar','SumDrivesMore','UsageExplorer','SumFreed','AutoClean','AutoLast','CleanSelected','UsagePath','UsageStatus','UsageScan','UsageUp','UsageOpen','UsageTabs','UsageFolders','UsageFiles','ExplainTitle','ExplainSub','ExplainWhy','ExplainBody','ExplainEffect','ExplainUndo','LastResult','OpenFolder','SeeDeleted','Close','Details'){$ui[$n]=$window.FindName($n);if($null -eq $ui[$n]){throw "Disk cleanup page control missing: $n"}}
        $state=@{Window=$window;Ui=$ui;Rows=@();Picked=@{};Busy=$false;Usage=$null;Progress=$null}
        $window.Tag=$state
        foreach($c in 'Junk','Reload','AutoClean','CleanSelected','UsageScan','UsageUp','UsageOpen','UsageFolders','UsageFiles','DupScan','DupRemove','DupList','TidyScan','TidyRemove','TidyList','Close'){$ui[$c].Tag=$state}
        if(Test-YumIsElevated){$ui.AdminPill.Visibility='Collapsed';$ui.RestartAdmin.Visibility='Collapsed'}else{$ui.AdminText.Text='Not administrator: Windows'' own files are locked'}
        $ui.RestartAdmin.Add_Click({ try{ [void](Restart-YumAsAdministrator) }catch{} })
        $ui.UsagePath.Text=($env:SystemDrive+'\')
        # 5.16.4: show the last measured result right away, or say how to start.
        if(-not (Restore-YumDiskUsageResult -State $state)){ $ui.UsageStatus.Text=('Click Scan to see what is using {0} - folders appear as soon as each one is measured (a whole drive takes about a minute).' -f $ui.UsagePath.Text) }
        # Tick boxes live in the list rows; one handler for all of them.
        $ui.Junk.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent,[System.Windows.RoutedEventHandler]{param($s,$e)
            try{ $cb=$e.OriginalSource; if($cb -is [System.Windows.Controls.CheckBox]){ $st=$s.Tag; $k=[string]$cb.Tag; if([bool]$cb.IsChecked){$st.Picked[$k]=$true}else{[void]$st.Picked.Remove($k)}
                # 5.16.2 (user: "when I tick one and scroll, it unticks"): the list reuses row visuals while scrolling and
                # re-reads Selected from the row, so the row itself must remember the tick.
                foreach($r in @($st.Rows)){ if([string]$r.Key -eq $k){ $r.Selected=[bool]$cb.IsChecked } }
                Update-YumDiskPickAll -State $st } }catch{} })
        # 5.16.2 (user request): Select all / none.
        $ui.PickAll.Tag=$state
        $ui.PickAll.Add_Click({param($s,$e) try{ Set-YumDiskPickAll -State $s.Tag -On ([bool]$s.IsChecked) }catch{} })
        $ui.Junk.Add_SelectionChanged({param($s,$e)try{ Update-YumDiskExplanation -State $s.Tag }catch{}})
        $ui.Reload.Add_Click({param($s,$e) $s.Tag.Progress=$null; Set-YumCleanProgress -State $s.Tag; Start-YumDiskMeasure -State $s.Tag })
        $ui.AutoClean.Add_Click({param($s,$e) try{ Update-YumConfigValue -Name DiskAutoClean -Value ([bool]$s.IsChecked); Show-YumToast -Text $(if([bool]$s.IsChecked){'Automatic weekly clean on: only the safest leftovers.'}else{'Automatic weekly clean off.'}) }catch{} })
        $ui.CleanSelected.Add_Click({param($s,$e)
            $st=$s.Tag; if($st.Busy){return}
            $keys=@($st.Picked.Keys); $rows=@($st.Rows | Where-Object { $keys -contains $_.Key -and -not $_.Locked -and ($_.Bytes -gt 0 -or [string]$_.Special) })
            if($rows.Count -eq 0){ $st.Ui.Details.Text='Tick at least one category that has something to clean.'; return }
            $total=Format-YumBytes (Get-YumSum $rows 'Bytes')
            $names=($rows | ForEach-Object { '  •  {0}  ({1})' -f $_.Name,$_.SizeText }) -join [Environment]::NewLine
            $warn=if(@($rows | Where-Object { $_.Key -eq 'Recycle' }).Count){"`n`nThe Recycle Bin is emptied permanently."}else{''}
            if(@($rows | Where-Object { [string]$_.Special }).Count){ $total+=' plus what Windows'' own tools find (a few minutes)' }
            # 5.15.3: say which open programs hold caches - their files in use are skipped, so close them for the full result.
            try{ $open=@(Get-YumOpenCacheApps -Keys @($rows | ForEach-Object { $_.Key })); if($open.Count){ $warn+=("`n`nOpen now: {0}. Their files in use are skipped - close them first for the biggest result, or clean anyway." -f ($open -join ', ')) } }catch{}
            $r=[System.Windows.MessageBox]::Show($script:Yum.Window,("Clean about {0}?`n`n{1}{2}`n`nFiles in use are skipped. Your own files, cookies and passwords are never touched." -f $total,$names,$warn),'YUMRAM - Disk cleanup',[System.Windows.MessageBoxButton]::YesNo,[System.Windows.MessageBoxImage]::Question)
            if($r -ne [System.Windows.MessageBoxResult]::Yes){return}
            Start-YumDiskClean -State $st -Keys ([string[]]@($rows | ForEach-Object { $_.Key }))
        })
        $ui.TidyScan.Add_Click({param($s,$e) try{ Start-YumTidyScan -State $s.Tag }catch{ $s.Tag.Ui.TidyStatus.Text=$_.Exception.Message } })
        $ui.TidyList.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent,[System.Windows.RoutedEventHandler]{param($s,$e)
            try{ $cb=$e.OriginalSource; if($cb -is [System.Windows.Controls.CheckBox]){ $st=$s.Tag; foreach($r in @($st.TidyRows)){ if([string]$r.Path -eq [string]$cb.Tag){ $r.Selected=[bool]$cb.IsChecked } }; Update-YumTidyButton -State $st } }catch{} })
        $ui.TidyRemove.Add_Click({param($s,$e) try{
            $st=$s.Tag; $sel=@($st.TidyRows | Where-Object { [bool]$_.Selected }); if(-not $sel.Count){ return }
            $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,("Move {0} item{1} to the Recycle Bin?`n`n{2}" -f $sel.Count,$(if($sel.Count -eq 1){''}else{'s'}),(($sel | Select-Object -First 12 | ForEach-Object { '• '+$_.Kind+': '+$_.Name }) -join "`n")),'YUMRAM - Tidy up',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Question)
            if($ans -ne [System.Windows.MessageBoxResult]::OK){ return }
            $r=Remove-YumTidyItems -Rows $st.TidyRows
            $st.TidyRows=@($st.TidyRows | Where-Object { [IO.File]::Exists($_.Path) -or [IO.Directory]::Exists($_.Path) }); $st.Ui.TidyList.ItemsSource=$st.TidyRows
            $st.Ui.TidyStatus.Text=('{0} moved to the Recycle Bin.{1}' -f $r.Removed,$(if(@($r.Failed).Count){' Not moved: '+(@($r.Failed) -join ', ')}else{''})); Update-YumTidyButton -State $st }catch{ $s.Tag.Ui.TidyStatus.Text=$_.Exception.Message } })
        $ui.DupScan.Add_Click({param($s,$e) try{ Start-YumDuplicateScan -State $s.Tag }catch{ $s.Tag.Ui.DupStatus.Text=$_.Exception.Message } })
        $ui.DupList.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent,[System.Windows.RoutedEventHandler]{param($s,$e)
            try{ $cb=$e.OriginalSource; if($cb -is [System.Windows.Controls.CheckBox]){ $st=$s.Tag; foreach($r in @($st.DupRows)){ if([string]$r.Key -eq [string]$cb.Tag){ $r.Selected=[bool]$cb.IsChecked } }; Update-YumDupButton -State $st } }catch{} })
        $ui.DupRemove.Add_Click({param($s,$e) try{
            $st=$s.Tag; $sel=@($st.DupRows | Where-Object { [bool]$_.Selected }); if(-not $sel.Count){ return }
            $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,("Move {0} duplicate cop{1} ({2}) to the Recycle Bin?`n`nOne copy of every file is always kept. You can restore them from the Recycle Bin." -f $sel.Count,$(if($sel.Count -eq 1){'y'}else{'ies'}),(Format-YumBytes ([long](($sel | Measure-Object Size -Sum).Sum)))),'YUMRAM - Duplicates',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Question)
            if($ans -ne [System.Windows.MessageBoxResult]::OK){ return }
            $r=Remove-YumDuplicateCopies -Rows $st.DupRows
            $st.DupRows=@($st.DupRows | Where-Object { [IO.File]::Exists($_.Path) }); $st.Ui.DupList.ItemsSource=$st.DupRows
            $st.Ui.DupStatus.Text=('{0} copies moved to the Recycle Bin, {1} freed.{2}' -f $r.Removed,(Format-YumBytes $r.Freed),$(if(@($r.Failed).Count){' Not moved: '+(@($r.Failed) -join ', ')}else{''}))
            Update-YumDupButton -State $st; try{ Show-YumToast -Text ('{0} freed' -f (Format-YumBytes $r.Freed)) }catch{} }catch{ $s.Tag.Ui.DupStatus.Text=$_.Exception.Message } })
        $ui.UsageScan.Add_Click({param($s,$e) if($null -ne $s.Tag['Usage']){ Stop-YumDiskUsage -State $s.Tag } else { Start-YumDiskUsage -State $s.Tag -Path ([string]$s.Tag.Ui.UsagePath.Text).Trim() } })
        $ui.UsageExplorer.Add_Click({param($s,$e) try{ Start-Process -FilePath (Join-Path $env:windir 'explorer.exe') -ArgumentList 'shell:MyComputerFolder' }catch{} })
        $ui.UsageUp.Add_Click({param($s,$e) try{ $p=[IO.Directory]::GetParent(([string]$s.Tag.Ui.UsagePath.Text).TrimEnd('\')); if($null -ne $p){ Start-YumDiskUsage -State $s.Tag -Path $p.FullName } }catch{} })
        $ui.UsageFolders.Add_MouseDoubleClick({param($s,$e) try{ $it=$s.SelectedItem; if($null -ne $it -and [bool]$it.IsFolder){ Start-YumDiskUsage -State $s.Tag -Path ([string]$it.Path) } }catch{} })
        $ui.UsageOpen.Add_Click({param($s,$e)
            try{ $st=$s.Tag; $it=if($st.Ui.UsageTabs.SelectedIndex -eq 1){$st.Ui.UsageFiles.SelectedItem}else{$st.Ui.UsageFolders.SelectedItem}
                 if($null -eq $it){ $st.Ui.Details.Text='Select a folder or file first.'; return }
                 $p=[string]$it.Path
                 if(Test-Path -LiteralPath $p -PathType Leaf){ Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $p) } elseif(Test-Path -LiteralPath $p){ Start-Process explorer.exe -ArgumentList ('"{0}"' -f $p) } }catch{} })
        $ui.OpenFolder.Tag=$state; $ui.SeeDeleted.Tag=$state
        $ui.OpenFolder.Add_Click({param($s,$e)
            try{ $it=$s.Tag.Ui.Junk.SelectedItem; if($null -eq $it){return}
                 if($it.Key -eq 'Recycle'){ Start-Process explorer.exe -ArgumentList 'shell:RecycleBinFolder'; return }
                 $roots=@($it.Roots); if($roots.Count -eq 0){ $s.Tag.Ui.Details.Text='Nothing to show: this category has nothing on this PC right now, or Windows'' own tool handles it.'; return }
                 foreach($r in @($roots | Select-Object -First 3)){ Start-Process explorer.exe -ArgumentList ('"{0}"' -f $r) }
                 if($roots.Count -gt 3){ $s.Tag.Ui.Details.Text=('Opened 3 of {0} folders: {1}' -f $roots.Count,($roots -join '; ')) } }catch{} })
        $ui.SeeDeleted.Add_Click({param($s,$e)
            try{ $p=Get-YumDiskCleanupLogPath; if(Test-Path -LiteralPath $p){ Start-Process notepad.exe -ArgumentList ('"{0}"' -f $p) } else { $s.Tag.Ui.Details.Text='Nothing has been cleaned yet.' } }catch{} })
        $ui.Close.Add_Click({param($s,$e)$s.Tag.Window.Close()})
        Update-YumDiskSummary -State $state
        Start-YumDiskMeasure -State $state
        if(-not (Enter-YumPage -Key 'DiskCleanup' -Window $window -Persistent)){
            $window.Owner=$script:Yum.Window
            [void]$window.ShowDialog()
        }
    } catch { Write-YumLogException -Context 'Disk cleanup page failed' -Exception $_.Exception; Show-YumMessage -Message ("Disk cleanup could not be opened.`n`n{0}" -f $_.Exception.Message) -Title 'YUMRAM - Disk cleanup' -Buttons 'OK' -Icon 'Error' }
}

function Invoke-YumDiskAutoCleanIfDue {
    # Called from the UI timer. At most one check every 30 minutes; runs only when turned on and a week has passed.
    try{
        if(((Get-Date)-[datetime]$script:Yum['LastDiskAutoCheck']).TotalMinutes -lt 30){return}
        $script:Yum['LastDiskAutoCheck']=Get-Date
        if(-not (Test-YumDiskAutoCleanDue)){return}
        if([bool]$script:Yum['DiskAutoRunning']){return}
        $script:Yum['DiskAutoRunning']=$true
        $keys=@(Get-YumDiskJunkCategories | Where-Object { $_.Auto } | ForEach-Object { $_.Key })
        Start-YumDiskWork -State $null -Argument ([string[]]$keys) -Work { param($a) Invoke-YumDiskCleanup -Keys $a -Automatic } -Done {
            param($st,$res)
            $script:Yum['DiskAutoRunning']=$false
            $x=@($res)[0]
            if($null -ne $x -and [double]$x.Freed -gt 0){ try{ Show-YumTrayNotice -Title 'YUMRAM disk clean' -Text ('Weekly clean freed {0} of old temporary files and leftovers.' -f (Format-YumBytes $x.Freed)) }catch{} }
        }
    }catch{ $script:Yum['DiskAutoRunning']=$false }
}
