# MinimalistViewer

A fast, minimalist (mostly), hardware-accelerated image viewer for macOS built with **Swift, AppKit, Metal, MetalFX, and Core ML**.

## System Requirements

- **Mac with Apple Silicon** (M1, M2, M3, M4 or later — **Intel Macs are not supported**).
- **macOS 14 (Sonoma) or later** *(native Liquid Glass HUD styling is automatically used on macOS 26+)*.

## Features

- **Apple Silicon Hardware Acceleration & HDR/EDR:** Uses `ImageIO` hardware decoders (`JPG`, `PNG`, `HEIC/HEIF`, `GIF`, `WebP`, `AVIF`, `TIFF`, `BMP`, `ICO`, `JP2` — non-RAW) with EXIF orientation, Display P3, and 16-bit half-float **HDR / EDR** (iPhone Gain Maps, HDR AVIF/PNG) rendered on-demand on Metal (0% idle CPU/GPU).
- **Five GPU & Neural Engine Upscaling Modes + Sharp MPS Downscaling:** Exact 1:1 physical pixel rendering, 16-bit linear-float **MPS Lanczos** or **Hardware Mipmap** downscaling for large images, and selectable **Lanczos-3**, **Bicubic**, **Bilinear**, **MetalFX Spatial**, and **Core ML Neural Engine** upscaling for small images.
- **Save Processed Copy (`⌘S`):** Export the currently upscaled, downscaled, rotated, or mirrored image as PNG, JPEG, or HEIC without modifying the original file.
- **Folder Sorting, Shuffle & Slideshow:** Sort by Name, Date Modified, Date Created, or File Size (asc/desc), deck-style no-repeat **Shuffle (`X`)**, and **Slideshow (`P`)** with configurable interval and display wake lock.
- **Instant Full-Screen & Liquid Glass Chrome:** Opens double-clicked images directly in instant borderless full-screen with toolbars hidden and an auto-hiding **Liquid Glass** floating HUD on bottom hover.
- **Remote-Share Friendly:** Non-sandboxed with async, non-`mmap` I/O for mounted SMB/NFS/WebDAV network shares.
- **Fast Culling & Undo:** Move images to Trash with `DEL` / `⌫` and restore with `⌘Z` (with configurable confirmation and safe permanent-delete handling for shares without Trash support).

## Controls & Shortcuts

All keyboard shortcuts can be remapped in **Settings (`⌘,`) → Shortcuts**. Default bindings:

| Input | Action |
| :--- | :--- |
| **Click image** | Toggle Actual Size (`1:1` physical pixels) / Fit |
| **Scroll wheel / Trackpad pinch** | Cursor-anchored zoom in/out |
| **Click & drag** | Pan zoomed image |
| **`→` / `Space`** | Next image in folder |
| **`←` / `Shift+Space`** | Previous image in folder |
| **`Home`** | Jump to first image in folder |
| **`End`** | Jump to last image in folder |
| **`P`** | Play / Pause slideshow |
| **`X`** | Toggle deck-style Shuffle (random order, no repeats) |
| **`DEL` / `⌫`** | Move to Trash (configurable confirmation) |
| **`⌘Z`** | Undo last Trash delete |
| **`⌘S`** | Save processed / upscaled copy as PNG, JPEG, or HEIC |
| **`⌘C`** | Copy current image to clipboard |
| **`⌘R`** | Reveal current image in Finder |
| **`R` / `⇧R`** | Rotate 90° clockwise / counterclockwise (instant GPU view rotation) |
| **`H` / `V`** | Mirror horizontally / flip vertically (instant GPU flip) |
| **`C`** | Instant A/B compare active scaler against baseline (0 ms) |
| **`S`** | Cycle active upscaler / downscaler live |
| **`B`** | Cycle canvas background (Black / Charcoal / Neutral Gray / Ambient Blurred) |
| **`F`** | Toggle Instant Full-Screen / Windowed |
| **`U`** | Toggle small-image upscaling |
| **`I`** | Pin / unpin floating Liquid Glass HUD |
| **`0` / `1` / `+` / `-`** | Fit / Actual Size / Zoom in & out |
| **`⌘,`** | Open Settings (General & Shortcuts tabs) |
| **`ESC`** | Quit immediately |

---

## Scaling Options

Open **Settings (`⌘,`) → General → Scaling & Hardware Acceleration** to switch upscalers and downscalers live while viewing any image (or tap **`C`** for instant A/B baseline comparison and **`S`** to cycle filters):

### Upscaling (Small Images)

| Upscaler | Hardware | Description |
| :--- | :--- | :--- |
| **Lanczos-3** | Metal GPU | Sharp 6×6 windowed-sinc shader in linear light. Best overall mathematical sharpness for photos. |
| **Bicubic** | Metal GPU | Smooth 4×4 Catmull-Rom shader in linear light. Clean, natural upscaling with zero edge ringing. |
| **Bilinear** | Metal GPU | Fastest hardware texture filtering. Softer edges with minimal GPU work. |
| **MetalFX** | MetalFX GPU | Apple's edge-aware spatial scaler (up to 4×, transitioning to Lanczos-3 at higher zoom). Great for diagonal edges and clean 1.5×–2× upscales. |
| **Neural** | Apple Neural Engine (Core ML) | AI super-resolution running asynchronously on the ANE. Renders instantly with Lanczos-3, then swaps in the enhanced texture. Includes a live **Neural Strength (0%–100%)** GPU blend slider to keep natural film grain and prevent over-smoothing. |

### Downscaling (Large Images)

| Downscaler | Hardware | Description |
| :--- | :--- | :--- |
| **Lanczos (MPS)** | Metal Performance Shaders GPU | Apple `MPSImageLanczosScale` in 16-bit linear float. Crisper fine detail on high-res photos, especially on non-Retina external monitors. |
| **Hardware Mipmaps** | Metal GPU | Linear-light hardware trilinear mipmap pyramid. Ultra-fast continuous zoom with smooth anti-aliasing. |

### Neural Engine Models

When **Neural** is selected in Settings, you can choose between four model slots:

1. **Natural 2× (Built-in — Default):** Bundles **`2xNomosUni_span_multijpg`** (FP16 SPAN architecture, ~850 KB). Works offline out of the box, runs very fast on the Apple Neural Engine, and preserves natural skin texture, film grain, and depth-of-field bokeh without looking plastic.
2. **Fast 4× (x4v3 FP16):** Optional one-click download of **`Real-ESRGAN x4v3`** (compact SRVGGNet). Fast 4× upscaling for very small images.
3. **Quality 4× (x4plus):** Optional one-click download of **`Real-ESRGAN x4plus`** (23-block RRDBNet). Slower, maximum 4× detail reconstruction.
4. **Custom:** Import any compatible **`.mlmodel`**, **`.mlpackage`**, or **`.mlmodelc`** super-resolution model.

---

## Importing Custom Core ML Models

MinimalistViewer dynamically inspects image-to-image and 4D tensor (`[1, 3, H, W]`) Core ML super-resolution models and automatically handles overlapped tiling on the Apple Neural Engine.

### Option A — Import a Pre-Converted Core ML Model
1. Download any Core ML super-resolution model (`.mlpackage`, `.mlmodel`, or `.mlmodelc`).
2. Open **Settings (`⌘,`) → Neural → Custom**.
3. Click **Import Core ML Model…** and select the file or `.mlpackage` bundle. MinimalistViewer compiles and caches it locally in `~/Library/Application Support/MinimalistViewer/Models/`.

### Option B — Convert Any OpenModelDB PyTorch Model (`.pth` / `.safetensors`)
Use the included conversion script ([scripts/convert_to_coreml.py](scripts/convert_to_coreml.py)) with [`uv`](https://docs.astral.sh/uv/) (no global Python setup needed):

```bash
uv run --python 3.12 --with torch --with spandrel --with coremltools --with safetensors \
  scripts/convert_to_coreml.py /path/to/your_model.pth
```

This outputs an ANE-optimized FP16 `.mlpackage` in `build/models/` that you can immediately import via **Settings → Neural → Custom**.

### Recommended Model Resources
- **[OpenModelDB](https://openmodeldb.info/):** Curated database of community super-resolution models with visual comparisons (look for **2× NomosUni**, **SPAN**, **RealPLKSR**, and **NMKD-Superscale / Siax** for natural photography).
- **[Phips / 2xNomosUni_span_multijpg (Hugging Face)](https://huggingface.co/Phips/2xNomosUni_span_multijpg):** Official model card for the built-in Natural 2× model.
- **[VincentGOURBIN / RealESRGAN-CoreML (Hugging Face)](https://huggingface.co/VincentGOURBIN/RealESRGAN-CoreML):** Pre-converted FP16 `.mlpackage` Real-ESRGAN variants (`x4v3`, `x4v3-denoise`, `x4plus`, `UltraSharp`).
- **[mlboydaisuke / Real-ESRGAN-x4-CoreML (Hugging Face)](https://huggingface.co/mlboydaisuke/Real-ESRGAN-x4-CoreML):** Pre-converted Core ML Real-ESRGAN 4× package.

---

## Building & Installing

Requires **macOS 14+** on **Apple Silicon** and Xcode or Xcode Command Line Tools (`swift`).

```bash
./scripts/build_app.sh release
```

This builds `build/MinimalistViewer.app`. To package a distributable `.dmg` installer:

```bash
./scripts/package_dmg.sh
```

To install locally:

```bash
rm -rf /Applications/MinimalistViewer.app
cp -R build/MinimalistViewer.app /Applications/
```

To set it as your default viewer for an image format, right-click an image in Finder → **Get Info** → **Open with:** select **MinimalistViewer** → click **Change All…**.

### Gatekeeper / Unsigned App Notice

MinimalistViewer is ad-hoc signed rather than notarized with an Apple Developer ID. If you download a pre-built `.app` from GitHub Releases, macOS Gatekeeper may warn that the app *"cannot be opened"* or *"is damaged"* because of the download quarantine flag.

You can clear the quarantine attribute in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/MinimalistViewer.app
```

Alternatively, without using Terminal: try opening **MinimalistViewer** once, dismiss the warning, then go to **System Settings → Privacy & Security**, scroll down to the **Security** section, and click **Open Anyway**.

*(If you build the app locally from source using `./scripts/build_app.sh release`, macOS does not attach a quarantine flag and this step is not needed.)*

---

## Licenses & Attribution

- **MinimalistViewer:** Licensed under the [GNU General Public License v3.0](LICENSE).
- **Bundled Model (`2xNomosUni_span_multijpg`):** Created by Philip Hofmann ([Phips](https://huggingface.co/Phips/2xNomosUni_span_multijpg)), converted to Core ML FP16, and redistributed under the [Creative Commons Attribution 4.0 International (CC-BY-4.0)](https://creativecommons.org/licenses/by/4.0/) license.
- **Optional Downloadable Models (`Real-ESRGAN x4v3` & `x4plus`):** Created by Xintao Wang et al. ([xinntao/Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN)), licensed under the BSD-3-Clause license.
