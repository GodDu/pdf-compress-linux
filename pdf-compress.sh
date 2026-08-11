#!/usr/bin/env bash
set -uo pipefail

# Batch PDF compressor for Linux. It keeps vector content as vector content and
# iteratively lowers image resolution/quality until the requested size is met.

TARGET_MB="3"
MIN_DPI=180
MAX_DPI=400
COLOR_MODE="gray"
FORCE=0
BEST_EFFORT=0
CURRENT_TMP_DIR=""

SUCCESS=0
COPIED=0
SKIPPED=0
FAILED=0
OVER_LIMIT=0

usage() {
    cat <<'EOF'
用法：
  pdf-compress.sh [选项] <输入PDF或目录> [输出目录]

选项：
  --target-mb N    单个文件的目标上限，默认 3（按 1 MB = 1,000,000 字节）
  --min-dpi N      最低图片分辨率，默认 180
  --max-dpi N      首次尝试的最高分辨率，默认 400
  --gray           转为灰度，默认；适合报纸、档案、黑白扫描件
  --color          保留彩色；通常文件会更大
  --force          覆盖输出目录中已经存在的文件
  --best-effort    无法达标时仍保存体积最小的候选文件
  -h, --help       显示帮助

示例：
  ./pdf-compress.sh ./data ./compressed
  ./pdf-compress.sh --target-mb 3 --gray ./data ./compressed
  ./pdf-compress.sh --color --min-dpi 200 one.pdf ./compressed
EOF
}

die() {
    echo "错误：$*" >&2
    exit 2
}

cleanup() {
    if [[ -n "$CURRENT_TMP_DIR" && -d "$CURRENT_TMP_DIR" ]]; then
        rm -rf -- "$CURRENT_TMP_DIR"
    fi
}
trap cleanup EXIT INT TERM

require_command() {
    command -v "$1" >/dev/null 2>&1 || die "缺少命令 '$1'。请先安装 Ghostscript 和 GNU coreutils。"
}

is_positive_number() {
    [[ "$1" =~ ^([0-9]+([.][0-9]*)?|[.][0-9]+)$ ]] &&
        awk -v value="$1" 'BEGIN { exit !(value > 0) }'
}

is_positive_integer() {
    [[ "$1" =~ ^[0-9]+$ ]] && ((10#$1 > 0))
}

format_mb() {
    awk -v bytes="$1" 'BEGIN { printf "%.2f MB", bytes / 1000000 }'
}

write_report() {
    local status="$1" source="$2" output="$3" before="$4" after="$5" profile="$6"
    source="${source//$'\t'/ }"
    output="${output//$'\t'/ }"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$status" "$before" "$after" "$profile" "$source" "$output" >> "$REPORT_FILE"
}

validate_pdf() {
    gs -q -dSAFER -dNOPAUSE -dBATCH -sDEVICE=nullpage "$1" >/dev/null 2>&1
}

compress_profile() {
    local source="$1" candidate="$2" dpi="$3" quality="$4"
    local mono_dpi=$((dpi * 2))
    ((mono_dpi > 600)) && mono_dpi=600

    local -a gs_args=(
        -q
        -dSAFER
        -dNOPAUSE
        -dBATCH
        -dQUIET
        -sDEVICE=pdfwrite
        -dCompatibilityLevel=1.4
        -dDetectDuplicateImages=true
        -dCompressFonts=true
        -dSubsetFonts=true
        -dPreserveAnnots=true
        -dAutoRotatePages=/None
        -dDownsampleColorImages=true
        -dColorImageDownsampleType=/Bicubic
        "-dColorImageResolution=$dpi"
        -dColorImageDownsampleThreshold=1.15
        -dDownsampleGrayImages=true
        -dGrayImageDownsampleType=/Bicubic
        "-dGrayImageResolution=$dpi"
        -dGrayImageDownsampleThreshold=1.15
        -dDownsampleMonoImages=true
        -dMonoImageDownsampleType=/Subsample
        "-dMonoImageResolution=$mono_dpi"
        -dMonoImageDownsampleThreshold=1.15
        -dAutoFilterColorImages=false
        -dColorImageFilter=/DCTEncode
        -dAutoFilterGrayImages=false
        -dGrayImageFilter=/DCTEncode
        -dPassThroughJPEGImages=false
        "-dJPEGQ=$quality"
    )

    if [[ "$COLOR_MODE" == "gray" ]]; then
        gs_args+=(
            -sColorConversionStrategy=Gray
            -dProcessColorModel=/DeviceGray
        )
    else
        gs_args+=(
            -sColorConversionStrategy=LeaveColorUnchanged
        )
    fi

    rm -f -- "$candidate"
    gs "${gs_args[@]}" -sOutputFile="$candidate" "$source" >/dev/null 2>&1
}

process_one() {
    local source="$1" relative="$2"
    local output="$OUTPUT_ABS/$relative"
    local output_dir
    output_dir="$(dirname -- "$output")"
    mkdir -p -- "$output_dir" || {
        echo "  失败：无法创建输出目录 $output_dir" >&2
        ((FAILED++))
        write_report "failed" "$source" "$output" "0" "0" "mkdir"
        return
    }

    local source_real output_real
    source_real="$(realpath -- "$source")"
    output_real="$(realpath -m -- "$output")"
    if [[ "$source_real" == "$output_real" ]]; then
        echo "  失败：输出文件不能覆盖源文件本身。" >&2
        ((FAILED++))
        write_report "failed" "$source" "$output" "0" "0" "same-path"
        return
    fi

    local source_size
    source_size="$(stat -c '%s' -- "$source")" || {
        echo "  失败：无法读取源文件大小。" >&2
        ((FAILED++))
        write_report "failed" "$source" "$output" "0" "0" "stat"
        return
    }

    echo
    echo "处理：$relative（$(format_mb "$source_size")）"

    if [[ -e "$output" && "$FORCE" -ne 1 ]]; then
        echo "  跳过：输出文件已存在。"
        ((SKIPPED++))
        write_report "skipped" "$source" "$output" "$source_size" "$(stat -c '%s' -- "$output" 2>/dev/null || echo 0)" "exists"
        return
    fi

    if ((source_size <= TARGET_BYTES)); then
        if cp -p -- "$source" "$output"; then
            echo "  已达标：原文件无需重压缩。"
            ((COPIED++))
            write_report "copied" "$source" "$output" "$source_size" "$source_size" "original"
        else
            echo "  失败：无法复制原文件。" >&2
            ((FAILED++))
            write_report "failed" "$source" "$output" "$source_size" "0" "copy"
        fi
        return
    fi

    CURRENT_TMP_DIR="$(mktemp -d --tmpdir="$output_dir" .pdf-compress.XXXXXX)" || {
        echo "  失败：无法创建临时目录。" >&2
        ((FAILED++))
        write_report "failed" "$source" "$output" "$source_size" "0" "mktemp"
        return
    }

    local candidate="$CURRENT_TMP_DIR/candidate.pdf"
    local best="$CURRENT_TMP_DIR/best.pdf"
    local best_size=0
    local best_profile=""
    local selected=0

    # From sharper/larger to smaller. The first valid candidate below the limit wins.
    local -a profiles=(
        "600:90" "500:88" "450:86" "400:84" "360:82" "330:80" "300:78" "280:74" "260:72"
        "240:76" "220:74" "200:72" "180:70" "160:68" "144:65"
    )

    local item dpi quality candidate_size profile
    for item in "${profiles[@]}"; do
        dpi="${item%%:*}"
        quality="${item##*:}"
        ((dpi > MAX_DPI || dpi < MIN_DPI)) && continue
        profile="${dpi}dpi/q${quality}/${COLOR_MODE}"
        printf '  尝试 %-20s' "$profile"

        if ! compress_profile "$source" "$candidate" "$dpi" "$quality"; then
            echo "失败"
            continue
        fi
        if [[ ! -s "$candidate" ]] || ! validate_pdf "$candidate"; then
            echo "无效输出"
            continue
        fi

        candidate_size="$(stat -c '%s' -- "$candidate")"
        echo "$(format_mb "$candidate_size")"

        if ((best_size == 0 || candidate_size < best_size)); then
            cp -f -- "$candidate" "$best"
            best_size="$candidate_size"
            best_profile="$profile"
        fi

        if ((candidate_size <= TARGET_BYTES)); then
            mv -f -- "$candidate" "$output"
            echo "  完成：$(format_mb "$source_size") -> $(format_mb "$candidate_size")，配置 $profile"
            ((SUCCESS++))
            write_report "ok" "$source" "$output" "$source_size" "$candidate_size" "$profile"
            selected=1
            break
        fi
    done

    if ((selected == 0)); then
        if ((best_size > 0 && BEST_EFFORT == 1)); then
            mv -f -- "$best" "$output"
            echo "  未达到目标；已保存最小候选：$(format_mb "$best_size")，配置 $best_profile" >&2
            ((OVER_LIMIT++))
            write_report "over-limit" "$source" "$output" "$source_size" "$best_size" "$best_profile"
        else
            echo "  失败：在最低 ${MIN_DPI} dpi 限制下仍无法压到 $(format_mb "$TARGET_BYTES")。" >&2
            ((FAILED++))
            write_report "failed" "$source" "$output" "$source_size" "$best_size" "target-not-met"
        fi
    fi

    rm -rf -- "$CURRENT_TMP_DIR"
    CURRENT_TMP_DIR=""
}

INPUT=""
OUTPUT=""
while (($# > 0)); do
    case "$1" in
        --target-mb)
            (($# >= 2)) || die "--target-mb 缺少参数"
            TARGET_MB="$2"
            shift 2
            ;;
        --min-dpi)
            (($# >= 2)) || die "--min-dpi 缺少参数"
            MIN_DPI="$2"
            shift 2
            ;;
        --max-dpi)
            (($# >= 2)) || die "--max-dpi 缺少参数"
            MAX_DPI="$2"
            shift 2
            ;;
        --gray)
            COLOR_MODE="gray"
            shift
            ;;
        --color)
            COLOR_MODE="color"
            shift
            ;;
        --force)
            FORCE=1
            shift
            ;;
        --best-effort)
            BEST_EFFORT=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            while (($# > 0)); do
                if [[ -z "$INPUT" ]]; then
                    INPUT="$1"
                elif [[ -z "$OUTPUT" ]]; then
                    OUTPUT="$1"
                else
                    die "位置参数过多：$1"
                fi
                shift
            done
            ;;
        -*)
            die "未知选项：$1"
            ;;
        *)
            if [[ -z "$INPUT" ]]; then
                INPUT="$1"
            elif [[ -z "$OUTPUT" ]]; then
                OUTPUT="$1"
            else
                die "位置参数过多：$1"
            fi
            shift
            ;;
    esac
done

[[ -n "$INPUT" ]] || {
    usage >&2
    exit 2
}
[[ -e "$INPUT" ]] || die "输入不存在：$INPUT"
is_positive_number "$TARGET_MB" || die "--target-mb 必须是正数"
is_positive_integer "$MIN_DPI" || die "--min-dpi 必须是正整数"
is_positive_integer "$MAX_DPI" || die "--max-dpi 必须是正整数"
((MIN_DPI <= MAX_DPI)) || die "--min-dpi 不能大于 --max-dpi"

require_command gs
require_command awk
require_command find
require_command realpath
require_command stat
require_command mktemp

TARGET_BYTES="$(awk -v mb="$TARGET_MB" 'BEGIN { printf "%.0f", mb * 1000000 }')"
INPUT_ABS="$(realpath -- "$INPUT")"
if [[ -z "$OUTPUT" ]]; then
    OUTPUT="$(dirname -- "$INPUT_ABS")/compressed"
fi
mkdir -p -- "$OUTPUT" || die "无法创建输出目录：$OUTPUT"
OUTPUT_ABS="$(realpath -- "$OUTPUT")"
REPORT_FILE="$OUTPUT_ABS/compression-report.tsv"
printf 'status\tbefore_bytes\tafter_bytes\tprofile\tsource\toutput\n' > "$REPORT_FILE"

echo "目标：每个 PDF <= $(format_mb "$TARGET_BYTES")"
echo "模式：$COLOR_MODE；DPI 范围：$MAX_DPI -> $MIN_DPI"
echo "输出：$OUTPUT_ABS"

if [[ -f "$INPUT_ABS" ]]; then
    [[ "${INPUT_ABS,,}" == *.pdf ]] || die "输入文件不是 PDF：$INPUT_ABS"
    process_one "$INPUT_ABS" "$(basename -- "$INPUT_ABS")"
else
    FOUND=0
    while IFS= read -r -d '' source; do
        FOUND=1
        relative="${source#"$INPUT_ABS"/}"
        process_one "$source" "$relative"
    done < <(
        find "$INPUT_ABS" \
            -type d -path "$OUTPUT_ABS" -prune -o \
            -type f -iname '*.pdf' -print0
    )
    ((FOUND == 1)) || echo "提示：输入目录中没有找到 PDF 文件。"
fi

echo
echo "处理结束：达标 $SUCCESS，原样复制 $COPIED，跳过 $SKIPPED，超限保留 $OVER_LIMIT，失败 $FAILED。"
echo "报告：$REPORT_FILE"

((FAILED == 0)) || exit 1
