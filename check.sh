#!/usr/bin/env bash
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
export TZ=CST-8 LC_ALL=C
# shellcheck source=lib/runtime.sh
source lib/runtime.sh

usage() { echo '用法：./check.sh [--events | --help]    巡检磁盘、内存、容器健康和本机端口。'; }
source lib/instance.sh
source lib/observe.sh
events=0
umask 077
if [[ $# == 3 && $1 == --scheduled ]]; then
    scheduler_enter check "$2" "$3"
else
    if [[ $# == 1 && $1 == --help ]]; then usage; exit 0; fi
    if [[ $# == 1 && $1 == --events ]]; then events=1
    elif (( $# )); then usage >&2; exit 2; fi
    lock_instance 15 existing || { fail '本次采样未完成，实例锁忙或不可用'; exit 1; }
    read_identity
    [[ $(get_state status) == active ]] || fail '当前实例未启用'
fi

mkdir -p out/ops
chmod 700 out/ops
rc=0
alert() {
    rc=1
    printf '[%s] %s\n' "$(date '+%F %T %z')" "$*" | tee -a out/ops/alert.log >&2
}

# 统一用巡检开始时的北京时间，跨午夜的一次巡检只计入一天。
epoch=$(date +%s)
today=$(date -d "@$epoch" +%F)

# 给午夜后的日报任务留出 20 分钟。首日不追查安装前的空缺。
hhmm=$(date -d "@$epoch" +%H%M)
if [[ -f .state/first-day ]] && (( 10#$hhmm >= 20 )); then
    first=$(<.state/first-day)
    yesterday=$(date -d "@$((epoch - 86400))" +%F)
    if [[ ! $first =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ || $(date -d "$first" +%F 2>/dev/null) != "$first" || $first > $today ]]; then
        alert '首次部署日期格式错误'
    elif [[ $first < $today ]]; then
        if ! report_complete "$yesterday" || ! source_matches "$yesterday"; then
            alert "昨日日报不完整：$yesterday，请检查页面、明细、CSV 与运行日志"
        elif [[ -e out/public/archive/incomplete || $(readlink out/public/latest || :) != "days/$yesterday" ]]; then
            alert "首页未指向昨日日报 $yesterday，请执行 ./daily.sh --due"
        fi
    fi
elif [[ ! -s .state/first-day ]]; then
    alert '首次部署日期缺失，请检查 .state/first-day'
fi

# df 的整数百分比会向上取整。直接用已用块和可用块判断，等于阈值不告警。
if disk=$(df -P / "$PWD" | awk '
    NR > 1 {
        used=$3; total=$3+$4
        if ($3 !~ /^[0-9]+$/ || $4 !~ /^[0-9]+$/ || total<=0) exit 1
        if (100*used > 80*total && !seen[$1]++)
            printf "磁盘 %s %.4f%% > 80%%（%s/%.0f 块）\n",$1,100*used/total,used,total
    }
    END { if (NR < 2) exit 1 }
'); then
    if [[ -n $disk ]]; then alert "$disk"; fi
else
    alert '磁盘数据读取失败'
fi

if memory=$(free -b | awk '
    $1=="Mem:" && $2~/^[1-9][0-9]*$/ && $3~/^[0-9]+$/ {
        ok=1
        if (100*$3 > 90*$2) printf "内存 %.4f%% > 90%%（%s/%s 字节）",100*$3/$2,$3,$2
    }
    END { if (!ok) exit 1 }
'); then
    if [[ -n $memory ]]; then alert "$memory"; fi
else
    alert '内存数据读取失败'
fi

if ! engine_identity || ! slot=$(active_slot) || [[ -z $slot ]] || ! use_slot "$slot"; then
    alert '部署配置读取失败'
else
    for service in web site; do
        if ! state=$(service_state "$service"); then
            alert "$service 容器不存在或状态读取失败"
        elif [[ $state != 'running healthy' ]]; then
            alert "$service 状态异常：$state"
        fi
    done
    if ! observe; then
        record_event "$epoch" "$INSTANCE_ID $epoch 历史证据不完整" || log '历史事件记录失败' >&2
    fi
    if ! web_ready; then alert "端口 $WEB_PORT 映射或 /healthz 检查失败"; fi
fi
if (( rc == 0 )); then result=ok; else result=fail; fi
if ! printf '%s %s\n' "$epoch" "$result" >> "out/ops/coverage-$today.log"; then
    alert '无法保存巡检记录'
fi
if (( rc == 0 )); then log '巡检正常'; fi
exit "$rc"
