#!/usr/bin/env python3
"""
Convert any OpenModelDB / Spandrel PyTorch super-resolution model (.pth / .safetensors)
into an Apple Neural Engine-optimized FP16 Core ML (.mlpackage) for Minimalist Viewer.

Usage:
    # Convert the built-in 2x-NomosUni SPAN preset (downloads automatically):
    python3 scripts/convert_to_coreml.py --preset 2x-nomos-span

    # Or convert any local .pth / .safetensors model from OpenModelDB:
    python3 scripts/convert_to_coreml.py /path/to/model.pth --tile-size 512 --out ./MyModel.mlpackage

Dependencies:
    pip install torch spandrel coremltools
"""

import argparse
import pathlib
import sys
import urllib.request

PRESETS = {
    "2x-nomos-span": {
        "name": "2xNomosUni_span_multijpg",
        "url": "https://huggingface.co/AshtakaOOf/safetensored-upscalers/resolve/main/span/2xNomosUni_span_multijpg.safetensors",
        "filename": "2xNomosUni_span_multijpg.safetensors",
        "tile_size": 512,
    },
    "2x-nomos-compact": {
        "name": "2xNomosUni_compact_multijpg",
        "url": "https://huggingface.co/AshtakaOOf/safetensored-upscalers/resolve/main/compact/2xNomosUni_compact_multijpg.safetensors",
        "filename": "2xNomosUni_compact_multijpg.safetensors",
        "tile_size": 512,
    },
}


def download_preset(preset_key: str, cache_dir: pathlib.Path) -> pathlib.Path:
    info = PRESETS[preset_key]
    cache_dir.mkdir(parents=True, exist_ok=True)
    dest = cache_dir / info["filename"]
    if dest.exists() and dest.stat().st_size > 0:
        print(f"Using cached weights: {dest}")
        return dest

    print(f"Downloading {info['name']} from {info['url']} ...")
    urllib.request.urlretrieve(info["url"], dest)
    print(f"Downloaded {dest.stat().st_size / (1024 * 1024):.2f} MB -> {dest}")
    return dest


def convert_to_coreml(
    weights_path: pathlib.Path,
    output_path: pathlib.Path,
    tile_size: int = 512,
) -> None:
    import torch
    import coremltools as ct
    from spandrel import ModelLoader

    print(f"Loading model via Spandrel: {weights_path}")
    descriptor = ModelLoader().load_from_file(str(weights_path))
    scale = getattr(descriptor, "scale", 2)
    arch = getattr(descriptor, "architecture", None)
    arch_name = getattr(arch, "name", type(descriptor.model).__name__)
    print(f"Detected architecture: {arch_name} | scale: {scale}x")

    torch_model = descriptor.model.eval().cpu().float()

    class ClampedSRWrapper(torch.nn.Module):
        def __init__(self, m: torch.nn.Module):
            super().__init__()
            self.m = m

        def forward(self, x: torch.Tensor) -> torch.Tensor:
            out = self.m(x)
            return torch.clamp(out, 0.0, 1.0) * 255.0

    wrapped = ClampedSRWrapper(torch_model).eval()

    example_input = torch.randn(1, 3, tile_size, tile_size, dtype=torch.float32)
    print(f"Tracing TorchScript model for {tile_size}x{tile_size} -> {tile_size * scale}x{tile_size * scale} ...")
    with torch.no_grad():
        traced = torch.jit.trace(wrapped, example_input)

    print("Converting to Core ML FP16 MLProgram (.mlpackage) ...")
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.ImageType(
                name="input",
                shape=example_input.shape,
                scale=1.0 / 255.0,
                color_layout=ct.colorlayout.RGB,
            )
        ],
        outputs=[
            ct.ImageType(
                name="output",
                color_layout=ct.colorlayout.RGB,
            )
        ],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.macOS14,
    )

    mlmodel.short_description = f"{weights_path.stem} ({arch_name}, {scale}x) for Minimalist Viewer"
    output_path.parent.mkdir(parents=True, exist_ok=True)
    mlmodel.save(str(output_path))
    print(f"Saved Core ML package: {output_path}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Convert OpenModelDB SR models to Core ML (.mlpackage)")
    parser.add_argument("weights", nargs="?", help="Path to local .pth or .safetensors model")
    parser.add_argument("--preset", choices=sorted(PRESETS.keys()), help="Download & convert a built-in preset")
    parser.add_argument("--tile-size", type=int, default=512, help="Square tile input size (default: 512)")
    parser.add_argument("--out", type=str, help="Output .mlpackage path")
    args = parser.parse_args()

    if not args.weights and not args.preset:
        parser.error("Provide either a local weights path or --preset (e.g. --preset 2x-nomos-span)")

    if args.preset:
        cache_dir = pathlib.Path("/tmp/mv-model-convert")
        weights_path = download_preset(args.preset, cache_dir)
        default_name = f"{PRESETS[args.preset]['name']}.mlpackage"
        tile_size = args.tile_size or PRESETS[args.preset]["tile_size"]
    else:
        weights_path = pathlib.Path(args.weights).expanduser().resolve()
        if not weights_path.exists():
            print(f"Error: file not found: {weights_path}", file=sys.stderr)
            return 1
        default_name = f"{weights_path.stem}.mlpackage"
        tile_size = args.tile_size

    output_path = pathlib.Path(args.out).expanduser().resolve() if args.out else (pathlib.Path.cwd() / "build" / "models" / default_name)
    convert_to_coreml(weights_path, output_path, tile_size=tile_size)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
