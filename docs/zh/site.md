# KStack 文档站点构建指南

`docs/site/` 采用与 `kboot` / `klang` / `kcl` / `kact` 完全一致的 **KUI 视觉设计系统** 与 **Pandoc 静态站点构建管线**，自动生成中英双语（简体中文 / English）KStack 官网与技术文档站。

## 本地构建与链接校验

```bash
python3 docs/diagrams/generate_diagrams.py
python3 docs/site/build.py --out build/site --check
```

环境依赖：
- Python 3.9+
- Pandoc 2.11+（`PATH` 或 macOS `/opt/homebrew/bin/pandoc`）

`--check` 会扫描所有生成的 HTML 页面，强制校验**全部站内链接、静态资源路径、深浅色 SVG 及 `#anchor` 锚点零断链**。

## 本地预览

```bash
python3 -m http.server 8088 --directory build/site
# 中文官网首页: http://127.0.0.1:8088/README.zh-CN.html
# 英文官网首页: http://127.0.0.1:8088/index.html
```
