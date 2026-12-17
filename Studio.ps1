# Stopped-server operations. Never follow links out of the selected root.
function Safe-Child($root,$name) {
 if(!$name -or $name -match '[\\/:*?"<>|\[\]\x00-\x1f]|[. ]$|^\.' ){throw 'Unsupported name.'}
 $path=Join-Path $root $name
 if([IO.File]::GetAttributes($root) -band [IO.FileAttributes]::ReparsePoint){throw 'Linked root.'}
 if((Test-Path -LiteralPath $path) -and ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)){throw 'Linked entry.'}
 return $path
}
function Ensure-Sub($root,$name){
 $p=Safe-Child $root $name
 [void][IO.Directory]::CreateDirectory($p)
 return $p
}
function Choose-One($title,$items){
 $items=@($items|Where-Object {$_})
 if(!$items.Count){throw 'No matching entries.'}
 $k=Menu $title $items
 if($k -lt 0){throw 'Selection closed.'}
 return $items[$k]
}
function Guard-World($dir){
 if(@(Get-WorldFolders $dir).Count){
  $file=New-WorldBackup $dir 'before-change' $false
  if(!$file){throw 'Backup failed.'}
  Check-Archive $file
 }
}
function Check-Archive($path){
 $z=[IO.Compression.ZipFile]::OpenRead($path)
 try{
  $bytes=0L;$has=$false;$seen=@{}
  foreach($e in $z.Entries){
   $n=$e.FullName.Replace('\','/')
   if($n -match '(^|/)(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|/|$)' -or $n -match '[?*"<>|]' -or ($e.ExternalAttributes -band 0xF0000000) -eq 0xA0000000){throw 'Unsupported archive entry.'}
   if($n -match '(^/|:|(^|/)\.{1,2}(/|$)|[. ](/|$))' -or $seen.ContainsKey($n)){throw "Unsafe or duplicate path: $n"}
   $seen[$n]=1
   $bytes+=$e.Length
   if($bytes -gt 128GB){throw 'Archive exceeds 128 GB.'}
   $s=$e.Open()
   try{
    if($n -match '(^|/)level.dat$'){
     if($s.ReadByte() -ne 31 -or $s.ReadByte() -ne 139){throw "Invalid $n"}
     $has=$true
    }
    $s.CopyTo([IO.Stream]::Null)
   }finally{$s.Dispose()}
  }
  if(!$has){throw 'No level.dat found.'}
 }finally{$z.Dispose()}
 $digest=$path+'.sha256'
 if(Test-Path -LiteralPath $digest){
  if((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne ([IO.File]::ReadAllText($digest)).Trim()){throw 'SHA-256 mismatch.'}
 }
}
function Open-WorldStudio($dir){
 $props=Safe-Child $dir 'server.properties'
 $active=Get-Prop $props 'level-name' 'world'
 $list=@(Get-WorldFolders $dir|Where-Object {$_ -notmatch '_(nether|the_end)$'})
 $i=Menu "Worlds | Active: $active" @('Create and select a world','Switch active world','Import local world ZIP','Export active world ZIP','View / set generation seed','Reset Nether only','Reset End only','Back')
 if($i -lt 0 -or $i -ge 7){return}
 if($i -eq 1){$name=Choose-One 'Switch on next launch' $list;Guard-World $dir;Set-Props $props @{'level-name'=$name};return}
 if($i -in 0,2){
  $name=Ask 'Unique world name' 'NewWorld'
  if($name -notmatch '^[a-zA-Z0-9_-]{1,48}$' -or $name -match '_(nether|the_end)$|^(world-manager|settings-history|mods|plugins|logs|libraries|backups|config|crash-reports|versions|runtime|exports|con|aux|nul|prn)$'){throw 'Choose a different world name.'}
  $dest=Safe-Child $dir $name
  foreach($suffix in '','_nether','_the_end'){if(Test-Path -LiteralPath ($dest+$suffix)){throw 'Name already in use.'}}
  if($i -eq 0){
   $seed=Ask 'Seed (blank for random)' ''
   if($seed -match '[\r\n\\]'){throw 'Invalid seed'}
   $gen=Get-WMGeneration;$gen['level-name']=$name;$gen['level-seed']=$seed;Guard-World $dir;Set-Props $props $gen;Write-Host 'World will generate on next start.';return
  }
  $zip=(Ask 'Path to world ZIP' '').Trim('"')
  Check-Archive $zip
  $temp=Join-Path $dir ('.import-'+[guid]::NewGuid().ToString('N'))
  try{
   [IO.Compression.ZipFile]::ExtractToDirectory($zip,$temp)
   $base=$temp
   if(!(Test-Path -LiteralPath (Join-Path $temp 'level.dat'))){
    $roots=@(Get-ChildItem -LiteralPath $temp -Directory|Where-Object {Test-Path -LiteralPath (Join-Path $_.FullName 'level.dat')})
    $base=Safe-Child $temp (Choose-One 'Import primary world' $roots.Name)
   }
   Assert-Level $base
   Guard-World $dir
   foreach($suffix in '_nether','_the_end',''){
    $src=$base+$suffix
    if(($suffix -and $base -eq $temp) -or !(Test-Path -LiteralPath $src)){continue}
    Assert-Level $src;[IO.Directory]::Move($src,$dest+$suffix)
   }
   Set-Props $props @{'level-name'=$name}
  }finally{if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Recurse -Force}}
  return
 }
 if($i -eq 3){
  $active=Choose-One 'Export which world?' $list
  $root=Safe-Child $dir $active;Assert-Level $root
  $out=Join-Path (Ensure-Sub $dir exports) ("$active-"+(Get-Date -Format yyyyMMdd-HHmmss)+'.zip')
  $z=[IO.Compression.ZipFile]::Open($out,'Create')
  try{
   foreach($suffix in '','_nether','_the_end'){
    $w=Safe-Child $dir ($active+$suffix)
    if(!(Test-Path -LiteralPath $w)){continue}
    Get-ChildItem -LiteralPath $w -Recurse -Force|ForEach-Object {
     if($_.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Linked entry'}
     if(!$_.PSIsContainer -and $_.Name -ne 'session.lock'){[void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z,$_.FullName,$_.FullName.Substring($dir.Length+1).Replace('\','/'))}
    }
   }
  }finally{$z.Dispose()}
  Check-Archive $out;Write-Host $out;return
 }
 if($i -eq 4){
  $s=Ask 'Seed for future generation only. Use /seed for the live world.' (Get-Prop $props 'level-seed' '')
  if($s -match '[\r\n\\]'){throw 'Invalid seed'}
  Set-Props $props @{'level-seed'=$s};return
 }
 $suffix=if($i -eq 5){'_nether'}else{'_the_end'}
 $dim=if($i -eq 5){'DIM-1'}else{'DIM1'}
 $path=Safe-Child $dir ($active+$suffix)
 if(!(Test-Path -LiteralPath $path)){$path=Safe-Child (Safe-Child $dir $active) $dim}
 if(!(Test-Path -LiteralPath $path -PathType Container)){throw 'No generated dimension at this location.'}
 if((Ask "Move $path aside for regeneration? Type RESET" '') -cne 'RESET'){return}
 Guard-World $dir
 [IO.Directory]::Move($path,(Join-Path (Ensure-Sub $dir 'retired-dimensions') ($dim+'-'+[guid]::NewGuid().ToString('N'))))
}
function Open-Recovery($dir){
 $i=Menu 'Recovery' @('Scheduled live backup interval','Verify a ZIP and digest','Restore one player','Back')
 if($i -lt 0 -or $i -ge 3){return}
 if(!$i){
  $v=Ask 'Minutes between live backups (0 off, 5 to 1440)' (Get-CfgFlag (Get-Cfg $dir) 'liveBackup' 0)
  if($v -notmatch '^\d+$' -or ([int]$v -ne 0 -and [int]$v -notin 5..1440)){throw 'Invalid interval.'}
  Update-ServerJson $dir @{liveBackup=[int]$v};return
 }
 $d=Ensure-Sub $dir backups
 $files=@(Get-ChildItem -LiteralPath $d -Filter '*.zip' -File|Sort-Object LastWriteTime -Descending)
 if(!$files.Count){throw 'No backups yet.'}
 $idx=Menu 'Select snapshot' @($files|ForEach-Object {'{0:yyyy-MM-dd HH:mm} | {1:N2} MB | {2}' -f $_.LastWriteTime,($_.Length/1MB),$_.Name})
 if($idx -lt 0){return}
 $path=Safe-Child $d $files[$idx].Name
 Check-Archive $path
 Write-Host 'Archive readable. Level headers checked.'
 if(Test-Path -LiteralPath ($path+'.sha256')){Write-Host 'SHA-256 verified.'}else{Write-Host 'Legacy ZIP without digest.'}
 if($i -eq 1){return}
 $level=Get-Prop (Safe-Child $dir 'server.properties') 'level-name' 'world'
 $world=Safe-Child $dir $level
 $z=[IO.Compression.ZipFile]::OpenRead($path)
 try{
  $ids=@($z.Entries|ForEach-Object {if($_.FullName -match ('^'+[regex]::Escape($level)+'/playerdata/([0-9a-f-]{36})\.dat$')){$Matches[1]}})
  $id=Choose-One 'Player UUID to restore' $ids
  if((Ask "Replace $id inventory, position, stats and advancements? (yes/no)" 'no') -notmatch '^(y|yes)$'){return}
  $plan=@();$committed=@()
  $token=[guid]::NewGuid().ToString('N')
  try{
   foreach($group in 'playerdata','stats','advancements'){
    $ext=if($group -eq 'playerdata'){'dat'}else{'json'}
    $entry=$z.GetEntry("$level/$group/$id.$ext")
    if(!$entry){continue}
    if($entry.Length -gt 64MB -or !$entry.Length){throw "Invalid player file: $group"}
    $dst=Safe-Child (Ensure-Sub $world $group) "$id.$ext"
    $tmp=$dst+'.'+$token+'.part'
    $plan+=@{target=$dst;source=$tmp;prior=$dst+'.old-'+$token;exists=[IO.File]::Exists($dst)}
    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$tmp)
    if($ext -eq 'json'){$null=[IO.File]::ReadAllText($tmp)|ConvertFrom-Json -ErrorAction Stop}
    else{
     $stream=[IO.File]::OpenRead($tmp)
     try{
      $gz=[IO.Compression.GZipStream]::new($stream,[IO.Compression.CompressionMode]::Decompress)
      try{
       if($gz.ReadByte() -ne 10){throw 'Player data is not a compressed compound.'}
       $block=[byte[]]::new(8192);$size=0
       while(($bytes=$gz.Read($block,0,8192)) -gt 0){$bytesLast=$bytes;$size+=$bytes;if($size -gt 128MB){throw 'Player data exceeds limit.'}}
       if($size -lt 3 -or $block[$bytesLast-1] -ne 0){throw 'Truncated player data.'}
      }finally{$gz.Dispose()}
     }finally{$stream.Dispose()}
    }
   }
   Guard-World $dir
   foreach($row in $plan){
    if($row.exists){[IO.File]::Replace($row.source,$row.target,$row.prior)}else{[IO.File]::Move($row.source,$row.target)}
    $committed+=@($row)
   }
  }catch{
   foreach($row in $committed){
    if($row.exists){[IO.File]::Replace($row.prior,$row.target,$row.source)}else{[IO.File]::Move($row.target,$row.source)}
   }
   throw
  }finally{foreach($row in $plan){if([IO.File]::Exists($row.source)){[IO.File]::Delete($row.source)}}}
 }finally{$z.Dispose()}
}
function Open-Files($dir){
 $here=$dir
 while($true){
  $entries=@(Get-ChildItem -LiteralPath $here|Where-Object {!($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and !$_.Name.StartsWith('.')}|Sort-Object PSIsContainer,Name -Descending)
  $opts=@('Up / close')+@($entries|ForEach-Object {if($_.PSIsContainer){"[Folder]  $($_.Name)"}else{'{0}   |   {1:N1} KB' -f $_.Name,($_.Length/1KB)}})
  $i=Menu ("Files "+$here.Substring($dir.Length)) $opts
  if($i -lt 0){return}
  if(!$i){if($here -eq $dir){return};$here=Split-Path $here -Parent;continue}
  $item=$entries[$i-1];$path=Safe-Child $here $item.Name
  if($item.PSIsContainer){$here=$path;continue}
  $edit=$item.Extension -in '.json','.properties','.yml','.yaml','.conf','.toml','.cfg','.ini','.json5' -and $item.Name -notin 'server.json','ops.json','usercache.json','panel.json'
  $choice=Menu $item.Name @('View / edit text','Copy to exports','Move to archive','Back')
  if($choice -eq 0){
   if($item.Extension -notin '.log','.txt' -and !$edit){Write-Host 'Unsupported or protected file.';continue}
   if($item.Length -gt 42000){Write-Host 'Use external editor for files over 42 KB.';continue}
   $text=[IO.File]::ReadAllText($path)
   $next=Request-Input 'editor' $item.Name $text @() ([int]$edit)
   if(!$edit -or $null -eq $next -or $text -ceq $next){continue}
   if($item.Extension -eq '.json'){$null=ConvertFrom-Json -InputObject $next -ErrorAction Stop}
   if((Ask 'Save this edit and archive the previous version? (yes/no)' 'no') -notmatch '^(y|yes)$'){continue}
   if([IO.File]::ReadAllText($path) -cne $text){throw 'File changed on disk.'}
   $temp=$path+'.'+[guid]::NewGuid();Write-Utf8NoBom $temp $next
   [IO.File]::Replace($temp,$path,(Join-Path (Ensure-Sub $dir 'file-history') ([guid]::NewGuid().ToString()+'-'+$item.Name)))
  }
  if($choice -eq 1){[IO.File]::Copy($path,(Safe-Child (Ensure-Sub $dir exports) $item.Name))}
  if($choice -eq 2){
   if(!$edit -or $here -eq $dir){throw 'Archive is limited to nested configuration files.'}
   if((Ask 'Move this config out of the active folder? (yes/no)' 'no') -match '^(y|yes)$'){
    [IO.File]::Move($path,(Join-Path (Ensure-Sub $dir 'file-history') ([guid]::NewGuid().ToString()+'-'+$item.Name)))
   }
  }
 }
}
function Find-Warnings($dir){
 foreach($folder in 'mods','plugins'){
  $base=Safe-Child $dir $folder
  if(!(Test-Path -LiteralPath $base)){continue}
  foreach($jar in Get-ChildItem -LiteralPath $base -File -Filter '*.jar'){
   try{
    $z=[IO.Compression.ZipFile]::OpenRead((Safe-Child $base $jar.Name))
    try{
     $suspicious=@($z.Entries|Where-Object {$_.FullName -match '(?i)(^/|(^|[/\\])\.\.([/\\]|$)|\.(exe|vbs|bat|ps1|cmd|scr|dll|so|dylib)$)'})
     if($suspicious.Count){"$($jar.Name) : review native files, scripts or unusual paths - $($suspicious[0].FullName)"}
     if($z.GetEntry('META-INF/MANIFEST.MF')){
      $entry=$z.GetEntry('META-INF/MANIFEST.MF')
      if($entry.Length -lt 128KB -and (Read-ZipEntryText $entry) -match '(?im)^(Premain-Class|Agent-Class):'){"$($jar.Name) : Java agent capability"}
     }
     if(($z.Entries|Measure-Object -Property Length -Sum).Sum -gt 1GB){"$($jar.Name) : over 1 GB uncompressed"}
    }finally{$z.Dispose()}
   }catch{"$($jar.Name) : unreadable or linked JAR"}
  }
 }
}
function Jar-Report($dir,$cfg,$mode){
 $folder=Ensure-Sub $dir mods
 $files=@(Get-ChildItem -LiteralPath $folder -Filter '*.jar' -File)
 if(!$files.Count){throw 'No installed mods.'}
 $sha=@{}
 foreach($file in $files){$sha[(Get-FileHash -LiteralPath (Safe-Child $folder $file.Name) -Algorithm SHA1).Hash.ToLower()]=$file}
 if($mode -eq 'compare'){
  $path=(Ask 'Local client mods directory' '').Trim('"')
  if(![IO.Directory]::Exists($path)){throw 'Invalid directory.'}
  $client=@{}
  foreach($j in Get-ChildItem -LiteralPath $path -Filter '*.jar' -File){$client[(Get-FileHash -LiteralPath $j.FullName -Algorithm SHA1).Hash.ToLower()]=$j.Name}
  $diff=@(foreach($h in $sha.Keys){if(!$client[$h]){"Server only / different: "+$sha[$h].Name}}
   foreach($h in $client.Keys){if(!$sha[$h]){"Client only / different: "+$client[$h]}})
  if($diff.Count){[void](Menu 'Hash differences (some side-only files are normal)' $diff)}else{Write-Host 'Identical JAR hashes.'};return
 }
 $hashes=@($sha.Keys);$matches=@{}
 for($i=0;$i -lt $hashes.Count;$i+=150){
  $slice=@($hashes[$i..([Math]::Min($i+149,$hashes.Count-1))])
  $r=Invoke-RestMethod -Method Post -Uri "$MR/version_files" -Body (@{hashes=$slice;algorithm='sha1'}|ConvertTo-Json) -ContentType 'application/json' -UserAgent $UA -TimeoutSec 30
  foreach($pair in $r.PSObject.Properties){$matches[$pair.Name]=$pair.Value}
 }
 $deps=@{minecraft=$cfg.mc}
 $loader=@{fabric='fabric-loader';forge='forge';neoforge='neoforge'}[[string]$cfg.loader]
 if(!$loader -or !$cfg.loaderVersion){throw 'Cannot determine pack loader version.'}
 $deps[$loader]=[string]$cfg.loaderVersion
 $projects=@{}
 $ids=@($matches.Values.project_id|Where-Object {$_}|Select-Object -Unique)
 for($i=0;$i -lt $ids.Count;$i+=100){
  $json=ConvertTo-Json -InputObject @($ids[$i..([Math]::Min($i+99,$ids.Count-1))]) -Compress
  foreach($project in (Get-Json "$MR/projects?ids=$([uri]::EscapeDataString($json))")){$projects[$project.id]=$project}
 }
 $index=@{formatVersion=1;game='minecraft';versionId=(Get-Date -Format yyyyMMddHHmmss);name='LAN player pack';dependencies=$deps;files=@()}
 $missing=@()
 foreach($h in $hashes){
  $v=$matches[$h];$f=$sha[$h];$meta=$projects[[string]$v.project_id]
  if($meta -and $meta.client_side -eq 'unsupported'){Write-Host "Server-only: $($f.Name)";continue}
  $download=$v.files|Where-Object {$_.hashes.sha1 -eq $h -and $_.url -match '^https://cdn\.modrinth\.com/'}|Select-Object -First 1
  if(!$download -or !$meta -or $meta.client_side -eq 'unknown'){$missing+=$f.Name;continue}
  $index.files+=@{path="mods/$($f.Name)";hashes=@{sha1=$h;sha512=(Get-FileHash -LiteralPath $f.FullName -Algorithm SHA512).Hash.ToLower()};downloads=@($download.url);fileSize=$f.Length;env=@{client=$meta.client_side;server=$meta.server_side}}
 }
 if(!$index.files.Count){throw 'No recognized client downloads available.'}
 if($missing.Count){
  Write-Host ('Unresolved: '+($missing -join ', '))
  if((Ask 'Unresolved files. Export a PARTIAL pack? (yes/no)' 'no') -notmatch '^(y|yes)$'){return}
 }
 $out=Join-Path (Ensure-Sub $dir exports) ('players-'+(Get-Date -Format yyyyMMdd-HHmmss)+'.mrpack')
 $z=[IO.Compression.ZipFile]::Open($out,'Create')
 try{$st=$z.CreateEntry('modrinth.index.json').Open();try{$bytes=[Text.Encoding]::UTF8.GetBytes(($index|ConvertTo-Json -Depth 10));$st.Write($bytes,0,$bytes.Length)}finally{$st.Dispose()}}finally{$z.Dispose()}
 Write-Host "Client manifest exported: $out"
}
function Open-Workshop($dir,$cfg,$kind){
 $folder=if($kind -eq 'plugins'){'plugins'}else{'mods'}
 $base=Ensure-Sub $dir $folder
 $i=Menu 'Installed content | including modpack files' @('Enable / disable','Check and update all compatible files','Roll back one JAR','Compare client mods','Export player .mrpack','Crash isolation lab','Review suspicious files','Find compatible replacements','Browse other modpack releases','Back')
 if($i -lt 0 -or $i -eq 9){return}
 if($i -eq 6){$issues=@(Find-Warnings $dir);if(!$issues.Count){Write-Host 'No flagged patterns. This cannot prove safety.'}else{[void](Menu 'Review before trusting these files' $issues)};return}
 if($i -eq 1){Guard-World $dir;Update-InstalledJars $dir $kind $cfg.mc $false;return}
 if($i -eq 8){
  Write-Host 'Each release installs side by side. Keep your previous world and version.'
  if(!$cfg.packProject){New-ModpackServer;return}
  Write-Host "Installed release: $($cfg.packLabel)"
  if($cfg.packSource -eq 'modrinth'){$a=Get-ModrinthArchive $cfg.packProject $cfg.pack $null}
  else{if(!(Ensure-CfKey)){return};$a=Get-CfArchive $cfg.packProject $cfg.pack $null}
  if($a){Install-ModpackServer $a};return
 }
 if($i -eq 0){
  $off=Ensure-Sub $dir "$folder-disabled"
  while($true){
   $jars=@(Get-ChildItem -LiteralPath $base,$off -Filter '*.jar' -File)
   if(!$jars.Count){throw 'No JARs found.'}
   $k=Menu 'Toggle installed files' @($jars|ForEach-Object {if($_.DirectoryName -eq $base){"[ ON ]  "+$_.Name}else{"[ OFF ]  "+$_.Name}})
   if($k -lt 0){return}
   $j=$jars[$k];$from=Safe-Child $j.DirectoryName $j.Name
   if($j.DirectoryName -eq $base){$to=Safe-Child $off $j.Name}else{$to=Safe-Child $base $j.Name;if($folder -eq 'mods'){Assert-ModSet $dir @($from)}}
   if((Ask "Change $($j.Name)? Missing content may affect your world. (yes/no)" 'no') -match '^(y|yes)$'){Guard-World $dir;[IO.File]::Move($from,$to)}
  }
 }
 if($i -eq 2){
  $old=Ensure-Sub $dir "old-$folder"
  $prior=Choose-One 'Previous version' (Get-ChildItem -LiteralPath $old -Filter '*.jar' -File).Name
  $current=Choose-One 'Replace installed file' (Get-ChildItem -LiteralPath $base -Filter '*.jar' -File).Name
  $src=Safe-Child $old $prior;$dst=Safe-Child $base $current
  if($folder -eq 'mods'){Assert-ModSet $dir @($src) $dst}
  if((Ask "Replace $current with $prior? (yes/no)" 'no') -match '^(y|yes)$'){
   Guard-World $dir
   $tmp=$dst+'.new-'+[guid]::NewGuid()
   [IO.File]::Copy($src,$tmp)
   [IO.File]::Replace($tmp,$dst,(Safe-Child $old ((Get-Date -Format yyyyMMdd-HHmmss)+'-'+$current)))
  };return
 }
 if($i -eq 5){Open-Trial $dir $cfg $folder;return}
 if($folder -ne 'mods'){throw 'This feature requires a mod loader.'}
 if($i -eq 3){Jar-Report $dir $cfg compare;return}
 if($i -eq 4){Jar-Report $dir $cfg export;return}
 if($i -eq 7){Find-Replacement $dir $cfg;return}
}
function Open-Trial($dir,$cfg,$folder){
 $base=Ensure-Sub $dir $folder
 $files=@(Get-ChildItem -LiteralPath $base -File -Filter '*.jar')
 $sig=(Get-CrashSignature $dir).Text
 $ranked=@($files|Sort-Object {if($sig -and $sig -match [regex]::Escape(($_.BaseName -split '[-+_]\d')[0])){0}else{1}})
 if(!$ranked.Count){throw 'No candidates.'}
 $trial=Join-Path $ServersDir ('Trial-'+[guid]::NewGuid().ToString('N').Substring(0,8))
 $k=Menu 'Disposable crash trial | log matches first' @('Test first half','Test second half','Exclude a single file','Back')
 if($k -lt 0 -or $k -gt 2){return}
 $middle=[int][Math]::Ceiling($ranked.Count/2)
 $test=if($k -eq 0){$ranked|Select-Object -First $middle}elseif($k -eq 1){$ranked|Select-Object -Skip $middle}else{
  $except=Choose-One 'Remove from trial only' $ranked.Name
  $ranked|Where-Object {$_.Name -ne $except}
 }
 if((Ask 'Create a trial server with fresh world, defaults and loopback only? (yes/no)' 'no') -notmatch '^(yes|y)$'){return}
 [void][IO.Directory]::CreateDirectory($trial)
 foreach($leaf in @('server.json','eula.txt','libraries','versions','fabric-server-launch.properties','server.jar',$Config.ServerJar)|Select-Object -Unique){
  $src=Safe-Child $dir $leaf
  if(!(Test-Path -LiteralPath $src)){continue}
  if(@(Get-ChildItem -LiteralPath $src -Recurse -Force|Where-Object {$_.Attributes -band [IO.FileAttributes]::ReparsePoint}).Count){throw 'Linked data'}
  Copy-Item -LiteralPath $src -Destination $trial -Recurse
 }
 $where=Ensure-Sub $trial $folder
 foreach($file in $test){[IO.File]::Copy((Safe-Child $base $file.Name),(Safe-Child $where $file.Name))}
 Set-Props (Join-Path $trial 'server.properties') @{'server-ip'='127.0.0.1';'server-port'='25596';'online-mode'='true';'white-list'='true'}
 Update-ServerJson $trial @{autoBackup=$false;autoRestart=$false;resourcePackFile='';displayName=(Split-Path $trial -Leaf)}
 Write-Host "Trial created: $trial. Start it from My servers. Missing dependencies can cause separate failures. Repeat on the failing half."
}
function Player-Archive($dir){
 $cache=Safe-Child $dir usercache.json
 if(!(Test-Path -LiteralPath $cache)){throw 'No player cache yet.'}
 $players=@(Get-Content -LiteralPath $cache -Raw|ConvertFrom-Json|ForEach-Object {$_}|Where-Object {$_.uuid -match '^[a-f0-9-]{36}$' -and $_.name -match '^[a-zA-Z0-9_]{1,16}$'})
 if(!$players.Count){throw 'No cached players.'}
 $world=Safe-Child $dir (Get-Prop (Join-Path $dir 'server.properties') 'level-name' 'world')
 $statsDir=Ensure-Sub $world stats
 $rows=@(foreach($p in $players){
  $s=Safe-Child $statsDir ($p.uuid+'.json')
  $minutes='?';$last='Unknown'
  if(Test-Path -LiteralPath $s){
   $last=(Get-Item -LiteralPath $s).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
   $data=(Get-Content -LiteralPath $s -Raw|ConvertFrom-Json).stats.'minecraft:custom'
   $minutes=[int]($data.'minecraft:play_time'/1200)
  }
  $seenFile=Join-Path $dir ("plugins/LanDesk/seen/"+$p.uuid+'.txt')
  $seen=if(Test-Path -LiteralPath $seenFile){Get-Content -LiteralPath $seenFile -TotalCount 1}else{'not recorded'}
  "$($p.name) | $minutes min | Last join: $seen | Stats save: $last | $($p.uuid)"
 })
 $i=Menu 'Cached players' $rows
 if($i -lt 0){return}
 $p=$players[$i]
 $j=Menu $p.name @('Add to whitelist','Remove from whitelist','Restore from backup by UUID','Back')
 if($j -eq 2){Write-Host $p.uuid;Open-Recovery $dir;return}
 if($j -notin 0,1){return}
 $whitelist=Safe-Child $dir whitelist.json
 $entries=@()
 if(Test-Path -LiteralPath $whitelist){$entries=@(Get-Content -LiteralPath $whitelist -Raw|ConvertFrom-Json|ForEach-Object {$_}|Where-Object {$_ -and $_.uuid -ne $p.uuid});[IO.File]::Copy($whitelist,$whitelist+'.'+[guid]::NewGuid()+'.bak')}
 if(!$j){$entries+=@{uuid=$p.uuid;name=$p.name}}
 Write-Utf8NoBom $whitelist (ConvertTo-Json -InputObject $entries)
 Write-Host 'Whitelist saved. Enable Whitelist in Settings to enforce it.'
}
function Invoke-LiveBackup($dir,$proc){
 $log=Join-Path $dir 'logs/latest.log'
 $Bridge.backupNote='Waiting for save confirmation'
 try{
  if(!(Test-Path -LiteralPath $log)){throw 'No live log.'}
  $offset=(Get-Item -LiteralPath $log).Length
  $proc.StandardInput.WriteLine('save-off');$proc.StandardInput.WriteLine('save-all flush');$proc.StandardInput.Flush()
  $ok=$false
  for($n=0;$n -lt 80 -and !$proc.HasExited;$n++){
   Start-Sleep -Milliseconds 250
   $fs=[IO.File]::Open($log,'Open','Read','ReadWrite')
   try{
    $fs.Position=$offset
    $reader=[IO.StreamReader]::new($fs)
    $response=$reader.ReadToEnd()
   }finally{$fs.Dispose()}
   if($response -match '(?im)\bINFO\][^\r\n]*?: (Saved the game|Saved the world)\s*$'){$ok=$true;break}
  }
  if(!$ok){throw 'Missing save acknowledgement; skipped.'}
  $Bridge.backupNote='Writing live snapshot'
  $zip=New-WorldBackup $dir '' $false
  if(!$zip){throw 'No generated worlds.'}
  $Bridge.backupNote='Saved '+(Split-Path $zip -Leaf)
 }catch{$Bridge.backupNote="Backup: $_"}
 finally{if(!$proc.HasExited){$proc.StandardInput.WriteLine('save-on');$proc.StandardInput.Flush()}}
}
function Find-Replacement($dir,$cfg){
 $base=Ensure-Sub $dir mods
 $conflict=''
 try{Test-ModFolder $dir -Full}catch{$conflict=$_.Exception.Message;Write-Host $conflict}
 $paths=@(Get-ChildItem -LiteralPath $base -File -Filter '*.jar'|Sort-Object {if($conflict.Contains($_.Name)){0}else{1}})
 if(!$paths.Count){throw 'No mods installed.'}
 $n=Menu 'Check alternatives | flagged JARs first' @($paths|ForEach-Object {if($conflict.Contains($_.Name)){'! '+$_.Name}else{$_.Name}})
 if($n -lt 0){return}
 $path=Safe-Child $base $paths[$n].Name
 $hash=(Get-FileHash -LiteralPath $path -Algorithm SHA1).Hash.ToLower()
 try{
  $old=Get-Json "$MR/version_file/${hash}?algorithm=sha1"
  $loader=[uri]::EscapeDataString((ConvertTo-Json -InputObject @($cfg.loader) -Compress))
  $game=[uri]::EscapeDataString((ConvertTo-Json -InputObject @($cfg.mc) -Compress))
  $options=@((Get-Json "$MR/project/$($old.project_id)/version?loaders=$loader&game_versions=$game")|Where-Object {$_.id -ne $old.id -and $_.version_type -eq 'release'})
 }catch{Write-Host 'Project not recognized on Modrinth. Search by name instead.';Search-Mods $dir $cfg.mc $cfg.loader 2;return}
 if(!$options.Count){throw 'No matching stable alternatives found.'}
 $i=Menu 'Same loader and game | checks conflicts before switching' @($options|ForEach-Object {"$($_.version_number) | $($_.name)"})
 if($i -lt 0){return}
 $v=$options[$i];$file=$v.files|Where-Object {$_.primary -and $_.filename -like '*.jar'}|Select-Object -First 1
 if($file.url -notmatch '^https://cdn\.modrinth\.com/' -or $file.hashes.sha1 -notmatch '^[a-f0-9]{40}$'){throw 'No verified download.'}
 $next=Safe-Child $base $file.filename
 if($next -ne $path -and (Test-Path -LiteralPath $next)){throw 'Destination exists.'}
 $tmp=Join-Path $dir ('.candidate-'+[guid]::NewGuid()+'.jar')
 try{
  Save-FileFromUrl $file.url $file.hashes.sha1 $tmp|Out-Null
  Assert-ModSet $dir @($tmp) $path
  if((Ask "No blocking metadata conflicts detected. Switch to $($file.filename)? (yes/no)" 'no') -notmatch '^(y|yes)$'){return}
  Guard-World $dir
  $backup=Safe-Child (Ensure-Sub $dir old-mods) ((Get-Date -Format yyyyMMdd-HHmmss)+'-'+$paths[$n].Name)
  [IO.File]::Move($path,$backup)
  try{[IO.File]::Move($tmp,$next)}catch{[IO.File]::Move($backup,$path);throw}
  Update-ModRecord $dir $hash $next $v
 }finally{if(Test-Path -LiteralPath $tmp){Remove-Item -LiteralPath $tmp}}
}
function Update-Packs {
 $plans=@();$visited=@{};$installed=@{};$sources=@()
 foreach($server in Get-ChildItem -LiteralPath $ServersDir -Directory){
  if($server.Name.StartsWith('.') -or $server.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
  try{$c=Get-Cfg $server.FullName}catch{continue}
  if(!$c.pack){continue}
  if(!$c.packProject -or !$c.packRelease){Write-Host "Untracked pack: $($c.pack) - use Workshop > Browse";continue}
  if($c.packProject -notmatch '^[A-Za-z0-9]+$'){continue}
  $key="$($c.packSource)/$($c.packProject)"
  $installed["$key/$($c.packRelease)"]=1
  if(!$c.packDisabled){$sources+=$c}
 }
 foreach($c in $sources){
  $key="$($c.packSource)/$($c.packProject)"
  if($visited[$key]){continue};$visited[$key]=1
  try{
   if($c.packSource -eq 'modrinth'){
    $latest=(Get-Json "$MR/project/$($c.packProject)/version")|Where-Object {$_.version_type -eq 'release' -and $_.loaders -match '^(forge|fabric|neoforge)$'}|Sort-Object date_published -Descending|Select-Object -First 1
    $label=$latest.version_number
   }else{
    if(!(Ensure-CfKey)){continue}
    $latest=(Cf-Get "/mods/$($c.packProject)/files?pageSize=50").data|Where-Object {$_.releaseType -eq 1}|Sort-Object fileDate -Descending|Select-Object -First 1
    $label=$latest.displayName
   }
   if(!$latest.id){Write-Host "No stable release found: $($c.pack)";continue}
   if($installed["$key/$($latest.id)"]){Write-Host "Latest release installed: $($c.pack)";continue}
   $plans+=@{cfg=$c;build=$latest};Write-Host "$($c.pack) -> $label"
  }catch{Write-Host "Could not check $($c.pack): $_"}
 }
 if(!$plans.Count){Write-Host 'No tracked pack upgrades available.';return}
 if((Ask "Install $($plans.Count) releases separately? Review settings for each. Existing servers will remain unchanged. (yes/no)" 'no') -notmatch '^(y|yes)$'){return}
 foreach($plan in $plans){
  if($Bridge.cancel){break}
  $c=$plan.cfg
  if($c.packSource -eq 'modrinth'){$a=Download-ModrinthVersion $plan.build $c.pack}
  else{$a=Download-CfVersion $c.packProject $plan.build $c.pack}
  if($a){Install-ModpackServer $a -StageOnly}
 }
}

function Set-WMAccess($dir){
 $p=Safe-Child $dir server.properties
 $current=Get-Prop $p online-mode true
 $v=Menu "Allow offline (cracked) accounts? | Verified only: $current" @('No - verify accounts (recommended)','Yes - trusted LAN only','Cancel')
 if($v -notin 0,1){return}
 $mode=($v -eq 0).ToString().ToLowerInvariant()
 if((Ask 'Changing authentication can change UUIDs, inventory and OP rights. Offline users can impersonate names. Apply on restart? (yes/no)' 'no') -notmatch '^(yes|y)$'){return}
 Guard-World $dir
 [void](Save-SettingsPoint $dir)
 Set-Props $p @{'online-mode'=$mode;'enforce-secure-profile'=$mode}
 Write-Host "Saved. Verified accounts only: $mode"
}
function Get-WMGeneration {
 $kind=Choose-One 'New terrain | modern Java' @('Normal','Superflat','Amplified','Large Biomes','Single Biome','Void','Custom world preset')
 $type='minecraft:normal';$data='{}'
 switch($kind){
 'Amplified' {$type='minecraft:amplified'}
 'Large Biomes' {$type='minecraft:large_biomes'}
 'Custom world preset' {$type=Ask 'Installed mod or data pack preset ID' 'minecraft:normal';if($type -cnotmatch '^[a-z0-9_.-]+:[a-z0-9_/-]+$'){throw 'Invalid preset'}}
 'Single Biome' {$type='minecraft:single_biome_surface';$bio=Ask 'Biome ID' 'minecraft:plains';if($bio -cnotmatch '^[a-z0-9_.-]+:[a-z0-9_/-]+$'){throw 'Invalid biome'};$data=@{biome=$bio}|ConvertTo-Json -Compress}
 {$_ -in 'Superflat','Void'} {
  $type='minecraft:flat';$spec='1*minecraft:air';$bio='minecraft:the_void'
  if($kind -eq 'Superflat'){$bio='minecraft:plains';$spec=Ask 'Bottom to top: height*block, ...' '1*minecraft:bedrock,2*minecraft:dirt,1*minecraft:grass_block'}
  $layers=@();$sum=0
  foreach($s in $spec.Split(',')){
   if($s.Trim() -cnotmatch '^([1-9][0-9]{0,2})\*([a-z0-9_.-]+:[a-z0-9_/-]+)$'){throw 'Invalid layer'}
   $sum+=[int]$Matches[1];$layers+=@{height=[int]$Matches[1];block=$Matches[2]}
  }
  if($sum -gt 384){throw 'Too many layers'}
  $data=@{layers=$layers;biome=$bio;structure_overrides=@()}|ConvertTo-Json -Depth 6 -Compress
 }
 }
 return @{'level-type'=$type;'generator-settings'=$data;'generate-structures'=($kind -ne 'Void').ToString().ToLowerInvariant()}
}
function Open-WM($dir){
 $p=Safe-Child $dir server.properties
 $level=Get-Prop $p level-name world
 $off=if((Get-Prop $p online-mode true) -eq 'false'){'Allowed'}else{'Blocked'}
 $i=Menu "World Manager | $level" @("Offline accounts (cracked): $off",'Worlds / create terrain / seed / import / reset','Gameplay profiles','World settings','Paper | worlds, mobs and environment','Storage / chunks / region recovery','Undo server settings','Install / update LanDesk for Paper','Undo Paper policy','Back')
 switch($i){
 0 {Set-WMAccess $dir}
 1 {[void](Save-SettingsPoint $dir);Open-WorldStudio $dir}
 2 {
  $name=Choose-One 'Profile | server-wide on restart' @('Survival','Hardcore','Creative','Peaceful','SMP','PvP','SkyBlock','Anarchy','Builder','Low-End PC','Custom')
  if($name -eq 'Custom'){Edit-ServerSettings $dir;return}
  $kv=@{difficulty='normal';gamemode='survival';hardcore='false';pvp='false';'spawn-protection'=16;'allow-flight'='false';'spawn-monsters'='true';'force-gamemode'='false';'view-distance'=10;'simulation-distance'=8}
  switch($name){
   'Hardcore' {$kv.hardcore='true';$kv.difficulty='hard'}
   {$_ -in 'Creative','Builder'} {$kv.gamemode='creative';$kv['allow-flight']='true'}
   {$_ -in 'Peaceful','Builder'} {$kv.difficulty='peaceful';$kv['spawn-monsters']='false'}
   {$_ -in 'SMP','PvP','Anarchy'} {$kv.pvp='true'}
   'PvP' {$kv['force-gamemode']='true';$kv['spawn-protection']=0}
   'Anarchy' {$kv['spawn-protection']=0;$kv.difficulty='hard'}
   'Low-End PC' {$kv['view-distance']=5;$kv['simulation-distance']=3}
   'SkyBlock' {if((Ask 'Requires a separate island map or generator. Already installed? (yes/no)' 'no') -notmatch '^y(es)?$'){return};$kv['spawn-protection']=0;$kv['generate-structures']='false'}
  }
  if((Ask "Apply $name settings server-wide? Existing terrain stays unchanged. (yes/no)" 'no') -match '^y(es)?$'){Guard-World $dir;[void](Save-SettingsPoint $dir);Set-Props $p $kv}
 }
 3 {Edit-ServerSettings $dir}
 4 {Open-WMPolicy $dir $level}
 5 {Open-WMStorage $dir}
 6 {Undo-Settings $dir}
 7 {
  $cfg=Get-Cfg $dir
                if($cfg.loader -ne 'paper'){throw 'LanDesk requires Paper 1.20.4 or compatible.'}
                $source=Join-Path $PSScriptRoot 'LanDesk.jar'
                if((Get-FileHash $source).Hash -ne '8fa3b2fe190af13a308e9848455f1c78a9c46f9f84581dec4c1e02d5ee73f684'){throw 'Plugin checksum invalid.'}
                $dest=Safe-Child (Ensure-Sub $dir plugins) 'LanDesk.jar'
                if((Ask 'Install LanDesk into plugins? (yes/no)' 'no') -match '^(y|yes)$'){
                 Guard-World $dir
                 if(Test-Path -LiteralPath $dest){[IO.File]::Move($dest,$dest+'.'+[guid]::NewGuid()+'.bak')}
                 [IO.File]::Copy($source,$dest);Write-Host 'Installed. Start Paper to load the bridge.'
                }
 }
 8 {
  $root=Ensure-Sub $dir world-manager
  $w=Choose-One 'Policy to restore' @(Get-ChildItem $root -File -Filter '*.json'|ForEach-Object BaseName)
  $dst=Safe-Child $root "$w.json"
  $prior=Ensure-Sub $dir 'settings-history'
  $leaf="policy-$w.json"
  $versions=@(Get-ChildItem $prior -Directory|Where-Object {Test-Path (Join-Path $_.FullName $leaf)}|Sort-Object Name -Descending|ForEach-Object Name)
  $v=Choose-One 'Select policy snapshot' $versions
  $src=Safe-Child (Safe-Child $prior $v) $leaf
  if((Ask 'Restore policy on next launch? Persisted world changes may remain. (yes/no)' 'no') -notmatch '^y(es)?$'){return}
  Guard-World $dir
  Copy-Item $dst (Join-Path (Save-SettingsPoint $dir) $leaf)
  $raw=[IO.File]::ReadAllText($src)
  if($raw -eq '{}'){[IO.File]::Delete($dst)}else{Save-AtomicText $dst $raw}
 }
 }
}
function Open-WMPolicy($dir,$level){
 if((Get-Cfg $dir).loader -ne 'paper'){throw 'Requires Paper with RC9 LanDesk. Use server settings for other loaders.'}
 $root=Ensure-Sub $dir 'world-manager'
 $targets=@(Get-WorldFolders $dir)+@($level,($level+'_nether'),($level+'_the_end'))+@(Get-ChildItem $root -Filter '*.json' -File|ForEach-Object {$_.BaseName})
 $w=Choose-One 'LanDesk | apply on restart' (@($targets|Sort-Object -Unique)+@('+ Create extra world'))
 $new=$w -eq '+ Create extra world'
 if($new){$w='wm_'+(Ask 'New world suffix' 'survival');if(Test-Path (Safe-Child $dir $w)){throw 'Already exists'}}
 if($w -cnotmatch '^[a-zA-Z0-9_-]{1,48}$'){throw 'Unsupported world name'}
 $file=Safe-Child $root "$w.json"
 $cfg=@{}
 if(Test-Path $file){$obj=Get-Content $file -Raw|ConvertFrom-Json;foreach($s in $obj.psobject.Properties){$cfg[$s.Name]=[string]$s.Value}}
 if($new){$cfg.extra='true'}
 $keys='monsters animals villagers chunkLimit spawnPercent blocked creeperDamage endermanGrief phantom raids tnt voidDamage hunger growth time weather day spawn border difficulty mode allowlist rule separateInventory'.Split(' ')
 $index=Menu "$w | Paper overrides" @($keys|ForEach-Object {"$_ | $($cfg[$_])"})
 if($index -lt 0){return}
 $k=$keys[$index]
 $hint=switch($k){
 'blocked' {'Entity IDs, comma separated e.g. ZOMBIE,SKELETON'}
 'allowlist' {'Allowed UUIDs, comma separated. Primary world excluded'}
 'spawn' {'X Y Z'}
 'border' {'Center X Z diameter'}
 'rule' {'Game rule and value e.g. keepInventory true'}
 default {'Value'}
 }
 $v=switch($k){
 'difficulty' {Choose-One $k @('peaceful','easy','normal','hard','inherit')}
 'mode' {Choose-One $k @('survival','adventure','creative','spectator','inherit')}
 'weather' {Choose-One $k @('clear','rain','thunder','cycle')}
 {$_ -in 'creeperDamage','endermanGrief','phantom','raids','tnt','voidDamage','hunger','separateInventory'} {Choose-One "$k enabled?" @('true','false','inherit')}
 default {Ask "$k | $hint | inherit removes override" $(if($cfg[$k]){$cfg[$k]}else{'inherit'})}
 }
 if($k -eq 'rule' -and $v -match '^([a-zA-Z]+) (true|false|[0-9]{1,5}|inherit)$'){$k='rule_'+$Matches[1];$v=$Matches[2]}
 if($v -eq 'inherit'){$cfg.Remove($k)}
 else{
 $pattern=switch($k){
 'spawn' {'^-?\d{1,8} -?\d{1,3} -?\d{1,8}$'}
 'border' {'^-?\d{1,8} -?\d{1,8} [1-9]\d{0,7}$'}
 'allowlist' {'^[0-9a-f-]{36}(,[0-9a-f-]{36})*$'}
 'blocked' {'^[a-z_]+(,[a-z_]+)*$'}
 'spawnPercent' {'^(100|[0-9]{1,2})$'}
 'rule' {throw 'Expected rule and value'}
 {$_ -in 'day','growth','time','animals','villagers','chunkLimit','monsters'} {'^\d{1,5}$'}
 default {'^[a-z0-9]+$'}
 }
 if($v -notmatch $pattern -or ($k -eq 'growth' -and [int]$v -gt 1000)){throw 'Invalid value. Growth limit: 1000.'}
 $cfg[$k]=[string]$v
 }
 if((Ask "Apply $k to $w on restart? Inventory separation switches item sets. (yes/no)" 'no') -notmatch '^y(es)?$'){return}
 Guard-World $dir
 $history=Save-SettingsPoint $dir
 $backup=Join-Path $history "policy-$w.json"
 if(Test-Path $file){Copy-Item $file $backup}else{Save-AtomicText $backup '{}'}
 Save-AtomicText $file ($cfg|ConvertTo-Json -Compress)
 Write-Host "Saved $w. Install RC9 LanDesk via Performance before starting."
}
function Open-WMStorage($dir){
 $w=Choose-One 'World folder' @(Get-WorldFolders $dir)
 $base=Safe-Child $dir $w
 $dim=Choose-One 'Dimension folder' @('. (root)','DIM-1','DIM1')
 if($dim -ne '. (root)'){$base=Safe-Child $base $dim}
 $r=Safe-Child $base region
 if(!(Test-Path $r)){throw 'No region folder here. Paper may use a separate world folder.'}
 $regions=@(Get-ChildItem $r -File -Filter '*.mca')
 $mb=[math]::Round(($regions|Measure-Object Length -Sum).Sum/1MB,2)
 $bytes=0L
 foreach($sub in 'region','entities','poi'){
  $path=Safe-Child $base $sub
  if(Test-Path $path){$bytes+=(Get-ChildItem $path -File|Measure-Object Length -Sum).Sum}
 }
 $i=Menu "$w / $dim | chunks $([math]::Round($bytes/1MB,2)) MB | terrain $mb MB"  @('Region sizes','Remove one chunk for regeneration','Restore region from server backup','Back')
 if($i -eq 0){[void](Menu 'Terrain files' @($regions|ForEach-Object {"$($_.Name) | $($_.Length) bytes"}));return}
 if($i -notin 1,2){return}
 $archive=$null;$plan=@();$done=@();$tag=[guid]::NewGuid().ToString('N')
 try{
 if($i -eq 1){
 $x=[int](Ask 'Chunk X (not block X)' '0');$z=[int](Ask 'Chunk Z' '0')
 $leaf="r.$($x -shr 5).$($z -shr 5).mca";$index=4*(($x -band 31)+32*($z -band 31))
 }else{
 $leaf=Choose-One 'Region to replace (32 x 32 chunks)' @($regions.Name)
 $b=Safe-Child $dir backups
 $zip=Safe-Child $b (Choose-One 'Server ZIP' @(Get-ChildItem $b -Filter '*.zip' -File|Sort-Object LastWriteTime -Descending|ForEach-Object Name))
 Check-Archive $zip;$archive=[IO.Compression.ZipFile]::OpenRead($zip)
 }
 if($leaf -notmatch '^r\.(-?\d+)\.(-?\d+)\.mca$'){throw 'Unsupported region'}

 foreach($group in 'region','entities','poi'){
 $folder=Safe-Child $base $group
 $prefix=$folder.Substring($dir.Length+1).Replace('\','/')+'/'
 $entry=$null
 if($i -eq 2){
 $entry=$archive.GetEntry($prefix+$leaf)
 if($archive.Entries.FullName -like ($prefix+'*.mcc')){throw 'External chunks require manual recovery.'}
 }
 if(!(Test-Path $folder)){if($entry){throw 'Missing target folder'};continue}
 if(@(Get-ChildItem $folder -Filter '*.mcc').Count){throw 'External chunks require manual recovery.'}
 $dst=Safe-Child $folder $leaf
 if(!(Test-Path $dst)){if($entry -or $group -eq 'region'){throw 'Missing target region'};continue}
 $tmp="$dst.$tag.part";$plan+=@{dst=$dst;tmp=$tmp;old="$dst.$tag.old"}
 if($i -eq 2){
 if(!$entry -or $entry.Length -gt 1GB){throw "Missing or oversized $group region"}
 [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$tmp)
 }else{[IO.File]::Copy($dst,$tmp)}
 $s=[IO.File]::Open($tmp,'Open','ReadWrite')
 try{
 if($s.Length -lt 8192 -or $s.Length%4096){throw 'Malformed region'}
 if($i -eq 2){
  $header=[byte[]]::new(4096)
  if($s.Read($header,0,4096) -ne 4096){throw 'Short header'}
  for($j=0;$j -lt 4096;$j+=4){
   $sector=65536*[int]$header[$j]+256*[int]$header[$j+1]+[int]$header[$j+2];$length=[int]$header[$j+3]
   if(($sector -or $length) -and ($sector -lt 2 -or !$length -or ($sector+$length)*4096L -gt $s.Length)){throw 'Invalid region offsets'}
  }
 }
 if($i -eq 1){foreach($pos in $index,($index+4096)){$s.Position=$pos;$s.Write([byte[]]::new(4),0,4)}}
 }finally{$s.Dispose()}
 }
 if((Ask "Overwrite data in $w / $dim / $leaf? Server MUST be stopped. Type APPLY" 'no') -cne 'APPLY'){return}
 if($archive){$archive.Dispose();$archive=$null}
 Guard-World $dir
 foreach($a in $plan){[IO.File]::Replace($a.tmp,$a.dst,$a.old);$done+=$a}
 }catch{foreach($a in $done){[IO.File]::Replace($a.old,$a.dst,$a.tmp)};throw}
 finally{if($archive){$archive.Dispose()};foreach($a in $plan){[IO.File]::Delete($a.tmp)}}
 foreach($a in $done){[IO.File]::Delete($a.old)}
}
