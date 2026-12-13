# shellcheck shell=bash
# 仅管理本项目的成对标记。crontab 读取错误不能视为空表。
read_cron() {
    if ! LC_ALL=C crontab -l > "$1" 2> "$1.err"; then
        if ! grep -q '^no crontab for ' "$1.err"; then
            cat "$1.err" >&2
            fail '读取 crontab 失败'; return 1
        fi
        : > "$1"
    fi
}

plan_cron() {
    local mode=$1 root
    : "${temp:?}"
    need crontab
    read_cron "$temp/before"
    awk -v name="$COMPOSE_PROJECT_NAME" '
        $0=="# BEGIN " name { if (inside) exit 1; inside=1; next }
        $0=="# END " name   { if (!inside) exit 1; inside=0; next }
        !inside { print }
        END { if (inside) exit 1 }
    ' "$temp/before" > "$temp/after" || { fail 'crontab 标记不完整'; return 1; }
    if [[ $mode == install ]]; then
        # 路径用单引号保护；cron 会单独解释百分号。
        [[ $PWD != *$'\n'* ]] || { fail 'cron 路径不能包含换行'; return 1; }
        root=$(printf '%s' "$PWD" | sed "s/'/'\\\\''/g; s/%/\\\\%/g")
        {
            echo "# BEGIN $COMPOSE_PROJECT_NAME"
            ROOT=$root awk -F '@ROOT@' '{print $1 ENVIRON["ROOT"] $2 ENVIRON["ROOT"] $3}' conf/crontab.template
            echo "# END $COMPOSE_PROJECT_NAME"
        } >> "$temp/after"
    fi
}

apply_cron() {
    read_cron "$temp/now"
    cmp -s "$temp/before" "$temp/now" || { fail '部署期间 crontab 已改变，请重试'; return 1; }
    crontab "$temp/after"
}

restore_cron() {
    read_cron "$temp/now" || return 1
    if cmp -s "$temp/before" "$temp/now"; then return 0; fi
    cmp -s "$temp/after" "$temp/now" || { fail 'crontab 后续已改变，保留现场'; return 1; }
    crontab "$temp/before"
}
