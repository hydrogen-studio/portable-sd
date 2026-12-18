#!/usr/bin/env bash
# One-time setup: downloads stable-diffusion.cpp (CPU + Vulkan builds) and the SD 1.5 models.
# Safe to re-run: finished downloads are skipped, interrupted ones resume.
set -u
cd "$(dirname "$0")" || exit 1
ROOT="$PWD"

for c in curl unzip python3; do
  command -v "$c" >/dev/null 2>&1 || { echo "Missing '$c'. Install it first (Ubuntu/Debian: sudo apt install curl unzip python3)"; exit 1; }
done
mkdir -p bin/cpu bin/vulkan models/lora outputs

get_engine() {  # label, regex, dest
  local label="$1" pattern="$2" dest="$3"
  if find "$dest" -type f \( -name sd-cli -o -name sd \) 2>/dev/null | grep -q .; then
    echo "[$label] already installed."; return
  fi
  echo "[$label] looking up latest stable-diffusion.cpp release..."
  local url
  url=$(curl -fsSL -H 'User-Agent: portable-sd' 'https://api.github.com/repos/leejet/stable-diffusion.cpp/releases?per_page=15' \
    | python3 -c "
import json, re, sys
pat = re.compile(sys.argv[1])
for rel in json.load(sys.stdin):
    for a in rel.get('assets', []):
        if pat.search(a['name']):
            print(a['browser_download_url']); sys.exit(0)
" "$pattern") || url=""
  if [ -z "$url" ]; then
    echo "WARNING: [$label] no matching release found (or GitHub rate limit). Download the Linux zip by hand from"
    echo "         https://github.com/leejet/stable-diffusion.cpp/releases and unzip it into $dest"
    return
  fi
  local tmp; tmp=$(mktemp --suffix=.zip)
  echo "[$label] downloading $(basename "$url")..."
  if curl -fL --retry 3 -o "$tmp" "$url" && unzip -oq "$tmp" -d "$dest"; then
    find "$dest" -type f \( -name sd-cli -o -name sd -o -name 'sd-*' \) -exec chmod +x {} \; 2>/dev/null
    echo "[$label] installed."
  else
    echo "WARNING: [$label] download or unzip failed."
  fi
  rm -f "$tmp"
}

get_model() {  # label, url, file, minBytes
  local label="$1" url="$2" file="$3" min="$4"
  if [ -f "$file" ] && [ "$(stat -c %s "$file")" -ge "$min" ]; then echo "[$label] already present."; return; fi
  echo "[$label] downloading (this can take a while)..."
  curl -L -C - --retry 5 --fail -o "$file" "$url"
  if [ -f "$file" ] && [ "$(stat -c %s "$file")" -ge "$min" ]; then echo "[$label] done."
  else echo "WARNING: [$label] download failed or file looks too small. Download it from: $url  and save it as: $ROOT/$file"; fi
}

get_engine 'CPU engine'    'Linux-Ubuntu-[0-9.]+-x86_64\.zip$'        bin/cpu
get_engine 'Vulkan engine' 'Linux-Ubuntu-[0-9.]+-x86_64-vulkan\.zip$' bin/vulkan

if ! find models -maxdepth 1 -type f \( -name '*.gguf' -o -name '*.safetensors' -o -name '*.ckpt' \) \
      ! -name 'taesd*' ! -name 'vae*' | grep -q .; then
  get_model 'SD 1.5 Q8' 'https://huggingface.co/second-state/stable-diffusion-v1-5-GGUF/resolve/main/stable-diffusion-v1-5-pruned-emaonly-Q8_0.gguf' models/sd15-q8.gguf 1700000000
fi
get_model 'VAE (ft-mse)'         'https://huggingface.co/stabilityai/sd-vae-ft-mse-original/resolve/main/vae-ft-mse-840000-ema-pruned.safetensors' models/vae-ft-mse.safetensors 100000000
get_model 'LCM-LoRA (fast mode)' 'https://huggingface.co/latent-consistency/lcm-lora-sdv1-5/resolve/main/pytorch_lora_weights.safetensors' models/lora/lcm-lora-sdv1-5.safetensors 50000000
get_model 'TAESD (fast decoder)' 'https://huggingface.co/madebyollin/taesd/resolve/main/diffusion_pytorch_model.safetensors' models/taesd.safetensors 1000000

echo
echo "Setup finished. Run: bash start.sh"
echo "For GPU mode you also need Vulkan drivers: sudo apt install libvulkan1 mesa-vulkan-drivers"
