#!/usr/bin/env bash
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
export TZ=CST-8 LC_ALL=C
# shellcheck source=lib/runtime.sh
source lib/runtime.sh
# shellcheck source=lib/publication.sh
source lib/publication.sh
usage() {
    echo '用法：./daily.sh [--due | --date YYYY-MM-DD | --preview | --bootstrap | --compare 样例目录 | --help]'
    echo '无参处理昨天。--due 补齐最近七天，--preview 更新今日快照。'
    echo '--bootstrap 初始化归档入口，--compare 为教学样例生成对照报告。'
}
invalid() { usage >&2; exit 2; }
mode=one
rebuild=0
today=$(date +%F); yesterday=$(date -d yesterday +%F)
from=$(date -d '7 days ago' +%F); selected=$yesterday
source lib/instance.sh
scheduled=0
if [[ $# == 4 && $1 == --due && $2 == --scheduled ]]; then
    scheduler_enter daily "$3" "$4"
    scheduled=1
    set -- --due
fi
case "${1-}" in
    --help) (( $#==1 )) || invalid; usage; exit 0 ;;
    --date)
        [[ $# == 2 && $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || invalid
        [[ $(date -d "$2" +%F 2>/dev/null) == "$2" && $2 < $today && ! $2 < $from ]] || invalid
        selected=$2; rebuild=1 ;;
    --preview|--bootstrap|--due) (( $#==1 )) || invalid; mode=${1#--} ;;
    --compare) [[ $# == 2 && -n $2 && $2 != -* ]] || invalid; mode=compare ;;
    '') (( $#==0 )) || invalid ;;
    *) invalid ;;
esac

if (( ! scheduled )); then
    lock_instance 15 existing || { fail '日报未执行，实例锁不可用或部署正忙'; exit 1; }
    read_identity
    case $(get_state status):$mode in
        active:*|deploying:bootstrap|deploying:compare|initial:compare) ;;
        *) fail '未启用实例，请核实部署状态' ;;
    esac
fi
today=$(date +%F); yesterday=$(date -d yesterday +%F)
from=$(date -d '7 days ago' +%F)
if (( rebuild )); then [[ $selected < $today && ! $selected < $from ]] || invalid
else selected=$yesterday; fi
umask 022
mkdir -p .state/runtime out/{reports,ops,public/{days,today,archive}}
chmod 700 .state .state/runtime out/reports out/ops
temp=$(mktemp -d .state/report.XXXXXXXX)
trap 'rm -rf -- "$temp"' EXIT
trap 'echo "日报任务异常，位置 $LINENO，原报告保留" >&2' ERR

# 教学对照只改同一小时之内 502 的分布。先检查两版的汇总条件确实一致。
if [[ $mode == compare ]]; then
    demo=$2
    [[ -f $demo/summary.csv && ! -L $demo ]] || { fail '请提供已经生成的教学样例目录'; exit 1; }
    spread=data/samples/access-spread.log
    LOGOPS_VIEW=spread ./analyze.sh --log "$spread" --top 10 --out "$temp/spread"
    for variant in "$demo" "$temp/spread"; do
        grep -E '^(requests|unique_ip|errors_5xx|hour_requests|hour_5xx|status|url),' "$variant/summary.csv" > "$temp/common"
        if [[ ! -f $temp/reference ]]; then cp "$temp/common" "$temp/reference"
        elif ! cmp -s "$temp/common" "$temp/reference"; then fail '教学样例与对照组的控制条件不同'; fi
    done
    mkdir -p "$demo/compare" "$demo/spread"
    awk -f lib/pair.awk data/samples/access.log "$spread" > "$temp/pair.tsv"
    awk -v view=compare -v theme=ui -f lib/view.awk "$temp/pair.tsv" > "$temp/compare.html"
    for f in index.html report.md summary.csv; do
        install -m 644 "$temp/spread/$f" "$demo/spread/$f"
    done
    install -m 644 "$temp/compare.html" "$demo/compare/index.html"
    log '对照条件一致，已生成十分钟分布比较'
    exit 0
fi

# 已发布的状态只记版本和统计量。私有缓存只有清单摘要与去重数，不写地址列表。
archive() {
    : > "$temp/list"
    local d f i src key old='' count='' total=0 errors=0 included=0 missing=0 newest=''
    local hhmm
    local -a files=()
    hhmm=$(date +%H%M)
    for ((i=1;i<=7;i++)); do
        d=$(date -d "$i days ago" +%F)
        f=out/reports/$d
        src=data/logs/access-$d.log
        [[ ! -L $f && ! -L $f/problem ]] || fail "归档状态路径异常 $d"
        if [[ -f $f/problem ]]; then
            printf 'gap\t%s\t%s\n' "$d" "$(<"$f/problem")" >> "$temp/list"
            ((missing+=1))
        elif [[ -d $f ]]; then
            if report_complete "$d" && source_matches "$d"; then
                cat "$f/status.tsv" >> "$temp/list"
                files+=("$src")
                if [[ -z $newest ]]; then newest=days/$d; fi
            else
                printf 'gap\t%s\t原文或归档有变动，需复核后重算\n' "$d" >> "$temp/list"
                ((missing+=1))
            fi
        elif [[ -n $first && ! $d < $first ]] && (( i>1 || 10#$hhmm>=20 )); then
            printf 'gap\t%s\t尚未生成日报，请检查定时任务并执行 ./daily.sh --due\n' "$d" >> "$temp/list"
            ((missing+=1))
        fi
    done
    included=${#files[@]}
    if (( included>=2 )); then
        key=$(sha256sum < "$temp/list")
        key=${key%% *}
        if [[ -s .state/week ]]; then read -r old count < .state/week || old=''; fi
        if [[ $old != "$key" || ! $count =~ ^[0-9]+$ ]]; then
            count=$(awk '{seen[$1]=1} END{for (k in seen) n++; print n+0}' "${files[@]}")
            for src in "${files[@]}"; do
                d=${src#data/logs/access-}; d=${d%.log}
                [[ $(version_of "$src") == "$(cut -f7 "out/reports/$d/status.tsv")" ]] ||
                    fail "跨日统计期间 $d 的原始日志发生变化"
            done
            printf '%s %s\n' "$key" "$count" > "$temp/week"
            mv -fT "$temp/week" .state/week
        fi
        read -r total errors < <(awk -F '\t' '$1=="day" {n+=$3;e+=$5} END{print n+0,e+0}' "$temp/list")
        printf 'week\t%s\t%s\t%s\t%s\t%s\n' "$included" "$total" "$count" "$errors" "$missing" >> "$temp/list"
    fi
    awk -v view=archive -v theme=ui -v current="$today" -f lib/view.awk "$temp/list" > "$temp/archive.html"
    mv -fT "$temp/archive.html" out/public/archive/index.html
    # 最近应出报的日期有缺口，首页先展示归档说明。latest 只指向经过核对的单日报。
    if awk -F '\t' 'NR==1 && $1=="gap"{gap=1} END{exit !gap}' "$temp/list"; then
        head -n 1 "$temp/list" | cut -f2 > "$temp/incomplete"
        mv -fT "$temp/incomplete" out/public/archive/incomplete
    else
        rm -f -- out/public/archive/incomplete
    fi
    # 入口取决于这七天中最新的完整日报，与补发的先后次序无关。
    if [[ -n $newest ]]; then
        if [[ $(readlink out/public/latest || :) != "$newest" ]]; then
            ln -s "$newest" "$temp/latest"
            mv -fT "$temp/latest" out/public/latest
        fi
    elif [[ -L out/public/latest ]]; then
        rm -- out/public/latest
    fi
}
first=''
if [[ -e .state/first-day || -L .state/first-day ]]; then
    if [[ -f .state/first-day && ! -L .state/first-day ]]; then first=$(<.state/first-day); fi
    if [[ ! $first =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ || $(date -d "$first" +%F 2>/dev/null) != "$first" || $first > $today ]]; then
        printf '首次采集日无效，请检查 .state/first-day。\n' >&2
        exit 1
    fi
fi
if [[ $mode != bootstrap ]]; then
    slot=$(active_slot)
    if [[ -z $slot || -z $first ]]; then
        printf '尚未完成首次部署，请先执行 ./deploy.sh，再生成日报或预览。\n' >&2
        exit 1
    fi
    use_slot "$slot"
    # 首次部署当天没有应出的昨日报。显式回放仍允许使用历史样本。
    if [[ $mode == one && $rebuild == 0 && $yesterday < $first ]]; then
        log '首日暂无应出日报'
        exit 0
    fi
fi
if [[ $mode == bootstrap || $mode == due || $mode == one ]]; then
    if [[ ! -s out/public/today/index.html || ! -s .state/preview-day || $(<.state/preview-day) != "$today" ]]; then
        awk -v view=waiting -v theme=ui -v current="$today" -f lib/view.awk /dev/null > "$temp/today.html"
        mv -fT "$temp/today.html" out/public/today/index.html
        printf '%s\n' "$today" > .state/preview-day
    fi
fi
if [[ $mode == bootstrap ]]; then archive; exit 0; fi

# 日志文件可能已建立但没有流量。独立检查每五分钟的巡检记录，才判断覆盖情况。
coverage() {
    local d=$1 f=out/ops/coverage-$1.log
    if [[ ! -s $f ]]; then printf '无巡检记录'; return; fi
    awk -v start="$(date -d "$d 00:00" +%s)" '
        BEGIN {last=start}
        { if ($1-last>610 || $2!="ok") gap=1; last=$1 }
        END {print (gap || start+86400-last>610 ? "部分时段未覆盖" : "巡检覆盖全天")}' "$f"
}
report_error() {
    local marker=out/reports/$1/problem
    if [[ -f $marker && $(<"$marker") == "$2" ]]; then
        printf '%s %s\n' "$1" "$2" >&2
        return
    fi
    printf '[%s] %s %s\n' "$(date '+%F %T %z')" "$1" "$2" | tee -a out/ops/alert.log >&2
    if (( trial )); then
        rmdir -- "$folder" "out/public/days/$1" 2>/dev/null || log "未完成回放，暂存资料留待复查 $1"
        return 0
    fi
    printf '%s\n' "$2" > "$marker"
}
if [[ $mode == preview ]]; then
    src=data/logs/access-$today.log
    [[ -f $src && ! -L $src && -r $src ]] || { fail '今日的课程日志不可读，请检查 web 采集'; exit 1; }
    cp -- "$src" "$temp/preview.log"
    # Nginx 每次追加一条完整记录，若恰好读到半行则留给下次预览。
    if [[ -s $temp/preview.log && $(tail -c 1 "$temp/preview.log" | wc -l) == 0 ]]; then
        sed -i '$d' "$temp/preview.log"
    fi
    LOGOPS_VIEW=today LOGOPS_EXPECT_DATE=$today LOGOPS_COVERAGE="截至 $(date +%H:%M)" \
        ./analyze.sh --managed-trace --date "$today" --log "$temp/preview.log" --top 10 --out "$temp/now"
    mv -fT "$temp/now/index.html" out/public/today/index.html
    printf '%s\n' "$today" > .state/preview-day
    log "今日预览已更新  http://127.0.0.1:$WEB_PORT/today/"
    exit 0
fi

publish() {
    local d=$1 input=data/logs/access-$1.log folder=out/reports/$1 public=out/public/days/$1
    local label start end version trial=0
    if [[ -L $folder || -L $public || -L $folder/problem || -L out/ops/docker-$d.log ]]; then
        printf '日报目录、异常记录或容器日志含链接，停止发布 %s\n' "$d" >&2
        rc=1
        return 0
    fi
    if (( rebuild )) && [[ $d < $first && ! -e $folder && ! -e $public ]]; then
        trial=1
        if [[ ! -f $input || -L $input || ! -r $input ]]; then
            printf '%s 回放源日志不存在或不可读\n' "$d" >&2
            rc=1
            return 0
        fi
    fi
    mkdir -p "$folder" "$public"
    chmod 700 "$folder"
    # 先恢复上一次被打断的替换，再用旧状态判断原文是否仍可自动复算。
    if ! publication "$folder" "$public"; then
        report_error "$d" '日报文件异常或发布未完成，请核对恢复记录'
        rc=1
        return 0
    fi
    # 已发布过的日期不能因日志被截短而自动覆盖。只有核对后的 --date 可以重算。
    if (( ! rebuild )) && [[ -e $folder/status.tsv || -e $folder/summary.csv || -e $folder/report.md ||
                             -e $public/index.html || -e $public/summary.csv || -e $folder/.published.sha256 ]]; then
        if ! source_matches "$d"; then
            report_error "$d" "原文或归档记录有变动，请核对后执行 ./daily.sh --date $d"
            rc=1
            return 0
        fi
        if report_complete "$d"; then return 0; fi
    fi
    if [[ ! -r $input || ! -f $input || -L $input ]]; then
        report_error "$d" '采集日志缺失或不可读'
        rc=1
        return 0
    fi
    version=$(version_of "$input")
    label=$(coverage "$d")
    if ! LOGOPS_VIEW=day LOGOPS_EXPECT_DATE=$d LOGOPS_COVERAGE="$label" \
        ./analyze.sh --managed-trace --log "$input" --date "$d" --top 10 --out "$temp/$d"; then
        report_error "$d" '分析失败，保留上一份报告'
        rc=1
        return 0
    fi
    # 历史容器重建后查不到原输出，不能用空结果覆盖首份归档。无输出时空文件有效。
    if [[ -n $slot && ! -f out/ops/docker-$d.log ]]; then
        start=$(date -d "$d 00:00" +%s)
        end=$((start+86400))
        if ! compose logs --no-color --since "$start" --until "$end" > "$temp/docker.log"; then
            report_error "$d" '容器日志导出失败'
            rc=1
            return 0
        fi
        mv -fT "$temp/docker.log" "out/ops/docker-$d.log"
    fi
    # 网页展示汇总，实采 CSV 另经 nginx 口令校验。逐行明细仅留在私有目录。
    if [[ $version != "$(version_of "$input")" ]]; then
        report_error "$d" '导出期间原文发生变化，保留上一份报告'
        rc=1
        return 0
    fi
    awk -F, -v date="$d" -v cov="$label" -v ver="$version" '
        $1=="requests"{n=$3} $1=="unique_ip"{ip=$3} $1=="errors_5xx"{e=$3}
        END {printf "day\t%s\t%d\t%d\t%d\t%s\t%s\n",date,n,ip,e,cov,ver}' "$temp/$d/summary.csv" > "$temp/$d/status.tsv"
    cp "$temp/$d/summary.csv" "$temp/$d/export.csv"
    chmod 600 "$temp/$d/export.csv"
    if (( EUID==0 )); then chown "$APP_UID:$APP_GID" "$temp/$d/export.csv"; fi
    if ! publication "$folder" "$public" "$temp/$d"; then
        report_error "$d" '日报发布失败，请检查磁盘空间、目录权限与发布记录'
        rc=1
        return 0
    fi
    rm -f -- "$folder/problem"
    log "已归档 $d，$label"
}

# 只回收本项目有成功标记的过期日，不跟随链接、不递归扫盘、不动样例。
prune_reports() {
    local f d latest raw saved
    for f in out/reports/????-??-??/.publishing; do
        if [[ -e $f || -L $f ]]; then
            printf '仍有日报发布未完成，停止轮转 %s\n' "$f" >&2
            return 1
        fi
    done
    latest=$(readlink out/public/latest || :)
    for f in out/reports/????-??-??; do
        d=${f##*/}
        [[ $d =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && $d < $from && $latest != "days/$d" ]] || continue
        [[ -d $f && ! -L $f && -s $f/status.tsv && ! -L $f/status.tsv && ! -e $f/problem && ! -L $f/problem ]] || continue
        [[ ! -L out/public/days/$d && $(cut -f 2 "$f/status.tsv") == "$d" ]] || continue
        report_complete "$d" || { log "保留 $d 未通过完整性检查的日报"; continue; }
        raw=data/logs/access-$d.log
        saved=$(cut -f7 "$f/status.tsv")
        if [[ -e $raw || -L $raw ]]; then
            if [[ ! -f $raw || -L $raw || -z $saved || $saved != "$(version_of "$raw")" ]]; then
                log "保留 $d 已改变的日志及报告"
                continue
            fi
        fi
        publication_sweep "$f" || return 1
        publication_sweep "out/public/days/$d" || return 1
        rm -f -- "$f/report.md" "$f/summary.csv" "$f/status.tsv" "$f/.published.sha256" "out/public/days/$d/index.html" "out/public/days/$d/summary.csv" \
            "data/logs/access-$d.log" "out/ops/coverage-$d.log" "out/ops/docker-$d.log"
        rmdir -- "$f" "out/public/days/$d" 2>/dev/null || log "保留 $d 的其他文件"
        log "已轮转 $d"
    done
}
rc=0
if [[ $mode == due ]]; then
    prepare_log "$today"
    prepare_log "$(date -d tomorrow +%F)"
    for ((j=7;j>=1;j--)); do
        selected=$(date -d "$j days ago" +%F)
        [[ $selected < $first ]] && continue
        if [[ $selected == "$yesterday" ]] && (( 10#$(date +%H%M) < 5 )); then continue; fi
        # 首次缺档恢复后，即使备份保留原时间戳，也可自动补报。
        publish "$selected"
    done
else
    publish "$selected"
fi
archive
if (( rc==0 )); then prune_reports; fi
exit "$rc"
