#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
usage() {
    echo '用法：./analyze.sh --log 文件[.gz] --top 正整数 --out 目录 [--date YYYY-MM-DD] [--keep-valid] [--managed-trace]'
    echo '按日志本地日期筛选。默认分析整个文件，生成 Markdown、CSV 和离线看板。'
    echo '默认拒绝损坏日志。仅在人工复查时用 --keep-valid 排除畸形行并披露数量。'
    echo '仅对本站受管日志使用 --managed-trace。按路径统计，将追踪明细写入私有目录的 report.md。'
}
invalid() { usage >&2; exit 2; }
die() { echo "分析失败：$*" >&2; exit 1; }
logfile='' out='' top='' day='' salvage=0 managed=0
while (( $# )); do
    case "$1" in
        --help) [[ $# == 1 && -z $logfile$out$top$day && $salvage == 0 && $managed == 0 ]] || invalid; usage; exit 0 ;;
        --keep-valid) (( ! salvage )) || invalid; salvage=1; shift ;;
        --managed-trace) (( ! managed )) || invalid; managed=1; shift ;;
        --log|--top|--out|--date)
            (( $#>=2 )) && [[ -n $2 && $2 != --* ]] || invalid
            case "$1" in
                --log)  [[ -z $logfile ]] || invalid; logfile=$2 ;;
                --top)  [[ -z $top ]] || invalid; top=$2 ;;
                --out)  [[ -z $out ]] || invalid; out=$2 ;;
                --date) [[ -z $day ]] || invalid; day=$2 ;;
            esac
            shift 2 ;;
        *) invalid ;;
    esac
done
[[ -n $logfile && -n $out && $top =~ ^[1-9][0-9]*$ ]] || invalid
if [[ -n $day ]]; then
    [[ $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || invalid
    [[ $(date -d "$day" +%F 2>/dev/null) == "$day" ]] || invalid
fi
[[ -f $logfile && -r $logfile ]] || die "不可读取 $logfile"
src=$(realpath -- "$logfile")
while [[ $out != / && $out == */ ]]; do out=${out%/}; done
[[ ! -L $out ]] || die "输出目录不能是符号链接 $out"
if (( managed )); then
    case ${LOGOPS_VIEW:-manual} in demo|spread) invalid ;; esac
    umask 077
fi
dest=$(realpath -m -- "$out")
case "$dest/" in
    "$root"/out/public/*|"$root"/out/reports/*|"$root"/out/ops/*)
        die '手工报告请使用独立目录，不能写入受管目录' ;;
esac
mkdir -p -- "$out" || die "不能创建 $out"
dest=$(cd -P -- "$out" && pwd)
[[ -w $dest ]] || die "目录不可写 $out"
for f in summary.csv report.md index.html; do
    [[ ! -d $dest/$f && ! -L $dest/$f && ! $src -ef $dest/$f ]] || die "输出与输入或目录冲突 $f"
done
work=$(mktemp -d "$dest/.analyze.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "分析失败（第 $LINENO 行），请检查输入与输出目录" >&2' ERR
cd -- "$work"
# 指纹针对输入文件本身。通过前后元数据检查防止给变化中的文件贴错标签。
before=$(stat -c '%d:%i:%s:%y:%z' -- "$src")
hash=$(sha256sum < "$src")
hash=${hash%% *}
view=${LOGOPS_VIEW:-manual}
sample='' gz=0
if [[ $src == *.gz ]]; then gz=1; fi
case "$view" in
    demo) kind='合成样例 · 集中组'; sample=access ;;
    day) kind='每日归档' ;;
    today) kind='今日预览' ;;
    spread) kind='合成样例 · 分散组'; sample=access-spread ;;
    *) view=manual; kind='文件分析'
       if [[ $src -ef $root/data/samples/access.log ]]; then kind='合成样例 · 集中组'; sample=access
       elif [[ $src -ef $root/data/samples/access-spread.log ]]; then kind='合成样例 · 分散组'; sample=access-spread; fi ;;
esac
coverage=${LOGOPS_COVERAGE:-按文件统计}
: > errors.tsv
: > urls.tsv
collect=(awk -v wanted="$day" -v forceday="${LOGOPS_EXPECT_DATE:-}" -v salvage="$salvage" -v managed="$managed" -f "$root/lib/collect.awk")
if [[ $src == *.gz ]]; then
    gzip -dc -- "$src" | "${collect[@]}" > metrics.tsv || die '压缩流损坏或日志格式异常'
else
    "${collect[@]}" "$src" > metrics.tsv
fi
[[ $before == "$(stat -c '%d:%i:%s:%y:%z' -- "$src")" ]] || die '分析期间文件发生变化，请使用封存日志或今日预览'
# 消费完整排序结果，避免 head 提前关闭管道令 pipefail 误判。
sort -T "$work" -t $'\t' -k1,1nr -k2,2 urls.tsv |
    awk -F '\t' -v top="$top" 'NR<=top {print "url\t" $2 "\t" $1 "\t" total "\t" $3}' \
        total="$(awk -F '\t' '$1=="requests"{print $3}' metrics.tsv)" > top.tsv
cat top.tsv >> metrics.tsv
options=(-v "top=$top" -v "hash=$hash" -v "kind=$kind" -v "coverage=$coverage" -v "view=$view")
awk "${options[@]}" -v managed="$managed" -f "$root/lib/format.awk" metrics.tsv
awk "${options[@]}" -v theme="$root/ui" -v sample="$sample" -v gz="$gz" -f "$root/lib/view.awk" metrics.tsv > index.html
if (( managed )) && [[ $view == day || $view == today ]]; then chmod 644 index.html; fi
for f in summary.csv report.md index.html; do
    [[ -s $f ]] || die "生成 $f 失败"
done
# 一份报告独占一个目录，目录锁只覆盖发布步骤。
# shellcheck source=lib/publication.sh
source "$root/lib/publication.sh"
exec 8< "$dest"
flock -w 8 8 || die '已有进程正在发布该报告'
publication "$dest" '' "$work" || die "报告发布失败，请检查 $dest"
awk -F '\t' '$1=="requests"{n=$3} $1=="unique_ip"{ip=$3} $1=="errors_5xx"{e=$3}
    END {printf "请求 %d 次，独立 IP %d 个，5xx %d 次\n",n,ip,e}' metrics.tsv
printf '报告已生成  %s\n' "$dest"
