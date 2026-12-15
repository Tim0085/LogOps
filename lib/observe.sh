# shellcheck shell=bash
# 事件是历史证据，不能覆盖同一轮即时巡检的结论。
record_event() {
    local stamp=$1 message=$2 file day
    day=$(date -d "@$stamp" +%F) || return 1
    file=out/ops/events-$day.log
    [[ ! -L $file && ( ! -e $file || -f $file ) ]] || return 1
    if [[ -f $file ]] && grep -Fxq -- "$message" "$file"; then return 0; fi
    printf '%s\n' "$message" >>"$file"
}
snapshot() {
    : "${epoch:?}" "${state_dir:?}"
    local role=$1 id info marker start count last item before key old start0 count0 last0 prev when
    id=$(compose ps -aq "$role") || return 1
    [[ $id =~ ^[a-f0-9]{64}$ ]] || return 1
    info=$(docker inspect -f '{{index .Config.Labels "org.logops.uid"}} {{.State.StartedAt}} {{.RestartCount}}{{if .State.Health}}{{range .State.Health.Log}}{{if ne .ExitCode 0}} {{json .End}}{{end}}{{end}}{{end}}' "$id") || return 1
    read -r marker start count last <<<"$info"
    [[ $marker == "$INSTANCE_ID" && $count =~ ^[0-9]+$ ]] || return 1
    key=snapshot-$role
    before=$(get_state "$key") || return 1
    if [[ -n $before ]]; then
        read -r old start0 count0 last0 prev when <<<"$before"
        if [[ $id != "$old" ]]; then
            item=实例变动
            if [[ $revision != "$prev" ]] && grep -q "^container $role $id " "$state_dir/inventory"; then item=计划发布; fi
            record_event "$epoch" "$INSTANCE_ID $id $role $item $when..$epoch" || return 1
        elif [[ $start != "$start0" || $count != "$count0" ]]; then
            item=$(date -d "$start" +%s) || return 1
            record_event "$item" "$INSTANCE_ID $id $role 启动变化 $start $count0->$count" || return 1
        fi
    fi
    last=${last##* }
    last=${last//\"/}
    [[ -z $last || $last =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]] || return 1
    if [[ -n $last && $last != "${last0:-}" ]]; then
        item=$(date -d "$last" +%s) || return 1
        record_event "$item" "$INSTANCE_ID $id $role 健康检查曾失败 $last" || return 1
    fi
    write_state "$key" "$id $start $count ${last:--} $revision $epoch"
}
history() {
    local cursor since data nanos action id stamp
    cursor=$(get_state cursor) || return 1
    if [[ -z $cursor ]]; then cursor=$((epoch-300)); fi
    [[ $cursor =~ ^[0-9]{10}$ ]] || return 1
    if (( cursor>epoch || epoch-cursor>600 )); then
        record_event "$epoch" "$INSTANCE_ID $epoch 历史证据不完整，时间回退或窗口过长" || return 1
        cursor=$((epoch-300))
    fi
    since=$((cursor-3))
    data=$(timeout -k 1 4 docker events --since "$since" --until "$epoch" --filter type=container \
        --filter "label=org.logops.uid=$INSTANCE_ID" --format '{{.TimeNano}} {{.Action}} {{.Actor.ID}}') || return 1
    if [[ -n $data ]]; then
        while read -r nanos action id; do
            case $action in start|stop|die|pause|unpause|restart|oom) ;; *) continue ;; esac
            [[ $id =~ ^[a-f0-9]{64}$ && $nanos =~ ^[0-9]{19}$ ]] || return 1
            stamp=${nanos:0:10}
            record_event "$stamp" "$INSTANCE_ID $id engine $action $nanos" || return 1
        done <<<"$data"
    fi
    write_state cursor "$epoch"
}
observe() {
    : "${events:?}"
    local revision last file day horizon role
    revision=$(get_state revision) || return 1
    [[ $revision =~ ^[a-f0-9]{32}$ ]] || return 1
    last=$(get_state sample) || return 1
    if [[ $last =~ ^[0-9]{10}$ ]] && (( epoch-last>450 )); then
        record_event "$epoch" "$INSTANCE_ID 采样间隔偏长 $last..$epoch" || return 1
    fi
    write_state sample "$epoch" || return 1
    for role in web site; do snapshot "$role" || return 1; done
    if (( events )); then history || return 1; fi
    horizon=$(date -d '7 days ago' +%F) || return 1
    for file in out/ops/events-????-??-??.log; do
        day=${file#out/ops/events-}
        day=${day%.log}
        [[ -f $file && ! -L $file && $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && $day < $horizon ]] || continue
        [[ $(date -d "$day" +%F 2>/dev/null) == "$day" ]] || continue
        rm -- "$file" || return 1
    done
}
