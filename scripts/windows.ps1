# Windows x64, Developer PowerShell for Visual Studio + clang, lld and mt.
# Native build does not download speech models or run a real capture.
[CmdletBinding()]
param([switch]$Smoke, [switch]$SkipBuild)
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
$previousCpu = $env:BLOOD_CPU
try {
    $out = Join-Path (Get-Location) 'build\windows'
    $exe = Join-Path $out 'Tape.exe'
    if (-not $SkipBuild) {
        $env:BLOOD_CPU = 'generic'
        if ((& blood --version) -notmatch '^blood 0\.0\.26\b') { throw 'Blood 0.0.26 is required.' }
        foreach ($cmd in @('check', 'lint', 'test')) {
            & blood $cmd
            if ($LASTEXITCODE -ne 0) { throw "blood $cmd failed" }
        }
        New-Item -ItemType Directory -Force -Path $out | Out-Null
        & blood build --target windows-x64 -o $exe
        if ($LASTEXITCODE -ne 0) { throw 'blood build failed' }
        & mt.exe -nologo -manifest native\windows\Tape.manifest "-outputresource:$exe;#1"
        if ($LASTEXITCODE -ne 0) { throw 'Embedding the Common Controls manifest failed' }
        if (Test-Path 'build\windows-ml\tape-asr.exe') {
            New-Item -ItemType Directory -Force -Path "$out\.speech" | Out-Null
            Copy-Item 'build\windows-ml\*' "$out\.speech\"
        }
        if (Test-Path 'build\fixtures\mic.pcm') {
            New-Item -ItemType Directory -Force -Path "$out\fixtures" | Out-Null
            Copy-Item 'build\fixtures\mic.pcm','build\fixtures\remote.pcm' "$out\fixtures\"
        }
    }
    if ($Smoke -or (Test-Path -LiteralPath "$out\.speech\tape-asr.exe")) {
        foreach ($line in Get-Content -LiteralPath (Join-Path $PSScriptRoot 'asr-model.sha256')) {
            $expected, $file = $line -split '\s+', 2
            $path = Join-Path "$out\.speech" $file
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $expected) {
                throw "Expected TinyASR-RU-IT. Refresh the speech models before building Tape ($file)."
            }
        }
    }
    if ($Smoke) {
        foreach ($path in @('Tape.exe','ffmpeg.exe','fixtures\mic.pcm','fixtures\remote.pcm',
            '.speech\tape-asr.exe','.speech\tape-speakers.exe','.speech\speaker.onnx',
            '.speech\en-ru-uk.tzf','.speech\silero_vad.onnx','.speech\tinylid.bin','.speech\segment.onnx',
            '.speech\sherpa-onnx-c-api.dll','.speech\onnxruntime.dll')) {
            if (!(Test-Path -LiteralPath (Join-Path $out $path))) { throw "Missing $path in $out" }
        }
        $dir = Join-Path (Get-Location) ("build\windows-smoke-" + [Guid]::NewGuid().ToString('N'))
        $run = Start-Process -FilePath $exe -ArgumentList ('--smoke "' + $dir + '"') -Wait -PassThru
        if ($run.ExitCode -ne 0 -or !(Test-Path "$dir\verified.txt")) { throw "Smoke failed ($($run.ExitCode)) at $dir" }
        Get-Content -Encoding UTF8 -LiteralPath "$dir\verified.txt"
    }
    Write-Output $exe
} finally {
    $env:BLOOD_CPU = $previousCpu
    Pop-Location
}
