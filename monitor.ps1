param([int]$Launcher,[switch]$ErrorsOnly)
$log=Join-Path (Get-Location) 'logs/latest.log'
$offset=0; $lastCpu=0; $lastTime=Get-Date
while (Get-Process -Id $Launcher -ErrorAction SilentlyContinue) {
    $child=Get-CimInstance Win32_Process -Filter "ParentProcessId=$Launcher AND Name='java.exe'" | Select-Object -First 1
    if ($child) {
        $j=Get-Process -Id $child.ProcessId -EA SilentlyContinue
        $now=Get-Date
        $usage=100*($j.CPU-$lastCpu)/([math]::Max(0.1,($now-$lastTime).TotalSeconds)*[Environment]::ProcessorCount)
        $lastCpu=$j.CPU; $lastTime=$now
        $host.UI.RawUI.WindowTitle='Server | CPU {0:N1}% | RAM {1:N0} MB' -f $usage,($j.WorkingSet64/1MB)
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
