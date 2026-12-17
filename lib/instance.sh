# shellcheck shell=bash
# 实例目录与根路径一起保留。启停状态独立于最后一次成功发布的配置。
state_dir=.state/instance
guard_paths() {
    local p
    for p in .state .state/runtime .state/instance .state/runtime/{a,b} \
             .state/runtime/{a,b}/conf data data/logs data/samples conf out \
             out/ops out/reports out/public out/public/{days,today,archive,demo}; do
        if [[ -L $p || ( -e $p && ! -d $p ) ]]; then fail "目录异常：$p"; return 1; fi
    done
    for p in .env .state/runtime/deploy.lock .state/first-day .state/instance/* .state/{week,preview-day} \
             out/ops/{*.log,stale.log} out/public/{archive,today}/index.html out/public/archive/incomplete \
             .state/runtime/{a,b}/{vars,compose.yml,conf/*.template,conf/export.htpasswd}; do
        if [[ -L $p || ( -e $p && ! -f $p ) ]]; then fail "状态路径异常：$p"; return 1; fi
    done
}
write_state() {
    local path=$state_dir/$1 tmpfile
    tmpfile=$(mktemp "$state_dir/.write.XXXXXXXX") || return 1
    printf '%s\n' "$2" >"$tmpfile" && mv -fT "$tmpfile" "$path"
}
get_state() {
    local f=$state_dir/$1
    if [[ -f $f && ! -L $f ]]; then cat -- "$f"; fi
}
nonce() { od -An -tx1 -N16 /dev/urandom | tr -d ' \n'; }
lock_instance() {
    local wait=$1 kind=$2 file=.state/runtime/deploy.lock
    guard_paths || return 1
    if [[ $kind == create ]]; then
        mkdir -p .state/runtime || return 1
        chmod 700 .state .state/runtime || return 1
        if [[ ! -f $file ]]; then (set -C; : >"$file") 2>/dev/null || [[ -f $file ]] || return 1; fi
    fi
    [[ -f $file && ! -L $file ]] || { fail '缺少实例锁，请核实项目目录和部署状态'; return 1; }
    if [[ ! /proc/self/fd/9 -ef $file ]]; then exec 9<"$file" || return 1; fi
    flock -w "$wait" 9 || return 1
    guard_paths || return 1
}
ensure_identity() {
    local key
    if [[ ! -f $state_dir/id ]]; then
        if [[ -e .env || -e .state/first-day || -L .state/runtime/current || -e $state_dir/status || -e $state_dir/group ]]; then
            fail '旧安装或身份文件缺失。请在原路径用原版本核查，或另选干净目录。'
            return 1
        fi
        (umask 077; mkdir -p "$state_dir") || return 1
        key=$(nonce) || return 1
        [[ $key =~ ^[0-9a-f]{32}$ ]] || return 1
        if [[ -n ${1:-} ]]; then
            valid_group "$1" && write_state group "$1" || return 1
        fi
        write_state path "$PWD" && write_state owner "$EUID" &&
            write_state status initial && write_state generation off && write_state id "$key" || return 1
    fi
    read_identity
}
read_identity() {
    guard_paths || return 1
    INSTANCE_ID=$(get_state id) || return 1
    if [[ ! $INSTANCE_ID =~ ^[0-9a-f]{32}$ || ! -O $state_dir || ! -O $state_dir/id ||
          $(get_state path) != "$PWD" || $(get_state owner) != "$EUID" ]]; then
        fail '实例身份、物理路径或用户不匹配，停止操作'; return 1
    fi
    COMPOSE_PROJECT_NAME=$(instance_name) || return 1
    export COMPOSE_PROJECT_NAME INSTANCE_ID
}
engine_identity() {
    local endpoint context
    if [[ -n ${DOCKER_HOST:-} && -z ${DOCKER_CONTEXT:-} ]]; then
        endpoint=$DOCKER_HOST
    else
        context=$(docker context show) || return 1
        endpoint=$(docker context inspect "$context" --format '{{.Endpoints.docker.Host}}') || return 1
    fi
    [[ $endpoint == unix:///* && -S ${endpoint#unix://} ]] || { fail '只允许本机 Docker Unix 套接字'; return 1; }
    ENGINE_ID=$(docker info --format '{{.ID}}') || return 1
    [[ -n $ENGINE_ID && $ENGINE_ID != '<no value>' ]] || return 1
    local prior
    prior=$(get_state engine) || return 1
    [[ -z $prior || $prior == "$ENGINE_ID" ]] || { fail 'Docker 引擎与部署记录不符'; return 1; }
}
user_area() {
    local record home dir name
    record=$(getent passwd "$EUID") || return 1
    IFS=: read -r _ _ _ _ _ home _ <<<"$record"
    [[ $home == /* && $home != / && -d $home && ! -L $home && -O $home ]] || return 1
    dir=$home
    for name in .local state logops; do
        dir=$dir/$name
        if [[ $1 == plan && ! -e $dir && ! -L $dir ]]; then
            [[ -w ${dir%/*} ]] || return 1
            USER_AREA=$home/.local/state/logops
            return 0
        fi
        if [[ $1 == create && ! -e $dir ]]; then (umask 077; mkdir -p "$dir") || return 1; fi
        [[ ! -L $dir && -d $dir && -O $dir ]] || return 1
    done
    [[ $(stat -c '%a' "$dir") == 700 ]] || return 1
    if [[ -e $dir/cron.lock || -L $dir/cron.lock ]]; then
        [[ ! -L $dir/cron.lock && -f $dir/cron.lock && -O $dir/cron.lock &&
           $(stat -c '%a:%h' "$dir/cron.lock") == 600:1 ]] || return 1
    fi
    USER_AREA=$dir
}
scheduler_error() {
    local key=$1 info=$2 diag
    if user_area read; then
        diag=$USER_AREA/$key.busy
        if [[ -f $diag && -O $diag && ! -L $diag && $(stat -c '%a:%h' "$diag") == 600:1 ]]; then
            if printf '%s %s\n' "$(date -Is)" "$info" >>"$diag"; then return 1; fi
        fi
    fi
    logger -t logops "$key $info" || echo "$info" >&2
    return 1
}
# 调度命令带实例号与代号，已排队的旧任务不能在停用后重新生成日志。
scheduler_enter() {
    local job=$1 key=$2 generation=$3 status
    [[ $key =~ ^[0-9a-f]{32}$ && $generation =~ ^[0-9a-f]{32}$ ]] || return 2
    if ! lock_instance 15 existing; then
        scheduler_error "$key" "$job $generation 采样或作业未执行，锁忙或状态异常"
        return 1
    fi
    if ! read_identity || ! status=$(get_state status); then
        scheduler_error "$key" "$job 身份或部署记录不可用"
        return 1
    fi
    case $status in
        stopped|stopping|purged|purging) exit 0 ;;
        active) ;;
        *) scheduler_error "$key" "$job 任务遇到未完成的部署状态"; return 1 ;;
    esac
    if [[ $INSTANCE_ID != "$key" || $(get_state generation) != "$generation" ]]; then
        if [[ -f out/ops/stale.log && ! -L out/ops/stale.log ]] &&
           ! grep -Fq " $job $key $generation " out/ops/stale.log; then
            printf '%s %s %s %s 旧定时任务已跳过\n' "$(date -Is)" "$job" "$key" "$generation" >>out/ops/stale.log
        fi
        exit 0
    fi
    if [[ ! -d out/ops || ! -w out/ops || -L out/ops/$job.log ]]; then
        scheduler_error "$key" "$job 日志目录不可用"
        return 1
    fi
    exec >>"out/ops/$job.log" 2>&1
}
