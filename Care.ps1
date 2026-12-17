function Get-LoaderArguments($dir,$cfg){
 $root=Join-Path $dir libraries
 if(![IO.Directory]::Exists($root)){return}
 $candidates=@(Get-ChildItem -LiteralPath $root -Filter win_args.txt -File -Recurse -EA SilentlyContinue)
 $version=if($cfg.loader -eq 'forge'){"$($cfg.mc)-$($cfg.loaderVersion)"}else{"$($cfg.loaderVersion)"}
 $family=if($cfg.loader -eq 'forge'){'net/minecraftforge/forge'}else{'net/neoforged/neoforge'}
 $valid=@($candidates|Where-Object {$_.FullName.Replace('\','/').Contains("/$family/")})
 $exact=@($valid|Where-Object {$_.Directory.Name -eq $version})
 if($exact.Count -eq 1){return $exact[0]}
 if($valid.Count -eq 1 -and (!$cfg.loaderVersion -or $cfg.loaderVersion -eq 'latest')){return $valid[0]}
 if($candidates.Count){throw 'Loader launch files do not match server.json. Run Auto Repair.'}
}
function Save-AtomicText($path,$value){
 $tmp=$path+'.'+[guid]::NewGuid().ToString('N')+'.part'
 try{
  Write-Utf8NoBom $tmp $value
  if([IO.File]::Exists($path)){
   $old=$tmp+'.old'
   [IO.File]::Replace($tmp,$path,$old)
   Remove-Item -LiteralPath $old -Force -EA SilentlyContinue
  }else{[IO.File]::Move($tmp,$path)}
 }finally{if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}}
}
function Enter-Launcher {
 try {
  $script:launcherHandle=[IO.File]::Open((Join-Path $Base '.launcher.lock'),'OpenOrCreate','ReadWrite','None')
 }catch{throw 'Another launcher may be open for this folder. Exit it first and check write access.'}
}
function Get-RamGuide($dir){
 $slots=[int](Get-Prop (Join-Path $dir 'server.properties') 'max-players' '10')
 $mods=@(Get-ChildItem -LiteralPath (Join-Path $dir 'mods') -Filter '*.jar' -File -EA SilentlyContinue).Count
 $plugins=@(Get-ChildItem -LiteralPath (Join-Path $dir 'plugins') -Filter '*.jar' -File -EA SilentlyContinue).Count
 $want=[Math]::Min(32,[int][Math]::Ceiling(1.7+0.08*$slots+0.028*$mods+0.015*$plugins))
 $total=0;$free=0
 try{
  $sys=Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
  $total=[Math]::Round($sys.TotalVisibleMemorySize/1MB,1)
  $free=[Math]::Round($sys.FreePhysicalMemory/1MB,1)
 }catch{
  if(Test-Path /proc/meminfo){
   $raw=Get-Content /proc/meminfo -Raw
   if($raw -match 'MemTotal:\s+(\d+)'){$total=[Math]::Round([double]$Matches[1]/1MB,1)}
   if($raw -match 'MemAvailable:\s+(\d+)'){$free=[Math]::Round([double]$Matches[1]/1MB,1)}
  }
 }
 $target=$want
 if($total -gt 0){$target=[Math]::Max(0,[Math]::Min([double]$want,[Math]::Floor([Math]::Min($total*0.7,$free-1))))}
 return @{gb=$target;total=$total;free=$free;want=$want;basis="$slots slots, $mods mods, $plugins plugins"}
}
function Test-CoreFiles($dir,$cfg){
 if($cfg.loader -in 'forge','neoforge'){
  $legacy=@(Get-ChildItem -LiteralPath $dir -File -Filter '*forge*.jar'|Where-Object {$_.Name -notmatch 'installer'})
  $argsFile=Get-LoaderArguments $dir $cfg
  if(!$argsFile){return ($legacy.Count -gt 0 -and (Test-ZipFile $legacy[0].FullName))}
  $argsText=[IO.File]::ReadAllText($argsFile.FullName)
  if(!$argsText.Trim()){return $false}
  foreach($m in [regex]::Matches($argsText,'libraries/[a-zA-Z0-9._+/-]+\.jar')){
   if($m.Value.Contains('..') -or ![IO.File]::Exists((Join-Path $dir $m.Value))){return $false}
  }
  return ($argsText -match 'libraries[/\\]')
 }
 $path=Join-Path $dir $Config.ServerJar
 if(![IO.File]::Exists($path) -or !(Test-ZipFile $path)){return $false}
 $jar=[IO.Compression.ZipFile]::OpenRead($path)
 try{return ($null -ne $jar.GetEntry('META-INF/MANIFEST.MF'))}finally{$jar.Dispose()}
}
function Get-HealthRows($dir,$cfg,$java=''){
 $props=Join-Path $dir $Config.PropsFile
 $plan=Get-RamGuide $dir
 $ram=[int]$cfg.ramGB
 if($ram -lt 1 -or $ram -gt 64 -or ($plan.total -and $ram -ge $plan.total)){"FAIL | RAM allocation $ram GB is invalid or too high. Use Smart RAM."}
 elseif($plan.total -and $ram -ge $plan.free){"WARN | $ram GB selected, $($plan.free) GB currently available. Close other apps."}
 else{"OK | RAM $ram GB | Suggested $($plan.gb) GB for $($plan.basis)"}
 $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($dir))
 $left=[Math]::Round($drive.AvailableFreeSpace/1GB,2)
 if($left -lt 0.25){"FAIL | Disk $left GB free. Free space before launch."}elseif($left -lt 3){"WARN | Disk $left GB free. Check backup space."}else{"OK | Disk $left GB free"}
 $required=Get-RequiredJava $cfg.mc
 if(!$java){$java=$cfg.javaPath}
 if(!$java){
  foreach($candidate in Find-JavaCandidates){
   $major=Get-JavaMajorOf $candidate
   if($major -ge $required -and ($required -ne 8 -or $major -eq 8)){$java=$candidate;break}
  }
 }
 if(!$java){"WARN | Java $required required. Start the server to run Java setup."}
 else{
  $major=Get-JavaMajorOf $java
  if($major -lt $required -or ($required -eq 8 -and $major -ne 8)){"FAIL | Java $required required. Choose a compatible Java in Server tools."}else{"OK | Java $major"}
 }
 $port=Get-Prop $props 'server-port' '25565'
 $socket=$null
 try{
  if([int]$port -notin 1..65535){throw 'Invalid port'}
  $socket=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Any,[int]$port)
  $socket.Start();"OK | Port $port available"
 }catch{"FAIL | Port $port unavailable. Change port or close the other server."}finally{if($socket){$socket.Stop()}}
 try{if(Test-CoreFiles $dir $cfg){'OK | Core launcher files'}else{'FAIL | Missing or unreadable core files. Use Auto Repair.'}}catch{"FAIL | $_"}
 if(!(Test-Path -LiteralPath $props)){'WARN | Missing server.properties. Use Auto Repair to restore settings.'}
 if(!(Test-Path -LiteralPath (Join-Path $dir 'eula.txt')) -or !(@(Get-Content -LiteralPath (Join-Path $dir 'eula.txt')) -match '^\s*eula\s*=\s*true\s*$')){'FAIL | Missing EULA acceptance. Review the Minecraft EULA first.'}
 try{Test-ModFolder $dir -Full;'OK | No blocking mod metadata conflicts detected'}catch{"FAIL | $_"}
}
function Save-SettingsPoint($dir){
 $root=Ensure-Sub $dir 'settings-history'
 $folder=Ensure-Sub $root ((Get-Date -Format yyyyMMdd-HHmmss-fff)+'-'+[guid]::NewGuid().ToString('N').Substring(0,5))
 foreach($leaf in 'server.json','server.properties'){
  $path=Safe-Child $dir $leaf
  if([IO.File]::Exists($path)){[IO.File]::Copy($path,(Join-Path $folder $leaf))}
 }
 return $folder
}
function Undo-Settings($dir){
 $root=Ensure-Sub $dir 'settings-history'
 $versions=@(Get-ChildItem -LiteralPath $root -Directory|Where-Object {$_.Name -match '^\d{8}-\d{6}-\d{3}-[a-f0-9]{5}$'}|Sort-Object Name -Descending)
 if(!$versions.Count){throw 'No settings snapshots yet.'}
 $n=Menu 'Undo settings | properties and RAM only' @($versions.Name)
 if($n -lt 0){return}
 $folder=Safe-Child $root $versions[$n].Name
 $prior=Get-Cfg $folder;$current=Get-Cfg $dir
 if($prior.mc -ne $current.mc -or $prior.loader -ne $current.loader){throw 'Snapshot belongs to another Minecraft version or loader.'}
 if((Ask 'Restore properties and RAM? This can change the active world and port. (yes/no)' 'no') -notmatch '^(yes|y)$'){return}
 $previous=Save-SettingsPoint $dir
 $src=Safe-Child $folder server.properties
 $dest=Safe-Child $dir server.properties
 try{
  if([IO.File]::Exists($src)){[IO.File]::Copy($src,$dest,$true)}
  Update-ServerJson $dir @{ramGB=[int]$prior.ramGB}
 }catch{
  foreach($leaf in 'server.json','server.properties'){if(Test-Path -LiteralPath (Join-Path $previous $leaf)){[IO.File]::Copy((Join-Path $previous $leaf),(Join-Path $dir $leaf),$true)}}
  throw
 }
 Write-Host 'Settings restored.'
}
function Show-Graph($dir){
 $records=@(Get-ChildItem -LiteralPath (Join-Path $dir 'mods') -File -Filter '*.jar' -EA SilentlyContinue|ForEach-Object {Read-ModRecord $_.FullName})
 $known=@{}
 foreach($m in $records){foreach($id in @($m.Ids)+@($m.Meta.Provided.Keys)){$known[$id]=$m.Name}}
 $cfg=Get-Cfg $dir
 $known.minecraft=$cfg.mc;$known.fabricloader=$cfg.loaderVersion;$known[$cfg.loader]=$cfg.loaderVersion;$known.java='Runtime'
 $rows=@(foreach($m in $records){
  if(!$m.Meta.Rules.Count){"$($m.Name) | No recognized rules | - | -"}
  foreach($rule in $m.Meta.Rules){
   $match=$known[$rule.Target];if(!$match){$match='Not detected'}
   "$($m.Name) | $($rule.Kind) | $($rule.Target) $($rule.Range -join ' OR ') | $match"
  }
 })
 if(!$rows.Count){throw 'No mod JARs to inspect.'}
 if($Bridge){[void](Request-Input 'graph' 'Dependency map' '' $rows)}else{[void](Menu 'Dependencies | select a row to close' $rows)}
}
function Open-SafeBoot($dir){
 if((Ask 'Start a separate local test server with no add-ons and a fresh world? (yes/no)' 'no') -notmatch '^(y|yes)$'){return}
 $testDir=Ensure-Sub $ServersDir ('Safe-'+[guid]::NewGuid().ToString('N').Substring(0,8))
 $names=@('server.json','eula.txt','libraries','versions','fabric-server-launch.properties','server.jar')+@(Get-ChildItem -LiteralPath $dir -File -Filter '*forge*.jar'|Where-Object {$_.Name -notmatch 'installer'}|ForEach-Object Name)
 foreach($name in $names){
  $src=Safe-Child $dir $name
  if(!(Test-Path -LiteralPath $src)){continue}
  if(@(Get-ChildItem -LiteralPath $src -Recurse -Force|Where-Object {$_.Attributes -band [IO.FileAttributes]::ReparsePoint}).Count){throw 'Linked item in loader.'}
  Copy-Item -LiteralPath $src -Destination $testDir -Recurse
 }
 [void](Ensure-Sub $testDir mods)
 Set-Props (Join-Path $testDir 'server.properties') @{'server-ip'='127.0.0.1';'server-port'='25597';'online-mode'='true';'white-list'='true';'view-distance'=5;'simulation-distance'=4}
 Update-ServerJson $testDir @{displayName=(Split-Path $testDir -Leaf);autoBackup=$false;autoRestart=$false;sample=$false;liveBackup=0;resourcePackFile='';pack='';packDisabled=$false;cpuLimit=0}
 Start-McServer $testDir
}
function Open-Care($dir){
 $cfg=Get-Cfg $dir
 $guide=Get-RamGuide $dir
 $n=Menu "Server care | $($cfg.mc) $($cfg.loader)" @('Health check and startup report','Auto Repair | reinstall core files',"Smart RAM | $($guide.gb) GB suggested",'Performance presets','Dependency map','Safe Mode | isolated test copy','Undo settings','Back')
 switch($n){
  0 {
   $rows=@(Get-HealthRows $dir $cfg)
   $fails=@($rows -match '^FAIL').Count;$warnings=@($rows -match '^WARN').Count
   [void](Menu "Health | $fails blockers, $warnings warnings" $rows)
  }
  1 {
   if(!(Test-Path -LiteralPath (Join-Path $dir server.properties))){
    $prior=Get-ChildItem -LiteralPath (Ensure-Sub $dir settings-history) -Directory|Sort-Object Name -Descending|Where-Object {Test-Path -LiteralPath (Join-Path $_.FullName server.properties)}|Select-Object -First 1
    if($prior -and (Ask 'Restore missing properties from the last snapshot? (yes/no)' 'no') -match '^(y|yes)$'){[IO.File]::Copy((Join-Path $prior.FullName server.properties),(Join-Path $dir server.properties))}
   }
   Upgrade-Server $dir -Repair
  }
  2 {
   if($guide.gb -lt 1){throw 'Insufficient available memory. Close other apps.'}
   if((Ask "Apply $($guide.gb) GB? Estimated for $($guide.basis). Free memory: $($guide.free) GB. (yes/no)" 'no') -match '^(y|yes)$'){
    [void](Save-SettingsPoint $dir);Update-ServerJson $dir @{ramGB=[int]$guide.gb}
   }
  }
  3 {
   $profiles=@('Performance','Balanced','Quality')
   $idx=Menu 'View / simulation distance' @('Performance | 6 / 4','Balanced | 10 / 6','Quality | 16 / 10','Back')
   if($idx -in 0,1,2){
    [void](Save-SettingsPoint $dir)
    $v=@{'view-distance'=@(6,10,16)[$idx]}
    if($cfg.mc -notmatch '^1\.([0-9]|1[0-7])($|\.)'){$v['simulation-distance']=@(4,6,10)[$idx]}
    Set-Props (Join-Path $dir server.properties) $v
    Write-Host "Applied $($profiles[$idx])."
   }
  }
  4 {Show-Graph $dir}
  5 {Open-SafeBoot $dir}
  6 {Undo-Settings $dir}
 }
}
