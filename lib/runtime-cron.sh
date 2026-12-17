# shellcheck shell=bash
# 仅当 crontab 明确表示尚无表时才按空表处理。
cron_read() {
    local data
    if data=$(LC_ALL=C crontab -l 2>&1); then
        # 保留行尾空行，前一次调用只用来判别无表和读取失败。
        LC_ALL=C crontab -l
    elif [[ $data == 'no crontab for '* && $data != *$'\n'* ]]; then
        return 0
    else
        fail '读取 crontab 失败'
    fi
}

schedule() {
    local path='PATH=/usr/local/bin:/usr/bin:/bin'
    printf '%s\n' "5 * * * * $path '$1/daily.sh' --due --scheduled $2 $3" \
        "2-57/5 * * * * $path '$1/check.sh' --scheduled $2 $3"
}
validate_schedule() {
    if [[ ! -f $1 || -L $1 ]] || ! schedule '@ROOT@' '@ID@' '@GEN@' | cmp -s - "$1"; then
        fail '定时模板须包含规定的日报与巡检任务，原定时表未修改'; return 1
    fi
}
cron_block() {
    local root
    if [[ $1 == off ]]; then return 0; fi
    [[ $1 =~ ^[a-f0-9]{32}$ && $INSTANCE_ID =~ ^[a-f0-9]{32}$ ]] || return 1
    [[ $PWD != *$'\n'* && $PWD != *$'\r'* && $PWD != *\\* ]] || return 1
    root=$(printf '%s' "$PWD" | sed "s/'/'\\\\''/g; s/%/\\\\%/g") || return 1
    printf '# BEGIN %s\n' "$COMPOSE_PROJECT_NAME"
    printf '# daily=%s/out/ops/daily.log check=%s/out/ops/check.log busy=%s/%s.busy\n' "$PWD" "$PWD" "$USER_AREA" "$INSTANCE_ID"
    schedule "$root" "$INSTANCE_ID" "$1"
    printf '# END %s\n' "$COMPOSE_PROJECT_NAME"
}

# 逐行核对原块，任何多余内容均阻止整表写入。其余任务按原顺序保留。
cron_filter() {
    local expected
    expected=$(cron_block "$1") || return 1
    local escaped
    escaped=$(printf '%s' "$PWD" | sed "s/'/'\\\\''/g; s/%/\\\\%/g") || return 1
    BLOCK=$expected ROOT=$escaped ID=${INSTANCE_ID:-} awk -v name="$COMPOSE_PROJECT_NAME" '
        BEGIN { n=split(ENVIRON["BLOCK"],lines,"\n") }
        $0=="# BEGIN " name { if (found++ || !n) exit 1; inside=1 }
        inside { if ($0 != lines[++pos]) exit 1; if (pos==n) inside=0; next }
        $1=="#" && ($2=="BEGIN" || $2=="END") && $3==name { exit 1 }
        /^[[:space:]]*#/ {print; next}
        # 任务行按实例路径和编号识别，同一账号的其他项目也含 /home/g01/。
        index($0,ENVIRON["ROOT"] "/daily.sh") || index($0,ENVIRON["ROOT"] "/check.sh") ||
            (ENVIRON["ID"]!="" && index($0,ENVIRON["ID"]) && index($0,"--scheduled")) {exit 1}
        {print}
        END { if (inside || pos+0!=n) exit 1 }
    ' || { fail '定时表的实例标记、代号或任务内容异常，原表保留'; return 1; }
}
cron_unavailable() {
    if [[ $1 == off ]]; then
        fail '当前未登记调度，可用 ./deploy.sh --no-cron 手动演示'
    else
        fail '请先核实本实例的调度记录并恢复定时任务权限'
    fi
}
plan_cron() {
    local action=$1
    old_gen=$(get_state generation) || return 1
    if [[ -z $old_gen && ! -e ${state_dir:?} ]]; then old_gen=off; fi
    [[ $old_gen == off || $old_gen =~ ^[0-9a-f]{32}$ ]] ||
        { fail '定时任务代号缺失或异常，请核实实例记录'; return 1; }
    new_gen=$old_gen
    # 未登记过任务的手动实例不访问用户定时表。已有任务仍须核实原块。
    if [[ $action != install && $old_gen == off ]]; then return 0; fi
    need crontab || { cron_unavailable "$old_gen"; return 1; }
    user_area plan || { fail '无法确认当前用户的定时锁目录'; return 1; }
    if [[ $action == install ]]; then
        validate_schedule conf/crontab.template || return 1
        if [[ $old_gen == off ]]; then new_gen=$(nonce) || return 1; fi
    elif [[ $action == remove ]]; then
        new_gen=off
    fi
    if ! cron_read | cron_filter "$old_gen" >/dev/null; then
        cron_unavailable "$old_gen"
        return 1
    fi
    if [[ -n ${INSTANCE_ID:-} ]]; then cron_block "$new_gen" >/dev/null || return 1; fi
}
cron_lock() {
    local path
    user_area create || { fail '无法核实用户级定时锁目录'; return 1; }
    for path in "$USER_AREA/cron.lock" "$USER_AREA/$INSTANCE_ID.busy"; do
        if [[ ! -e $path ]]; then (umask 077; set -C; : >"$path") 2>/dev/null || [[ -f $path ]] || return 1; fi
        [[ -f $path && ! -L $path && -O $path && $(stat -c '%a:%h' "$path") == 600:1 ]] || return 1
    done
    exec 7<"$USER_AREA/cron.lock" || return 1
    flock -w 8 7 || { fail '用户级定时锁忙'; return 1; }
}
cron_commit() {
    local before=$1 after=$2
    : "${temp:?}"
    cron_read >"$temp/before" || return 1
    cron_filter "$before" <"$temp/before" >"$temp/after" || return 1
    if [[ $before == "$after" ]]; then return 0; fi
    cron_block "$after" >>"$temp/after" || return 1
    cron_filter "$after" <"$temp/after" >/dev/null || return 1
    if ! cron_read >"$temp/now" || ! cmp -s "$temp/before" "$temp/now"; then
        fail '提交期间定时表已改变'; return 1
    fi
    # shellcheck disable=SC2034  # finish 在中断窗口内按旧块或新块复核。
    cron_changed=1
    crontab "$temp/after" || return 1
    if ! cron_read >"$temp/applied" || ! cmp -s "$temp/applied" "$temp/after"; then
        fail '提交后定时表回读不一致'; return 1
    fi
}
apply_cron() {
    if [[ $old_gen == off && $new_gen == off ]]; then return 0; fi
    cron_lock || return 1
    cron_commit "$old_gen" "$new_gen" || return 1
    write_state generation "$new_gen"
}
restore_cron() {
    # 原锁由调用方保持至提交结束。失败时允许其他项目已变，只核对本块。
    [[ /proc/self/fd/7 -ef $USER_AREA/cron.lock ]] || return 1
    if ! cron_read | cron_filter "$old_gen" >/dev/null 2>&1; then
        cron_commit "$new_gen" "$old_gen" || return 1
    fi
    write_state generation "$old_gen"
}
