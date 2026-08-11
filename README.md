# Linux PDF 批量压缩工具

这个工具面向扫描报纸、档案和图像型 PDF。它会从较高画质开始，逐档降低图片的 DPI 和 JPEG 质量，选择第一个小于目标体积的有效版本。PDF 中原有的矢量文字、目录、链接和页面尺寸会尽量保留，不会把整页统一截图。

默认目标是每个文件不超过 3,000,000 字节。默认转为灰度，适合黑白报纸和扫描档案；彩色资料可使用 `--color`。

## 安装依赖

Ubuntu / Debian：

```bash
sudo apt update
sudo apt install -y ghostscript poppler-utils
```

RHEL / Rocky Linux / AlmaLinux / CentOS Stream：

```bash
sudo dnf install -y ghostscript poppler-utils
```

`ghostscript` 是运行必需项；`poppler-utils` 只用于人工抽查渲染效果。

## 安装工具

```bash
chmod +x pdf-compress.sh
sudo install -m 0755 pdf-compress.sh /usr/local/bin/pdf-compress
```

## 使用方法

递归压缩整个目录，并保持子目录结构：

```bash
pdf-compress ./data ./compressed
```

压缩单个文件：

```bash
pdf-compress one.pdf ./compressed
```

明确指定 3 MB、灰度模式和最低 180 dpi：

```bash
pdf-compress --target-mb 3 --gray --min-dpi 180 ./data ./compressed
```

保留彩色：

```bash
pdf-compress --color ./data ./compressed-color
```

无法达到目标时仍保留体积最小的版本：

```bash
pdf-compress --best-effort ./data ./compressed
```

重新处理已经存在的输出文件：

```bash
pdf-compress --force ./data ./compressed
```

## 工作原理

工具对每个超过目标大小的 PDF 依次尝试多组参数：

- 400 dpi 到 180 dpi，优先选择较高分辨率；
- 双三次缩放，避免小字出现明显锯齿；
- JPEG 质量随 DPI 逐档调整；
- 灰度模式把扫描件中的无效 RGB 色彩转为单通道；
- 关闭 JPEG 原样透传，确保超大的原始扫描图会被重新编码；
- 每个候选文件都通过 Ghostscript 再解析一次，排除损坏输出；
- 第一个低于目标体积的候选版本会成为最终文件。

这种方法尤其适合“一页一张超大扫描图”的历史报纸。对主要由矢量图、嵌入字体或附件组成的 PDF，体积下降可能有限。

## 输出与退出码

输出目录会生成 `compression-report.tsv`，记录源文件、输出文件、压缩前后字节数、实际采用的 DPI/质量和状态。

- 退出码 `0`：全部处理完成，或只有跳过项；
- 退出码 `1`：至少一个 PDF 无法处理或无法在最低 DPI 下达到目标；
- 退出码 `2`：命令参数或运行环境错误。

默认不会覆盖已有输出；使用 `--force` 才会覆盖。源文件始终保留不变。

## 清晰度抽查

批量任务完成后，建议从每批文件中抽样，用 150 dpi 渲染第一页并放大检查最小字号：

```bash
mkdir -p review
pdftoppm -f 1 -singlefile -r 150 -png \
  ./compressed/example.pdf ./review/example
```

如小字不够清晰，可提高最低分辨率，例如 `--min-dpi 220`。代价是部分文件可能无法压到 3 MB。

## 注意事项

- 压缩会重写 PDF，数字签名将失效；已签名文件请勿直接处理。
- 灰度模式会丢失颜色信息，彩色图表请使用 `--color`。
- 极多页 PDF 的 3 MB 上限可能无法在可读画质下实现；工具默认会失败并不生成误导性的低清文件。
- 请勿把输出目录设置为输入目录本身，以免路径冲突。
