# The KStack Documentation Site Generator

This directory (`docs/site/`) builds the bilingual (English / 简体中文) **KStack** documentation website using the exact **KUI design system** and **Pandoc static generator pipeline** shared across `kboot`, `klang`, `kcl`, and `kact`.

## Build & Verify Locally

```bash
python3 docs/diagrams/generate_diagrams.py
python3 docs/site/build.py --out build/site --check
```

Requirements:
- Python 3.9+
- Pandoc 2.11+ on `PATH` (or `/opt/homebrew/bin/pandoc` on macOS)

The `--check` flag scans every generated HTML page and verifies that **every internal link, asset path, and `#fragment` anchor exists**, failing the build on any broken reference.

## Preview Locally

```bash
python3 -m http.server 8088 --directory build/site
# English landing:  http://127.0.0.1:8088/index.html
# Chinese landing:  http://127.0.0.1:8088/README.zh-CN.html
```
