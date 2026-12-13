#!/usr/bin/env bash
# 用法：bash tests/acceptance.bash /绝对路径/logops
# 只调用 analyze.sh。所有样本、输出和命令记录均保存在一次性目录中。
set -euo pipefail

usage() { echo "用法：bash tests/acceptance.bash /绝对路径/logops"; }
if [[ $# == 1 && $1 == --help ]]; then usage; exit 0; fi
if [[ $# != 1 || $1 != /* ]]; then usage >&2; exit 2; fi
analyzer=$1/analyze.sh
[[ -x $analyzer ]] || { echo "找不到可执行的 $analyzer" >&2; exit 1; }

mkdir -p "$1/out"
work=$(mktemp -d "$1/out/.acceptance.XXXXXXXX")
work=$(cd "$work" && pwd -P)
trap 'rm -rf -- "$work"' EXIT
export TMPDIR="$work"
cd "$work"
log="$work/site access.log"
out="$work/daily report"
csv="$out/summary.csv"
case_name=准备

fail() { echo "FAIL  $case_name  $*" >&2; exit 1; }
pass() { echo "PASS  $case_name"; }

# 只在确实预期失败时允许非零退出码。排除命令找不到、无法执行和信号终止。
run() {
    local expected=$1 rc=0
    shift
    "$analyzer" "$@" >run.log 2>&1 || rc=$?
    if [[ $expected == error ]]; then
        (( rc > 0 && rc < 126 )) || fail "$* 返回 $rc，应明确拒绝"
    elif [[ $rc != "$expected" ]]; then
        tail -n 2 run.log >&2
        fail "$* 返回 $rc，预期 $expected"
    fi
    if [[ $expected != 0 ]]; then
        grep -q '[^[:space:]]' run.log || fail "$* 失败但没有报错"
    fi
}
help_text() {
    run "$@"
    local flag
    for flag in --log --top --out; do
        grep -Fq -- "$flag" run.log || fail "用法缺少 $flag"
    done
}

# 手算预期依次为：总请求、IP、5xx、小时:请求:5xx、状态:次数、URL:次数、
# HH:MM:请求:5xx、短请求数、各小时焦点行。只写有访问的时段，其余补零。
# 焦点行从第九个参数开始，每行一个参数。样本 URL 不含空格或冒号。
check_report() {
    local file
    for file in report.md summary.csv index.html; do
        [[ -s "$out/$file" ]] || fail "$file 缺失或为空"
    done
    [[ $(tail -c 1 "$csv" | wc -l) -eq 1 ]] || fail 'CSV 末行缺少换行'
    LC_ALL=C awk -v BINMODE=1 -v total="$1" -v ips="$2" -v errors="$3" \
        -v hours="$4" -v statuses="$5" -v urls="$6" -v windows="$7" \
        -v short="$8" -v focus="$(printf '%s\n' "${@:9}")" '
    function bad(msg) { print "CSV " msg; failed=1; exit 1 }
    BEGIN {
        want["requests,all"] = total ","
        want["unique_ip,all"] = ips ","
        want["errors_5xx,all"] = errors "," total
        want["unknown_target,all"] = short "," total
        n = split(windows, list, " ")
        for (i=1; i<=n; i++) {
            split(list[i], a, ":")
            t = a[1] ":" a[2]
            win[t] = a[3]
            winerr[t] = a[4]
        }
        for (i=0; i<144; i++) {
            t = sprintf("%02d:%02d", int(i/6), (i%6)*10)
            want["window_requests," t] = (win[t]+0) "," total
            want["window_5xx," t] = (winerr[t]+0) "," (win[t]+0)
        }
        n = split(focus, list, "\n")
        for (i=1; i<=n; i++) {
            match(list[i], /,[0-9]+,[0-9]+$/)
            want[substr(list[i], 1, RSTART-1)] = substr(list[i], RSTART+1)
        }
        n = split(hours, list, " ")
        for (i=1; i<=n; i++) {
            split(list[i], a, ":")
            req[a[1]] = a[2]
            err[a[1]] = a[3]
        }
        for (i=0; i<24; i++) {
            h = sprintf("%02d", i)
            want["hour_requests," h] = (req[h]+0) "," total
            want["hour_5xx," h] = (err[h]+0) "," (req[h]+0)
        }
        n = split(statuses, list, " ")
        for (i=1; i<=n; i++) {
            split(list[i], a, ":")
            want["status," a[1]] = a[2] "," total
        }
        n = split(urls, list, " ")
        for (i=1; i<=n; i++) {
            split(list[i], a, ":")
            key = a[1]
            if (key ~ /,/) key = "\"" key "\""
            rank[i] = "url," key
            want[rank[i]] = a[2] "," total
        }
    }
    {
        if (!sub(/\r$/, "")) bad("line " NR ": expected CRLF")
        if (NR == 1) {
            if ($0 != "\357\273\277metric,key,count,base") bad("header/BOM")
            next
        }
        # 普通 key 可加双引号。含逗号的 key 必须保留包围引号。
        if ($0 ~ /^[^,]+,"[^,"]*",/) gsub(/"/, "")
        if (!match($0, /,[0-9]+,[0-9]*$/)) bad("line " NR ": " $0)
        id = substr($0, 1, RSTART-1)
        value = substr($0, RSTART+1)
        if (!(id in want)) bad("unexpected/duplicate " id)
        if (id ~ /^url,/ && id != rank[++pos]) bad("rank " pos ": " id " != " rank[pos])
        if (value != want[id]) bad(id ": " value " != " want[id])
        delete want[id]
    }
    END { if (!failed) for (id in want) bad("missing " id) }
    ' "$csv" >&2 || fail '指标或 CSV 格式不符'
}

case_name='1 帮助、缺参、非法 TOP 和非法日期'
: >"$log"
help_text 0 --help
help_text 2 --top 3 --out "$out"
help_text 2 --log "$log" --out "$out"
help_text 2 --log "$log" --top 3
for top in 0 -1 1.5 abc; do
    run error --log "$log" --top "$top" --out "$out"
done
run error --log "$log" --top 3 --out "$out" --date 2025-02-29
pass

case_name='2 混合日志、IPv6 原文去重、查询串和并列 TOP'
cat >"$log" <<'LOG'
192.0.2.1 - - [28/Feb/2024:00:00:00 +0800] "GET /z HTTP/1.1" 200 502 "-" "Browser 5.0"
2001:db8::1 - - [28/Feb/2024:00:10:10 +0800] "GET /a?p=2 HTTP/2.0" 499 0 "-" "-"
2001:0db8::1 - bob [28/Feb/2024:08:00:00 +0800] "POST /a?p=1 HTTP/1.1" 500 17 "-" "-"
192.0.2.1 - - [28/Feb/2024:08:01:00 +0800] "GET /z HTTP/1.1" 302 0 "https://example.org/" "-"
2001:db8::1 - - [28/Feb/2024:08:02:00 +0800] "GET /B HTTP/1.1" 502 1 "-" "-"
192.0.2.1 - - [28/Feb/2024:23:59:59 +0800] "GET /z HTTP/1.1" 599 1 "-" "-"
LOG
run 0 --log "$log" --top 3 --out "$out"
check_report 6 3 3 '00:2:0 08:3:2 23:1:1' '200:1 302:1 499:1 500:1 502:1 599:1' '/z:3 /B:1 /a?p=1:1' \
    '00:00:1:0 00:10:1:0 08:00:3:2 23:50:1:1' 0 \
    'focus_502,2024-02-28 08:00 /B,1,1' 'focus_599,2024-02-28 23:50 /z,1,1'

# 焦点先比较次数，再比较日期、十分钟窗口、URL 和状态码。
# 10:10 只计算 28 日 /Z 的五次请求。另一天或其他窗口的 /Z 不进分母。
cat >"$log" <<'LOG'
192.0.2.1 - - [29/Feb/2024:10:00:00 +0800] "GET /A HTTP/1.1" 500 0 "-" "-"
192.0.2.1 - - [29/Feb/2024:10:00:01 +0800] "GET /A HTTP/1.1" 500 0 "-" "-"
192.0.2.1 - - [29/Feb/2024:10:10:00 +0800] "GET /Z HTTP/1.1" 200 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:00:00 +0800] "GET /a HTTP/1.1" 500 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:10:00 +0800] "GET /Z HTTP/1.1" 503 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:10:01 +0800] "GET /Z HTTP/1.1" 503 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:10:02 +0800] "GET /Z HTTP/1.1" 502 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:10:03 +0800] "GET /Z HTTP/1.1" 502 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:19:59 +0800] "GET /Z HTTP/1.1" 200 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:20:00 +0800] "GET /A HTTP/1.1" 500 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:20:01 +0800] "GET /A HTTP/1.1" 500 0 "-" "-"
192.0.2.1 - - [28/Feb/2024:10:20:02 +0800] "GET /Z HTTP/1.1" 200 0 "-" "-"
LOG
run 0 --log "$log" --top 3 --out "$out"
check_report 12 1 9 '10:12:9' '200:3 500:5 502:2 503:2' '/Z:7 /A:4 /a:1' \
    '10:00:3:3 10:10:6:4 10:20:3:2' 0 'focus_502,2024-02-28 10:10 /Z,2,5'
pass

case_name='3 空文件重跑不保留上一份报表的统计'
: >"$log"
run 0 --log "$log" --top 3 --out "$out"
check_report 0 0 0 '' '' '' '' 0
pass

case_name='4 短请求与末行无换行'
printf '%s' '192.0.2.2 - - [01/Mar/2024:07:15:00 +0800] "-" 400 0 "-" "-"' >"$log"
run 0 --log "$log" --top 10 --out "$out"
check_report 1 1 0 '07:1:0' '400:1' '' '07:10:1:0' 1
pass

case_name='5 gzip 跨日、闰日、无匹配日期'
gzip -c >"$log.gz" <<'LOG'
192.0.2.1 - - [28/Feb/2024:23:59:59 +0800] "GET /prev HTTP/1.1" 500 1 "-" "-"
192.0.2.2 - - [29/Feb/2024:00:00:00 +0800] "GET /today HTTP/1.1" 204 0 "-" "-"
192.0.2.2 - - [29/Feb/2024:23:59:59 +0800] "GET /today HTTP/1.1" 204 0 "-" "-"
192.0.2.3 - - [01/Mar/2024:00:00:00 +0800] "GET /next HTTP/1.1" 503 1 "-" "-"
LOG
run 0 --log "$log.gz" --top 5 --out "$out"
check_report 4 3 2 '00:2:1 23:2:1' '204:2 500:1 503:1' '/today:2 /next:1 /prev:1' \
    '00:00:2:1 23:50:2:1' 0 \
    'focus_503,2024-03-01 00:00 /next,1,1' 'focus_500,2024-02-28 23:50 /prev,1,1'
run 0 --date 2024-02-29 --log "$log.gz" --top 5 --out "$out"
check_report 2 1 0 '00:1:0 23:1:0' '204:2' '/today:2' '00:00:1:0 23:50:1:0' 0
run 0 --date 2024-03-02 --log "$log.gz" --top 5 --out "$out"
check_report 0 0 0 '' '' '' '' 0
pass

case_name='6 URL 中的逗号和 HTML 特殊字符'
echo '192.0.2.7 - - [02/Mar/2024:13:01:02 +0000] "GET /pair,a?x=1&amp;y=2 HTTP/1.1" 200 3 "-" "-"' >"$log"
run 0 --log "$log" --top 1 --out "$out"
check_report 1 1 0 '13:1:0' '200:1' '/pair,a?x=1&amp;y=2:1' '13:00:1:0' 0
if grep -Fq '/pair,a?x=1&amp;y=2' "$out/index.html"; then fail 'HTML 中 URL 的 & 未转义'; fi
pass

case_name='7 正常首行后混入坏行'
row=0
for line in \
    'broken record' \
    '192.0.2.8 - - [02/Mar/2024:24:00:00 +0000] "GET / HTTP/1.1" 200 1 "-" "-"' \
    '192.0.2.8 - - [02/Mar/2024:13:00:00 +0000] "GET / HTTP/1.1" 50X 1 "-" "-"' \
    '192.0.2.8 - - [02/Mar/2024:13:00:00 +0000] "GET / HTTP/1.1" 200 1 "-"'; do
    ((row+=1))
    { cat "$log"; printf '%s\n' "$line"; } >"$log.bad$row"
    run error --log "$log.bad$row" --top 1 --out "$out"
done
pass

case_name='8 损坏的压缩包与不存在的文件'
echo 'broken gzip' >"$log.gz"
run error --log "$log.gz" --top 1 --out "$out"
run error --log "$work/missing.log" --top 1 --out "$out"
pass

case_name='9 并列高峰、拒绝坏行后保留原报告、显式复查'
cp "$(dirname "$analyzer")/tests/mini.log" "$log"
run 0 --log "$log" --top 2 --out "$out"
grep -qF '08 时、10 时' "$out/report.md" || fail '报告未列全并列高峰'
sha256sum "$out"/{index.html,summary.csv,report.md} > "$work/state"
echo 'broken' >> "$log"
run error --log "$log" --top 2 --out "$out"
sha256sum -c --status "$work/state" || fail '失败替换了原报告'
run 0 --log "$log" --top 2 --out "$out" --keep-valid
grep -q '^rejected_lines,all,1,9' "$csv" || fail '未说明排除的行数'
grep -qF '仅供复查' "$out/index.html" || fail '复查缺少标记'
pass

case_name='10 手动报告独立打开，报告内的方括号与竖线按纯文本显示'
printf '%s\n' '192.0.2.4 - - [01/Mar/2024:00:00:00 +0800] "GET /[test]|2 HTTP/1.1" 200 7 "-" "-"' > "$log"
run 0 --log "$log" --top 2 --out "$out"
grep -qF '/&#91;test&#93;&#124;2' "$out/report.md" || fail 'Markdown 特殊字符'
if grep -qF "href='../" "$out/index.html"; then fail '引用了外部目录'; fi
pass

case_name='11 指定日期时仍检查整份日志，其他日期的短请求不混入统计'
cat > "$log" <<'LOG'
192.0.2.1 - - [28/Feb/2024:21:00:00 +0800] "-" 400 0 "-" "-"
192.0.2.1 - - [29/Feb/2024:00:10:00 +0800] "GET /a HTTP/1.1" 200 1 "-" "-"
192.0.2.2 - - [28/Feb/2024:21:05:00 +0800] "GET /b HTTP/1.1"
LOG
run 1 --log "$log" --date 2024-02-29 --top 2 --out "$out"
run 0 --log "$log" --date 2024-02-29 --keep-valid --top 2 --out "$out"
grep -qF '读入 3 行，日期外 1 行，格式异常 1 行。无请求目标 0 次' "$out/report.md" || fail '日期分类不符'
grep -q '^url,/a,1,1' "$csv" || fail '漏记目标日期'
pass

case_name='12 并列窗口保留各自分母，多个小时并列时先看错误最集中的一组'
cat > "$log" <<'LOG'
192.0.2.1 - - [28/Feb/2024:08:00:00 +0800] "GET /a HTTP/1.1" 500 1 "-" "-"
192.0.2.1 - - [28/Feb/2024:08:00:01 +0800] "GET /a HTTP/1.1" 200 1 "-" "-"
192.0.2.1 - - [28/Feb/2024:08:10:00 +0800] "GET /a HTTP/1.1" 500 1 "-" "-"
192.0.2.1 - - [28/Feb/2024:20:00:00 +0800] "GET /a HTTP/1.1" 500 1 "-" "-"
192.0.2.1 - - [28/Feb/2024:20:00:01 +0800] "GET /a HTTP/1.1" 500 1 "-" "-"
LOG
run 0 --log "$log" --top 2 --out "$out"
grep -qF "id='h20' checked" "$out/index.html" || fail '默认展开时段'
grep -qF '08 时、20 时，各 2 次' "$out/report.md" || fail '并列小时'
grep -q '^focus_500,2024-02-28 08:00 /a,1,2' "$csv" || fail '首段分母'
grep -qF '最高占比为 100.00%（1 / 1）' "$out/report.md" || fail '并列段占比'
pass
