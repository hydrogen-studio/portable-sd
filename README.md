<div align="center">

<img src="docs/assets/banner.svg" alt="Portable SD banner" width="100%">

# Portable SD

**A Stable Diffusion image generator that lives on a pen drive.**
Plug it into any Windows PC, double-click one file, and start creating images in your browser, with no Python, no installer and no internet needed after setup.

[![Platform](https://img.shields.io/badge/platform-Windows%2010%2F11-0078D6?logo=windows&logoColor=white)](#requirements)
[![Engine](https://img.shields.io/badge/engine-stable--diffusion.cpp-7c9cff)](https://github.com/leejet/stable-diffusion.cpp)
[![Backends](https://img.shields.io/badge/backends-CPU%20%7C%20Vulkan%20GPU-9fe3b4)](#gpu-or-cpu)
[![Offline](https://img.shields.io/badge/runs-100%25%20offline-ffcf6b)](#how-it-works)
[![License: MIT](https://img.shields.io/badge/license-MIT-lightgrey)](LICENSE)

[**Live preview**](https://hydrogen-studio.github.io/portable-sd/) &nbsp;·&nbsp; [Quick start](#quick-start) &nbsp;·&nbsp; [Models](#models) &nbsp;·&nbsp; [Troubleshooting](#troubleshooting)

</div>

---

## Why this exists

Most local image generators need Python, CUDA, gigabytes of dependencies and an afternoon of setup. Portable SD takes a different route:

- **Nothing to install.** Everything, including the engine and models, sits in one folder.
- **Works on any PC.** NVIDIA, AMD and Intel GPUs run through Vulkan. No GPU? It falls back to the CPU.
- **Private by design.** Prompts and images never leave the machine.
- **Pen-drive friendly.** Set it up once at home, then use it on a friend's computer with no internet.

## Features

| | |
|---|---|
| **Browser UI** | A clean local web page with prompt, negative prompt, size, seed, steps, CFG and a thumbnail history. |
| **Three modes** | *Fast* (LCM, 4 steps), *Turbo* (SD-Turbo, 4 steps) and *Quality* (DPM++ 2M with Karras, 20 steps). |
| **GPU and CPU** | Vulkan GPU acceleration with automatic CPU retry if the GPU run fails. |
| **CPU vs GPU test** | One button benchmarks both on the current PC and picks the faster one. |
| **Model manager** | Install models from a built-in list or a pasted link, and shrink models to Q8 `.gguf`. |
| **Resumable downloads** | Interrupted downloads continue where they stopped. |
| **Fast preview decoder** | Optional TAESD decoder for quicker, lighter decoding. |
| **Auto-saved** | Every image is saved to `outputs/` with its seed in the file name. |

## Quick start

### Requirements

- Windows 10 or 11, 64-bit
- A 16 GB or larger USB drive (USB 3 is much faster) or any folder on your disk
- Internet **only** for the first setup (about 2 GB of downloads)
- 8 GB RAM recommended for SD 1.5

### 1. Get the files

```powershell
git clone https://github.com/hydrogen-studio/portable-sd.git
```

Or press **Code → Download ZIP** and unzip it onto your pen drive.

### 2. Run the one-time setup

Double-click **`setup.bat`**. It downloads:

- the stable-diffusion.cpp engine (CPU build and Vulkan GPU build)
- Stable Diffusion 1.5 in Q8 `.gguf` format (about 1.7 GB)
- the improved VAE, the LCM-LoRA for fast mode and the TAESD fast decoder

It is safe to run again: finished downloads are skipped and broken ones resume.

### 3. Generate

Double-click **`start.bat`**. Your browser opens at `http://localhost:7860`. Type a prompt and press **Generate**.

> **On a friend's PC:** plug in the drive, run `start.bat`, wait for the browser. Close the black window before unplugging.

## Modes

| Mode | Sampler | Steps | CFG | Best for |
|---|---|---|---|---|
| **Fast** | LCM + LCM-LoRA | 4 | 1.5 | Quick drafts on SD 1.5 |
| **Turbo** | Euler a | 4 | 1.0 | SD-Turbo models |
| **Quality** | DPM++ 2M, Karras | 20 | 6.0 | Best detail, slower |

The page picks a sensible mode automatically from the model name.

## Models

Open **Install or shrink models** in the web page, or copy a single-file checkpoint into `models/`.

| Works | Notes |
|---|---|
| SD 1.x, SD 2.x | Fast mode (LCM) is for SD 1.5 only |
| SD-Turbo | Keep `turbo` in the file name |
| SDXL (single file) | Keep `xl` in the file name. Needs much more RAM |
| `.safetensors`, `.gguf`, `.ckpt` | |

FLUX-style models that are split into several files are **not** supported.

**Shrink** creates a smaller Q8 `.gguf` copy of a model (often under 2 GB for SD 1.5). Delete the original yourself afterwards.

### Built-in model list

| Model | Size |
|---|---|
| SD 1.5 Q8, general use | 1.76 GB |
| SD 1.5 Q4, low RAM | 1.57 GB |
| SD-Turbo Q4, very fast | 1.85 GB |

## GPU or CPU

The GPU option uses **Vulkan**, which works on NVIDIA, AMD and Intel graphics. If a GPU run fails, the app retries on the CPU automatically. If GPU images look broken (common on some integrated AMD chips), choose **CPU**, or keep **decode on CPU** ticked. Use **Test CPU vs GPU on this PC** to see which is faster on the machine in front of you.

## How it works

```mermaid
flowchart LR
    A[Browser UI<br/>ui.html] -- fetch /generate --> B[server.ps1<br/>PowerShell HttpListener]
    B -- starts process --> C[stable-diffusion.cpp<br/>sd-cli.exe]
    C -- writes PNG --> D[(outputs/)]
    B -- serves /outputs --> A
    M[(models/)] --> C
```

1. `start.bat` launches `server.ps1`, a tiny web server built on .NET's `HttpListener`. Nothing else is required, because PowerShell ships with Windows.
2. The page posts your settings to `/generate`. The server clamps them to safe ranges and runs `sd-cli.exe` from [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp).
3. The finished PNG lands in `outputs/` and the page shows it.

## Project layout

```
portable-sd/
├── setup.bat        one-time setup launcher
├── setup.ps1        downloads engine + models
├── start.bat        starts the generator
├── server.ps1       local web server and job runner
├── ui.html          the web interface
├── docs/            GitHub Pages preview site
├── bin/             engines (created by setup, git-ignored)
├── models/          checkpoints, LoRA, VAE (git-ignored)
└── outputs/         your generated images (git-ignored)
```

## Troubleshooting

| Problem | Fix |
|---|---|
| "CPU engine missing" | Run `setup.bat` again. If a download failed, grab the Windows zip from the [releases page](https://github.com/leejet/stable-diffusion.cpp/releases) and unzip it into `bin\cpu` or `bin\vulkan`. |
| "Could not start on port 7860" | The generator is already running. Close the other black window. |
| Broken or noisy GPU images | Choose **CPU**, or tick *decode the final image on CPU*. |
| Out of memory | Use a Q4 model, a smaller size such as 384 × 384, or close other apps. |
| Very slow | Use USB 3, **Fast** mode, and more CPU threads. |
| A download keeps failing | Re-run `setup.bat`. Downloads resume. Or save the file manually to the path shown in the warning. |

## Security notes

- The server listens on `localhost` only and cannot be reached from other computers.
- Requests that change anything (`POST`) are accepted only when they come from the app's own page.
- Model links must be `https://` and end in `.safetensors`, `.gguf` or `.ckpt`.

## Preview website

The [`docs/`](docs) folder is a static site for GitHub Pages. It explains the project and includes a **cloud demo** that generates images in the browser so visitors can try prompts before downloading. The cloud demo uses a free third-party image service, while the real tool runs fully offline on your own PC.

To publish it: **Settings → Pages → Deploy from a branch → `main` / `/docs`**.

## Credits

- [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp) by leejet, the inference engine
- [Stable Diffusion 1.5](https://huggingface.co/runwayml/stable-diffusion-v1-5), [SD-Turbo](https://huggingface.co/stabilityai/sd-turbo), [LCM-LoRA](https://huggingface.co/latent-consistency/lcm-lora-sdv1-5) and [TAESD](https://huggingface.co/madebyollin/taesd) model authors
- GGUF conversions by [second-state](https://huggingface.co/second-state/stable-diffusion-v1-5-GGUF)

Model weights are **not** part of this repository and have their own licenses. Check each model's license before use.

## License

The scripts and web page in this repository are released under the [MIT License](LICENSE).
