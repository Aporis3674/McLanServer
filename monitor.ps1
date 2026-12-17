param([int]$Launcher,[switch]$ErrorsOnly,[switch]$LibraryOnly)

function Measure-JavaProcess($root,$meter,[double]$seconds) {
    $root.Refresh()
    $java=$root
    if ($env:OS -eq 'Windows_NT' -and $root.WorkingSet64 -lt 96MB) {
        if ($seconds -ge $meter.nextSearch) {
            $meter.nextSearch=$seconds+5
            $meter.child=$null
            $children=@(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($root.Id) AND (Name='java.exe' OR Name='javaw.exe')" -ErrorAction SilentlyContinue |
                Where-Object { $_.CreationDate -ge $root.StartTime.AddSeconds(-1) })
            if ($children.Count -eq 1) { $meter.child=$children[0].ProcessId }
        }
        if ($meter.child) {
            $java=Get-Process -Id $meter.child -ErrorAction Stop
            if ($java.ProcessName -notin 'java','javaw' -or $java.StartTime -lt $root.StartTime) {return @{}}
        }
        if ($java.WorkingSet64 -lt 96MB -and !($java.Modules | Where-Object ModuleName -eq 'jvm.dll')) {return @{}}
    }
    $used=$java.TotalProcessorTime.TotalSeconds
    $key="$($java.Id)/$($java.StartTime.Ticks)"
    $cpu=$null
    if ($meter.key -eq $key -and $seconds -gt $meter.time -and $used -ge $meter.used) {
        $cpu=[math]::Min(100.0,[math]::Round(100*($used-$meter.used)/([Environment]::ProcessorCount*($seconds-$meter.time)),1))
    }
    $meter.key=$key; $meter.used=$used; $meter.time=$seconds
    return @{javaPid=$java.Id;cpu=$cpu;ram=[math]::Round($java.WorkingSet64/1MB,1)}
}

function Read-TickLog($meter,$path,[double]$seconds) {
    if (![IO.File]::Exists($path)) { $meter.offset=0; $meter.partial=''; return }
    $stream=[IO.File]::Open($path,'Open','Read','ReadWrite, Delete')
    try {
        $created=[IO.File]::GetCreationTimeUtc($path)
        if ($stream.Length -lt $meter.offset -or ($env:OS -eq 'Windows_NT' -and $created -ne $meter.created)) {
            $meter.offset=0; $meter.partial=''
        }
        $meter.created=$created
        if ($stream.Length -eq $meter.offset) { return }
        if ($stream.Length-$meter.offset -gt 65536) { $meter.offset=$stream.Length-65536; $meter.partial='' }
        $stream.Position=$meter.offset
        $buffer=[byte[]]::new(65536)
        $size=$stream.Read($buffer,0,$buffer.Length)
        $meter.offset=$stream.Position
    } finally { $stream.Dispose() }
    $lines=($meter.partial+[Text.Encoding]::UTF8.GetString($buffer,0,$size)) -split '\r?\n'
    $meter.partial=if ($lines[-1].Length -lt 2048) {$lines[-1]} else {''}
    for ($i=0;$i -lt $lines.Count-1;$i++) {
        if ($lines[$i] -match '^\[[\d: .-]+\] \[Server thread/WARN\](?: \[[^]]+\])?: Can''t keep up!.*?Running (\d{1,10})ms or (\d{1,10}) ticks behind') {
            $meter.lagAt=$seconds; $meter.lagMs=[long]$Matches[1]; $meter.lagTicks=[long]$Matches[2]
        } elseif ($null -ne $meter.sent -and $seconds-$meter.sent -le 3 -and $lines[$i] -match '^\[[\d: .-]+\] \[Server thread/INFO\](?: \[[^]]+\])?: The time is (\d{1,10})\s*$') {
            $ticks=[long]$Matches[1]
            $delta=$meter.sent-$meter.previous
            if ($null -ne $meter.previous -and $delta -ge 9 -and $delta -le 22 -and $ticks -ge $meter.ticks) {
                $rate=($ticks-$meter.ticks)/$delta
                if ($rate -le 1000) { $meter.estimate=[math]::Round($rate,1); $meter.measured=$seconds }
            }
            $meter.ticks=$ticks; $meter.previous=$meter.sent; $meter.sent=$null
        }
    }
}
if ($LibraryOnly) {return}

$log=Join-Path (Get-Location) 'logs/latest.log'
$offset=0; $meter=@{}; $clock=[Diagnostics.Stopwatch]::StartNew()
while (Get-Process -Id $Launcher -ErrorAction SilentlyContinue) {
    $child=Get-CimInstance Win32_Process -Filter "ParentProcessId=$Launcher AND Name='java.exe'" | Select-Object -First 1
    if ($child) {
        $j=Get-Process -Id $child.ProcessId -EA SilentlyContinue
        if ($j) {
            try {
                $m=Measure-JavaProcess $j $meter $clock.Elapsed.TotalSeconds
                $host.UI.RawUI.WindowTitle=if ($m.javaPid) {"Java PID $($m.javaPid) | CPU $($m.cpu)% | RAM $($m.ram) MiB"} else {'Java | ...'}
            } catch { $meter=@{} }
        }
    }
    if (Test-Path $log) {
        $fs=[IO.File]::Open($log,'Open','Read','ReadWrite, Delete')
        try {
            if ($fs.Length -lt $offset) { $offset=0 }
            $fs.Position=$offset
            $reader=[IO.StreamReader]::new($fs)
            while ($null -ne ($line=$reader.ReadLine())) {
                if (!$ErrorsOnly -or $line -match 'error|exception|fatal|caused by') { Write-Host $line }
            }
            $offset=$fs.Position
        } finally { $fs.Dispose() }
    }
    Start-Sleep 2
}
