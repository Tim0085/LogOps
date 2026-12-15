#!/usr/bin/env bash
# 默认仅分析合成数据。--http 在独占的隔离实例上核对当前状态，不启停服务。
set -euo pipefail
cd -P -- "$(dirname -- "$0")/.."
export LC_ALL=C TZ=CST-8
umask 077
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { echo "FAIL  $*" >&2; exit 1; }
has() { grep -Fq -- "$1" "$2" || fail "缺少 $1"; }
absent() {
    local re=$1 rc=0
    shift
    grep -Eq -- "$re" "$@" || rc=$?
    [[ $rc == 1 ]] || fail '发现不应输出的信息或文件不可读'
}

id=0123456789abcdef0123456789abcdef
if (( $# )) && [[ $1 == --http ]]; then
    [[ $# == 3 && $2 =~ ^http://127\.0\.0\.1:[0-9]+$ && $3 =~ ^(healthy|502|504)$ ]] ||
        fail '用法：bash tests/trace.bash --http http://127.0.0.1:端口 healthy|502|504'
    base=$2
    access=data/logs/access-$(date +%F).log
    [[ -f $access ]] || fail '需使用已部署实例的当日日志'
    # 独占窗口内逐条核对最终响应与新增日志。使用合成的来访头和查询串。
    probe() {
        local path=$1 expected=$2 method=$3 before status rid
        shift 3
        before=$(wc -l < "$access")
        status=$(curl --noproxy '*' --max-time 12 -sS -D "$work/headers" -o /dev/null \
            -H "X-Request-Id: $id" -H 'Expect:' -w '%{http_code}' "$@" "$base$path?traceQueryMarker")
        [[ $status == "$expected" ]] || fail "$path HTTP $status"
        rid=$(awk -v expect="$method" '
            {sub(/\r$/, ""); key=tolower($1)}
            key=="x-request-id:" {r++; id=$2}
            key=="cache-control:" {c++; if ($2!="no-store") exit 1}
            key=="x-content-type-options:" {n++; if ($2!="nosniff") exit 1}
            END {if (c!=1 || n!=1 || r+0!=(expect!="-")) exit 1; print id}' "$work/headers") ||
            fail "$path 响应头数量或取值"
        sleep 0.1
        tail -n "+$((before+1))" "$access" > "$work/added"
        if [[ $method == - ]]; then
            [[ ! -s $work/added ]] || fail "$path 意外写入日志"
        else
            [[ $rid =~ ^[0-9a-f]{32}$ && $rid != "$id" ]] || fail "$path 入口编号"
            [[ $(wc -l < "$work/added") == 1 ]] || fail "$path 日志条数"
            has "\"$method $path HTTP/1.1\" $status " "$work/added"
            has "LogOpsTrace/1;id=$rid;c=" "$work/added"
            absent "traceQueryMarker|$id" "$work/added"
            ./analyze.sh --managed-trace --log "$work/added" --top 1 --out "$work/one" >/dev/null
            has '有效追踪 1 次' "$work/one/report.md"
            if [[ $status == 413 ]]; then has ';ct=-;ht=-"' "$work/added"; fi
            if [[ $status == 5* ]]; then
                has "$rid" "$work/one/report.md"
                awk -F'|' '$1=="" && $2=="1" && $5~/^5/ {print "阶段记录",$(NF-1)}' "$work/one/report.md"
            fi
        fi
        echo "PASS  $path $status"
    }
    if [[ $3 == healthy ]]; then
        probe /course/submit 200 POST -d 'test=ok'
        dd if=/dev/zero of="$work/large" bs=1024 count=9 status=none
        probe /course/submit 413 POST --data-binary "@$work/large"
        probe /course/server-error-demo 503 GET
        probe /gateway.html 404 -
        probe /course/style.css 200 -
        probe /course/type.css 200 -
        probe /course 302 -
        probe /healthz 200 -
        probe /demo/ 200 -
    else
        probe /course/submit "$3" POST -d 'test=ok'
    fi
    exit 0
fi
[[ $# == 0 ]] || fail '无参数执行离线回归'

log=$work/mixed.log
out=$work/managed
md=$out/report.md
csv=$out/summary.csv
html=$out/index.html
prefix='203.0.113.8 - - [28/Feb/2024:08:03:01 +0800]'
failure="$prefix \"POST /course/hiddenA?privateQuery HTTP/1.1\" 504 19"
trace="LogOpsTrace/1;id=$id;c=991234.3;rt=4.123;ct=0.000;ht=-"
cat > "$log" <<LOG
$failure "-" "$trace"
$failure "-" "-"
$prefix "GET /course/hiddenB HTTP/1.1" 502 2 "-" "LogOpsTrace/1;id=11111111111111111111111111111111;c=77.2;rt=0.040;ct=-, 0.003 : 0.001;ht=-, 0.004 : -"
$prefix "GET /course/index HTTP/1.1" 200 7 "-" "LogOpsTrace/1;id=22222222222222222222222222222222;c=77.3;rt=0.003;ct=0.000;ht=0.002"
$prefix "POST /course/submit HTTP/1.1" 413 8 "-" "LogOpsTrace/1;id=33333333333333333333333333333333;c=77.4;rt=0.000;ct=-;ht=-"
$failure "-" "LogOpsTrace/2;id=badMarker"
$failure "-" "$trace;ht=-"
$failure "-" "LogOpsTrace/1;id=badMarker;c=8.2;rt=0.003;ct=-;ht=-"
$prefix "-" 400 0
$prefix "GET /short" 408 0 "-" "Browser with spaces; \"LogOpsTrace/1;raw\""
$failure "https://example.org/" "$trace"
$failure "-" "LogOpsTrace/1;id=$id;c=77.5;rt=0.300;ct=;ht=-"
$failure "-" "LogOpsTrace/1;id=44444444444444444444444444444444;c=77.6;rt=2.001;ct=-;ht=-"
203.0.113.8 - - [28/Feb/2024:10:20:00 +0800] "GET /course/hiddenA HTTP/1.1" 504 0 "-" "LogOpsTrace/1;id=55555555555555555555555555555555;c=77.7;rt=0.030;ct=0.008;ht=0.001"
203.0.113.9 - - [29/Feb/2024:09:00:00 +0800] "GET /else HTTP/1.1" 200 3 "-" "$trace"
LOG
run() { ./analyze.sh --top 10 --date 2024-02-28 "$@" >/dev/null; }
run --log "$log" --out "$work/manual"
has '/course/hiddenA?privateQuery' "$work/manual/report.md"
has '/course/hiddenA?privateQuery' "$work/manual/index.html"
absent "$id|LogOpsTrace|991234\.3|有效追踪" "$work/manual"/{index.html,report.md,summary.csv}
LOGOPS_MANAGED_TRACE=1 run --log "$log" --out "$work/env"
for f in index.html report.md summary.csv; do cmp "$work/manual/$f" "$work/env/$f"; done
echo 'PASS  手工导入不信任 UA 或环境变量'

gzip -c "$log" > "$log.gz"
LOGOPS_VIEW=day run --managed-trace --log "$log.gz" --out "$out"
has '有效追踪 6 次，旧格式 4 次，元数据异常 4 次' "$md"
has '|1|2024-02-28|08:03:01|504|POST|/course/hiddenA|0123456789abcdef0123456789abcdef|991234.3|4.123|0.000|-|等待响应头阶段候选|' "$md"
has '|2|2024-02-28|08:03:01|504|POST|/course/hiddenA|-|-|-|-|-|旧格式|' "$md"
has '|-, 0.003 : 0.001|-, 0.004 : -|多次尝试|' "$md"
has '|0.030|0.008|0.001|阶段待核实|' "$md"
has '|2.001|-|-|连接阶段候选|' "$md"
has '|合计|6 / 14，0.000–4.123|3 / 14，0.000–0.008|2 / 14，0.001–0.002|' "$md"
has 'unknown_target,all,2,14' "$csv"
has 'url,/course/hiddenA,9,14' "$csv"
absent 'privateQuery|badMarker' "$md" "$csv"
[[ $(stat -c %a "$out") == 700 && $(stat -c %a "$md") == 600 && $(stat -c %a "$csv") == 600 ]] ||
    fail '私有文件权限'
for view in day today; do
    LOGOPS_VIEW=$view run --managed-trace --log "$log" --out "$out"
    absent "hiddenA|hiddenB|privateQuery|203\.0\.113\.8|$id|991234\.3|4\.123|badMarker|LogOpsTrace" "$html"
    absent "$id|991234\.3|4\.123|LogOpsTrace" "$csv"
    has '/course/submit' "$html"
    has '第 1 行起' "$html"
    has '其他路径02' "$html"
    [[ $(grep -oF '其他路径01' "$html" | wc -l) == 5 ]] || fail '跨 TOP、焦点和抽样的路径代号'
done
echo 'PASS  同日混写、时间筛选、计时分母、原行号和可见范围'

head -n 14 "$log" > "$work/day.log"
LOGOPS_EXPECT_DATE=2024-02-28 run --log "$work/day.log" --out "$work/baseline"
cmp "$csv" "$work/baseline/summary.csv"
sed -n '2p' "$log" > "$work/legacy.log"
run --managed-trace --log "$work/legacy.log" --out "$out"
has '暂无记录' "$md"
echo 'broken record' >> "$work/legacy.log"
if run --managed-trace --log "$work/legacy.log" --out "$out" 2>"$work/err"; then fail '坏行未拒绝'; fi
has '暂无记录' "$md"
run --managed-trace --keep-valid --log "$work/legacy.log" --out "$out" 2>"$work/err"
has 'rejected_lines,all,1,2' "$csv"
echo 'PASS  基础 CSV 兼容、无有效读数、严格读取和人工复查'
