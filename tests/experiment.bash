#!/usr/bin/env bash
# 三类可重复实验。只用仓库内的合成输入，不读取真实日志，不需要服务器。
set -euo pipefail
cd -P -- "$(dirname -- "$0")/.."
export LC_ALL=C
if [[ ${1-} == --help ]]; then
    echo '用法：bash tests/experiment.bash  把对照结果与七次原始计时写入 out/study'
    exit
fi
(( $#==0 )) || { echo '用法：bash tests/experiment.bash' >&2; exit 2; }
mkdir -p out/study
tmp=$(mktemp -d out/study/.trial.XXXXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
export TMPDIR=$PWD/$tmp
for g in burst spread; do
    awk -v pattern="$g" -f tests/seed.awk > "$tmp/$g.log"
    ./analyze.sh --log "$tmp/$g.log" --top 10 --out "$tmp/$g"
    # 除状态码以外，比较每一行的其他字段。仅用于本实验的固定列日志。
    awk '{$9="X"; print}' "$tmp/$g.log" | sha256sum | cut -d' ' -f1 > "$tmp/$g.rows"
    grep -vE '^(window_|focus_)' "$tmp/$g/summary.csv" > "$tmp/$g.hour"
done
cmp "$tmp/burst.rows" "$tmp/spread.rows"
cmp "$tmp/burst.hour" "$tmp/spread.hour"
echo "同源字段摘要 $(cat "$tmp/burst.rows")"
echo "小时汇总摘要 $(sha256sum < "$tmp/burst.hour" | cut -d' ' -f1)"
# 独立于网页拼装代码，重新按时间列核算六组分母。
echo 'group,minute,submit,code502,rate_percent' > "$tmp/windows.csv"
for g in burst spread; do
    awk -v group="$g" '$7=="/course/submit" {
        split($4,stamp,":")
        if (stamp[2]!=20) next
        part=int(stamp[3]/10)
        all[part]++
        if ($9==502) bad[part]++
    }
    END {
        for(i=0;i<6;i++) {
            if (all[i]!=(i?600:3000) || bad[i]!=(group=="spread"?70:(i?0:420))) exit 1
            printf "%s,%d,%d,%d,%.4f\n",group,i*10,all[i],bad[i],100*bad[i]/all[i]
        }
    }' "$tmp/$g.log" >> "$tmp/windows.csv"
done
cat "$tmp/windows.csv"

# 同样计算总量、独立IP与5xx。先预热一次，七轮交替交换两种方法的先后。
pipes() {
    local total ip err
    total=$(wc -l < "$1")
    ip=$(awk '{print $1}' "$1" | sort -u | wc -l)
    err=$(awk '$9~/^5[0-9][0-9]$/{n++}END{print n+0}' "$1")
    printf '%d %d %d\n' "$total" "$ip" "$err"
}
once() {
    awk '{ip[$1]=1;if ($9~/^5[0-9][0-9]$/) n++}
         END{for(i in ip) k++;print NR,k+0,n+0}' "$1"
}
bench() {
    local method=$1 start elapsed result
    start=$(date +%s%N)
    result=$("$method" "$tmp/n.log")
    elapsed=$(( $(date +%s%N)-start ))
    [[ $result == "$reference" ]] || { echo '指标不一致' >&2; exit 1; }
    printf '%d,%d,%s,%d\n' "$size" "$i" "$method" "$elapsed" >> "$tmp/timing.csv"
}
echo 'lines,round,method,elapsed_ns' > "$tmp/timing.csv"
for size in 1000 10000 100000; do
    head -n "$size" "$tmp/burst.log" > "$tmp/n.log"
    reference=$(once "$tmp/n.log")
    [[ $(pipes "$tmp/n.log") == "$reference" ]]
    echo "前 $size 行 总量/IP/5xx = $reference"
    for i in 1 2 3 4 5 6 7; do
        if (( i%2 )); then bench pipes; bench once; else bench once; bench pipes; fi
    done
done
for f in windows.csv timing.csv;do mv -fT "$tmp/$f" "out/study/$f";done
echo '指标一致，结果已存入 out/study/'
