# Local SD 1.5 web UI. Serves ui.html on http://localhost:7860 and runs stable-diffusion.cpp per request.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$port = 7860
$outDir = Join-Path $root 'outputs'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

function Find-Exe($backend) {
    $dir = Join-Path $root "bin\$backend"
    Get-ChildItem -Path $dir -Recurse -Include 'sd-cli.exe', 'sd.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
}

function Quote($s) { '"' + (([string]$s) -replace '[\r\n]+', ' ' -replace '"', '\"') + '"' }

function Send($ctx, [int]$code, [string]$type, [byte[]]$bytes) {
    $ctx.Response.StatusCode = $code
    $ctx.Response.ContentType = $type
    $ctx.Response.ContentLength64 = $bytes.Length
    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $ctx.Response.OutputStream.Close()
}
function SendJson($ctx, $obj, [int]$code = 200) {
    Send $ctx $code 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Depth 5 -Compress)))
}

function Clamp($v, $lo, $hi) { [Math]::Max($lo, [Math]::Min($hi, $v)) }

$mdir = Join-Path $root 'models'
New-Item -ItemType Directory -Force -Path $mdir | Out-Null
$script:job = $null; $script:msg = ''
function Get-Models { @(Get-ChildItem $mdir -File | Where-Object { $_.Extension -match '^\.(safetensors|gguf|ckpt)$' -and $_.Name -notmatch '^(taesd|vae)|\.part\.' } | ForEach-Object { @{ name = $_.Name; gb = [Math]::Round($_.Length / 1e9, 2) } }) }

function Start-Job2($exe, $arguments, $part, $final) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $exe; $psi.Arguments = $arguments; $psi.UseShellExecute = $false
    $script:job = @{ p = [Diagnostics.Process]::Start($psi); part = $part; final = $final }
    $script:msg = ''
}
function Job-Status {
    $j = $script:job
    if (-not $j) { return $script:msg }
    $n = [IO.Path]::GetFileName($j.final)
    if (-not $j.p.HasExited) {
        $mb = if (Test-Path $j.part) { [int]((Get-Item $j.part).Length / 1MB) } else { 0 }
        return "Working on $n ($mb MB written)..."
    }
    if ($j.p.ExitCode -eq 0 -and (Test-Path $j.part)) { Move-Item $j.part $j.final -Force; $script:msg = "Ready: $n" }
    else { $script:msg = "Failed: $n. Check internet and free space, then try again (downloads resume)." }
    $script:job = $null
    return $script:msg
}
function Install-Model($r) {
    if ($script:job -and -not $script:job.p.HasExited) { return @{ ok = $false; error = 'Another install is running.' } }
    $url = [string]$r.url; $n = [string]$r.name
    if (-not $n) { $n = [IO.Path]::GetFileName(($url -split '\?')[0]) }
    if ($url -notmatch '^https://[^\s"]+$' -or $n -notmatch '^[\w\-. ]+\.(safetensors|gguf|ckpt)$') { return @{ ok = $false; error = 'Need an https link and a file name ending in .safetensors, .gguf or .ckpt' } }
    $final = Join-Path $mdir $n
    Start-Job2 'curl.exe' ('-L -C - --retry 5 --fail -o "{0}.part" "{1}"' -f $final, $url) "$final.part" $final
    return @{ ok = $true }
}
function Shrink-Model($r) {
    if ($script:job -and -not $script:job.p.HasExited) { return @{ ok = $false; error = 'Another install is running.' } }
    $src = Join-Path $mdir ([IO.Path]::GetFileName([string]$r.name))
    $exe = Find-Exe 'cpu'
    if (-not $exe -or -not (Test-Path $src)) { return @{ ok = $false; error = 'CPU engine or model missing.' } }
    $base = Join-Path $mdir ([IO.Path]::GetFileNameWithoutExtension($src) + '-q8')
    Start-Job2 $exe.FullName ('-M convert -m "{0}" -o "{1}.part.gguf" --type q8_0' -f $src, $base) "$base.part.gguf" "$base.gguf"
    return @{ ok = $true }
}

function Run-Generation($req) {
    $backend = if ($req.backend -eq 'vulkan') { 'vulkan' } else { 'cpu' }
    $exe = Find-Exe $backend
    if (-not $exe) { return @{ ok = $false; error = "The $backend engine is not installed. Run setup.bat again." } }

    $mname = [IO.Path]::GetFileName([string]$req.model)
    $model = Join-Path $mdir $mname
    if (-not $mname -or -not (Test-Path $model)) { return @{ ok = $false; error = 'Pick a model, or install one first.' } }
    $xl = $mname -match '(?i)xl'
    $sd15 = -not $xl -and $mname -notmatch '(?i)turbo|sd2|v2-'
    $vae = Join-Path $root 'models\vae-ft-mse.safetensors'
    $taesd = Join-Path $root 'models\taesd.safetensors'
    $loraDir = Join-Path $root 'models\lora'

    $w = Clamp ([int]$req.width) 256 1024
    $h = Clamp ([int]$req.height) 256 1024
    $w = [int]([Math]::Round($w / 64.0) * 64); $h = [int]([Math]::Round($h / 64.0) * 64)
    $steps = Clamp ([int]$req.steps) 1 50
    $cfg = [Math]::Max(1.0, [Math]::Min(15.0, [double]$req.cfg))
    $threads = Clamp ([int]$req.threads) 1 64
    $seed = [int64]$req.seed
    if ($seed -lt 0) { $seed = Get-Random -Minimum 1 -Maximum 2147483647 }

    $fast = ($req.mode -eq 'fast' -and $sd15 -and (Test-Path (Join-Path $loraDir 'lcm-lora-sdv1-5.safetensors')))
    $prompt = [string]$req.prompt
    if ($fast) { $prompt = "$prompt <lora:lcm-lora-sdv1-5:1>" }
    $sampler = if ($fast) { 'lcm' } elseif ($req.mode -eq 'turbo') { 'euler_a' } else { 'dpm++2m' }

    $name = 'img_{0}_{1}.png' -f (Get-Date -Format 'yyyyMMdd_HHmmss'), $seed
    $outFile = Join-Path $outDir $name

    $base = @('-m', (Quote $model))
    if ($sd15 -and (Test-Path $vae)) { $base += @('--vae', (Quote $vae)) }
    if ($req.taesd -and -not $xl -and (Test-Path $taesd)) { $base += @('--taesd', (Quote $taesd)) }
    if ($fast -and (Test-Path $loraDir)) { $base += @('--lora-model-dir', (Quote $loraDir)) }
    $base += @('-p', (Quote $prompt), '-n', (Quote $req.negative), '-H', $h, '-W', $w,
        '--steps', $steps, '--cfg-scale', $cfg.ToString([Globalization.CultureInfo]::InvariantCulture),
        '--sampling-method', $sampler, '-s', $seed, '-t', $threads, '-o', (Quote $outFile))
    if ($backend -eq 'vulkan') {
        $base += '--vae-tiling'
        if ($req.vaecpu) { $base += '--vae-on-cpu' }
    }

    # Try with the Karras scheduler for quality mode; retry without it if this build doesn't know the flag.
    $attempts = @()
    if ($req.mode -eq 'quality') { $attempts += , ($base + @('--scheduler', 'karras')) }
    $attempts += , $base

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $log = ''
    foreach ($a in $attempts) {
        $psi = New-Object Diagnostics.ProcessStartInfo
        $psi.FileName = $exe.FullName
        $psi.Arguments = ($a -join ' ')
        $psi.WorkingDirectory = $exe.DirectoryName
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $p = [Diagnostics.Process]::Start($psi)
        $so = $p.StandardOutput.ReadToEndAsync()
        $se = $p.StandardError.ReadToEndAsync()
        $p.WaitForExit()
        $log = ($so.Result + "`n" + $se.Result).Trim()
        if ((Test-Path $outFile) -and $p.ExitCode -eq 0) { break }
        if ($log -notmatch '(?i)scheduler') { break }
    }
    $sw.Stop()

    $tail = (($log -split "`r?`n") | Select-Object -Last 14) -join "`n"
    if (Test-Path $outFile) {
        return @{ ok = $true; file = $name; seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1); seed = $seed; log = $tail }
    }
    return @{ ok = $false; error = 'Generation failed. See log below.'; log = $tail }
}

$cores = [int](Get-CimInstance Win32_Processor | Measure-Object NumberOfCores -Sum).Sum

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$port/")
try { $listener.Start() } catch { Write-Host "Could not start on port $port. Is it already running? $_" -ForegroundColor Red; Read-Host 'Press Enter to close'; exit 1 }

Write-Host "SD 1.5 generator running at http://localhost:$port/  (close this window to stop)" -ForegroundColor Green
Start-Process "http://localhost:$port/"

while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    try {
        $path = $ctx.Request.Url.AbsolutePath
        $method = $ctx.Request.HttpMethod
        if ($method -eq 'GET' -and ($path -eq '/' -or $path -eq '/index.html')) {
            Send $ctx 200 'text/html; charset=utf-8' ([IO.File]::ReadAllBytes((Join-Path $root 'ui.html')))
        }
        elseif ($method -eq 'GET' -and $path -eq '/info') {
            SendJson $ctx @{
                cpu = [bool](Find-Exe 'cpu'); vulkan = [bool](Find-Exe 'vulkan')
                models = @(Get-Models); status = [string](Job-Status); cores = $cores
            }
        }
        elseif ($method -eq 'GET' -and $path -like '/outputs/*') {
            $f = Join-Path $outDir ([IO.Path]::GetFileName($path))
            if (Test-Path $f) { Send $ctx 200 'image/png' ([IO.File]::ReadAllBytes($f)) }
            else { Send $ctx 404 'text/plain' ([Text.Encoding]::UTF8.GetBytes('not found')) }
        }
        elseif ($method -eq 'POST' -and $ctx.Request.Headers['Origin'] -ne "http://localhost:$port") {
            SendJson $ctx @{ ok = $false; error = 'Blocked: request did not come from this app.' } 403
        }
        elseif ($method -eq 'POST' -and ($path -eq '/install' -or $path -eq '/shrink')) {
            $r = (New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)).ReadToEnd() | ConvertFrom-Json
            if ($path -eq '/install') { SendJson $ctx (Install-Model $r) } else { SendJson $ctx (Shrink-Model $r) }
        }
        elseif ($method -eq 'POST' -and $path -eq '/generate') {
            $reader = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
            $req = $reader.ReadToEnd() | ConvertFrom-Json
            Write-Host ("[{0}] generating ({1}, {2}, {3}x{4}, {5} steps)..." -f (Get-Date -Format 'HH:mm:ss'), $req.backend, $req.mode, $req.width, $req.height, $req.steps)
            $res = Run-Generation $req
            if (-not $res.ok -and $req.backend -eq 'vulkan' -and (Find-Exe 'cpu')) {
                Write-Host '    GPU run failed, retrying on CPU...' -ForegroundColor Yellow
                $req.backend = 'cpu'
                $res = Run-Generation $req
                if ($res.ok) { $res.note = 'GPU failed, this one ran on CPU' }
            }
            Write-Host ("    -> " + $(if ($res.ok) { "done in $($res.seconds)s" } else { 'failed' }))
            SendJson $ctx $res
        }
        else { Send $ctx 404 'text/plain' ([Text.Encoding]::UTF8.GetBytes('not found')) }
    }
    catch {
        try { SendJson $ctx @{ ok = $false; error = "$_" } 500 } catch {}
    }
}
