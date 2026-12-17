#!/usr/bin/env bash
# 在项目根目录执行 bash tests/replay.bash
# 仅限首次部署当天的课堂专用实例。只准备模拟日志，日报仍由演示人手动生成。
set -euo pipefail
export LC_ALL=C TZ=CST-8
umask 077
stop() { printf '停止回放：%s\n' "$*" >&2; exit 1; }
[[ $# == 0 && $EUID != 0 ]] || stop '请使用部署时的普通用户，不加参数。'
[[ -f tests/mini.log && -f lib/instance.sh && -f lib/runtime.sh ]] || stop '请先进入 LogOps 仓库根目录。'
[[ $(git rev-parse --show-toplevel) == "$(pwd -P)" ]] || stop '请回到完整 Git 工作区根目录。'
git ls-files --error-unmatch tests/replay.bash tests/mini.log lib/runtime.sh lib/instance.sh daily.sh >/dev/null ||
    stop '请使用包含此工具的课堂版本。'
git diff --quiet HEAD -- || stop '仓库中的受控文件已改动。'
cd -P .
source lib/runtime.sh
source lib/instance.sh
lock_instance 5 existing || stop '请先完成部署，或等本次操作结束。'
read_identity
today=$(date +%F)
[[ $(get_state status) == active && -s .state/first-day && $(<.state/first-day) == "$today" ]] ||
    stop '仅用于今天首次部署且正在运行的课堂实例，不向旧实例补入样例。'
# 将北京时间前七个自然日各自的文件名和行内日期配对。昨天取 8 行，前天 7 行，依次减到 2 行。
declare -a days rows
for i in {1..7}; do
    d=$(date -d "$today $i days ago" +%F)
    stamp=$(date -d "$d" +%d/%b/%Y)
    days[i]=$d
    rows[i]=$(head -n "$((9-i))" tests/mini.log | sed "s|16/Nov/2026|$stamp|")
    f=data/logs/access-$d.log
    if [[ -e $f || -L $f ]]; then
        [[ -f $f && ! -L $f ]] && cmp -s "$f" <(printf '%s\n' "${rows[i]}") ||
            stop "$d 已有其他日志，保留原文件。"
    else
        for p in "out/reports/$d" "out/public/days/$d" "out/ops/docker-$d.log" "out/ops/coverage-$d.log"; do
            [[ ! -e $p && ! -L $p ]] || stop "$d 已有历史记录，保留原状。"
        done
    fi
done
[[ $(date +%F) == "$today" ]] || stop '已跨过北京时间零点，请重新核对日期。'
set -C
for i in {1..7}; do
    f=data/logs/access-${days[i]}.log
    if [[ -e $f || -L $f ]]; then
        [[ -f $f && ! -L $f ]] && cmp -s "$f" <(printf '%s\n' "${rows[i]}") || stop "$f 已变化。"
        action=沿用
    else
        printf '%s\n' "${rows[i]}" > "$f"
        action=新建
    fi
    printf '课堂样例  %s  %s  %s 行\n' "$action" "${days[i]}" "$((9-i))"
done
printf '已备好 7 天模拟日志，未改今天的实采日志。先手动生成昨天的日报：\n./daily.sh --date %s\n' "${days[1]}"
