# Minimalist Viewer

A fast, minimalist, hardware-accelerated image viewer for macOS built with **Swift, AppKit, and Metal**.

## Features

- **Apple Silicon Hardware Acceleration:** Uses `ImageIO` hardware decoders (HEIC/HEIF, JPEG, PNG, GIF, WebP, AVIF, TIFF, BMP, ICO, JP2 — non-RAW) with EXIF orientation and Display P3 color support, rendered on-demand with Metal.
- **High-Quality Scaling:** Exact 1:1 physical pixel rendering, hardware mipmapped downscaling for large images, and selectable **Lanczos-3**, **Catmull-Rom Bicubic**, or **Bilinear** Metal shaders for upscaling small images.
- **Instant Full-Screen & Minimal Chrome:** Opens double-clicked images directly in instant borderless full-screen with toolbars hidden and an auto-hiding **Liquid Glass** floating HUD on bottom hover.
- **Remote-Share Friendly:** Non-sandboxed with async, non-`mmap` I/O for mounted SMB/NFS/WebDAV shares.
- **Fast Navigation & File Management:**
  - Click image: toggle Actual Size (1:1) / Fit
  - Scroll wheel / pinch: cursor-anchored zoom
  - Click & drag: pan
  - `←` / `→` / `Space` (`Shift+Space`): step through images in the same folder
  - `DEL` / `⌫`: move to Trash (with `⌘Z` Undo, configurable confirmation, and optional immediate permanent delete when Trash is unavailable)
  - `F`: toggle full-screen / windowed
  - `U`: toggle small-image upscaling
  - `I`: pin / unpin floating HUD
  - `ESC`: quit immediately

## Building

Requires macOS 14+ and Xcode or Xcode Command Line Tools (`swift`).

```bash
./scripts/build_app.sh release
```

This builds `build/MinimalistViewer.app`. Copy it to `/Applications/` and optionally set it as the default app for image types via Finder (**Get Info → Open with → Change All…**).
