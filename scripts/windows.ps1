# Windows x64, Developer PowerShell for Visual Studio + clang, lld and mt.
# Native build does not download speech models or run a real capture.
[CmdletBinding()]
param([switch]$Smoke, [switch]$SkipBuild)
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
$previousCpu = $env:BLOOD_CPU
$previousModels = $env:TAPE_MODELS_DIR
try {
    $out = Join-Path (Get-Location) 'build\windows'
    $exe = Join-Path $out 'Tape.exe'
    $speech = Join-Path $out '.speech'
    $runtime = foreach ($line in Get-Content -LiteralPath (Join-Path $PSScriptRoot 'speech-runtime.txt')) {
        $os, $file = $line -split '\s+', 2
        if ($os -in @('all','windows')) { $file }
    }
    if (-not $SkipBuild) {
        $env:BLOOD_CPU = 'generic'
        if ((& blood --version) -notmatch '^blood 0\.0\.30\b') { throw 'Blood 0.0.30 is required.' }
        foreach ($cmd in @('check', 'lint', 'test')) {
            & blood $cmd
            if ($LASTEXITCODE -ne 0) { throw "blood $cmd failed" }
        }
        New-Item -ItemType Directory -Force -Path $out | Out-Null
        & blood build --target windows-x64 -o $exe
        if ($LASTEXITCODE -ne 0) { throw 'blood build failed' }
        & mt.exe -nologo -manifest native\windows\Tape.manifest "-outputresource:$exe;#1"
        if ($LASTEXITCODE -ne 0) { throw 'Embedding the Common Controls manifest failed' }
        New-Item -ItemType Directory -Force -Path $speech | Out-Null
        foreach ($file in $runtime) {
            Copy-Item -LiteralPath (Join-Path 'build\windows-ml' $file) -Destination $speech
        }
        # Migrate the reusable staging directory from older builds.
        foreach ($file in @('en-ru-uk.tzf','silero_vad.onnx','tinylid.bin','segment.onnx',
            'speaker.onnx','echo.onnx','redimnet2-b2.onnx','nemotron-q8.gguf')) {
            $old = Join-Path $speech $file
            if (Test-Path -LiteralPath $old -PathType Leaf) { Remove-Item -LiteralPath $old }
        }
        if (Test-Path 'build\fixtures\mic.pcm') {
            New-Item -ItemType Directory -Force -Path "$out\fixtures" | Out-Null
            Copy-Item 'build\fixtures\mic.pcm','build\fixtures\remote.pcm' "$out\fixtures\"
        }
    }
    foreach ($file in $runtime) {
        $item = Get-Item -LiteralPath (Join-Path $speech $file) -Force
        if ($item.PSIsContainer -or !$item.Length -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Missing or invalid speech runtime file $file"
        }
    }
    if (@(Get-ChildItem -LiteralPath $speech -Force).Count -ne $runtime.Count) {
        throw "Unexpected files in $speech. Only the speech runtime and licenses belong in a package."
    }
    if ($Smoke) {
        foreach ($path in @('Tape.exe','ffmpeg.exe','fixtures\mic.pcm','fixtures\remote.pcm')) {
            if (!(Test-Path -LiteralPath (Join-Path $out $path))) { throw "Missing $path in $out" }
        }
        if (!$env:TAPE_MODELS_DIR) { $env:TAPE_MODELS_DIR = Join-Path (Get-Location) 'build\windows-ml' }
        $weights = Join-Path $env:TAPE_MODELS_DIR 'en-ru-uk.tzf'
        $digest = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'asr-model.sha256') -First 1) -split '\s+', 2
        if ((Get-FileHash -LiteralPath $weights -Algorithm SHA256).Hash -ne $digest[0]) {
            throw 'The smoke test requires TinyASR-RU-IT v2.'
        }
        $dir = Join-Path (Get-Location) ("build\windows-smoke-" + [Guid]::NewGuid().ToString('N'))
        $run = Start-Process -FilePath $exe -ArgumentList ('--smoke "' + $dir + '"') -Wait -PassThru
        if ($run.ExitCode -ne 0 -or !(Test-Path "$dir\verified.txt")) { throw "Smoke failed ($($run.ExitCode)) at $dir" }
        Get-Content -Encoding UTF8 -LiteralPath "$dir\verified.txt"
    }
    Write-Output $exe
} finally {
    $env:BLOOD_CPU = $previousCpu
    $env:TAPE_MODELS_DIR = $previousModels
    Pop-Location
}
