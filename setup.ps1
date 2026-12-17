# One-time setup: downloads stable-diffusion.cpp (CPU + Vulkan builds) and the SD 1.5 models.
# Safe to re-run: finished downloads are skipped, interrupted ones resume.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root = $PSScriptRoot

foreach ($d in 'bin\cpu', 'bin\vulkan', 'models\lora', 'outputs') {
    New-Item -ItemType Directory -Force -Path (Join-Path $root $d) | Out-Null
}

function Get-Engine($label, $pattern, $dest) {
    $existing = Get-ChildItem -Path $dest -Recurse -Include 'sd-cli.exe', 'sd.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($existing) { Write-Host "[$label] already installed: $($existing.FullName)"; return }
    Write-Host "[$label] looking up latest stable-diffusion.cpp release..."
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/leejet/stable-diffusion.cpp/releases?per_page=15' -Headers @{ 'User-Agent' = 'sd15-engine' }
    $asset = $rel | ForEach-Object { $_.assets } | Where-Object { $_.name -match $pattern -and $_.name -match '\.zip$' } | Select-Object -First 1
    if (-not $asset) {
        Write-Warning "[$label] no release asset matched '$pattern'. Open https://github.com/leejet/stable-diffusion.cpp/releases, download the matching Windows zip by hand and unzip it into $dest"
        return
    }
    $zip = Join-Path $env:TEMP $asset.name
    Write-Host "[$label] downloading $($asset.name)..."
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zip -Headers @{ 'User-Agent' = 'sd15-engine' }
    Expand-Archive -Path $zip -DestinationPath $dest -Force
    Remove-Item $zip -Force
    Write-Host "[$label] installed."
}

function Get-Model($label, $url, $file, $minBytes) {
    $path = Join-Path $root $file
    if ((Test-Path $path) -and ((Get-Item $path).Length -ge $minBytes)) { Write-Host "[$label] already present."; return }
    Write-Host "[$label] downloading (this can take a while)..."
    & curl.exe -L -C - --retry 5 --fail -o $path $url
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $path) -or (Get-Item $path).Length -lt $minBytes) {
        Write-Warning "[$label] download failed or file looks too small. Download it manually from: $url  and save it as: $path"
    } else {
        Write-Host "[$label] done."
    }
}

Get-Engine 'CPU engine'    'win-(cpu|avx2)-x64'   (Join-Path $root 'bin\cpu')
Get-Engine 'Vulkan engine' 'win-vulkan-x64' (Join-Path $root 'bin\vulkan')

if (-not (Get-ChildItem (Join-Path $root 'models') -File | Where-Object { $_.Extension -match 'gguf|safetensors|ckpt' -and $_.Name -notmatch '^(taesd|vae)' })) {
    Get-Model 'SD 1.5 Q8' 'https://huggingface.co/second-state/stable-diffusion-v1-5-GGUF/resolve/main/stable-diffusion-v1-5-pruned-emaonly-Q8_0.gguf' 'models\sd15-q8.gguf' 1700000000
}
Get-Model 'VAE (ft-mse)'          'https://huggingface.co/stabilityai/sd-vae-ft-mse-original/resolve/main/vae-ft-mse-840000-ema-pruned.safetensors' 'models\vae-ft-mse.safetensors' 100000000
Get-Model 'LCM-LoRA (fast mode)'  'https://huggingface.co/latent-consistency/lcm-lora-sdv1-5/resolve/main/pytorch_lora_weights.safetensors' 'models\lora\lcm-lora-sdv1-5.safetensors' 50000000
Get-Model 'TAESD (fast decoder)'  'https://huggingface.co/madebyollin/taesd/resolve/main/diffusion_pytorch_model.safetensors' 'models\taesd.safetensors' 1000000

# Copy the Visual C++ runtime next to the engines so they start on PCs that lack it
foreach ($exe in Get-ChildItem (Join-Path $root 'bin') -Recurse -Include 'sd-cli.exe', 'sd.exe') {
    foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll', 'vcomp140.dll') {
        $src = Join-Path $env:WINDIR "System32\$dll"
        if ((Test-Path $src) -and -not (Test-Path (Join-Path $exe.DirectoryName $dll))) { Copy-Item $src $exe.DirectoryName }
    }
}

Write-Host ''
Write-Host 'Setup finished. Run start.bat to launch the generator.'
