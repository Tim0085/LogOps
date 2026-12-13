# shellcheck shell=bash
# 公共函数。调用方先切换到项目根目录，再加载本文件。
log() { printf '[%s] %s\n' "$(date +%T)" "$*"; }
fail() { log "错误：$*" >&2; return 1; }
need() { command -v "$1" >/dev/null || fail "缺少依赖 $1"; }

instance_name() {
    local hash
    hash=$(printf '%s' "$PWD" | sha256sum) || return 1
    printf 'logops_%s\n' "${hash:0:12}"
}

# 只读允许的键，不执行 .env 中的任何命令，不导出密码。
load_env() {
    local file=${1:-.env} key value name
    [[ -f $file && ! -L $file ]] || { fail "找不到常规配置文件 $file，请先运行 ./init.sh"; return 1; }
    unset WEB_PORT APP_PORT APP_UID APP_GID COMPOSE_PROJECT_NAME APP_PASSWORD LOGOPS_CONF
    while IFS='=' read -r key value || [[ -n $key ]]; do
        value=${value%$'\r'}
        case "$key" in
            ''|'#'*) continue ;;
            APP_PASSWORD) continue ;;
            WEB_PORT|APP_PORT|APP_UID|APP_GID|COMPOSE_PROJECT_NAME)
                [[ ! -v $key ]] || { fail "$file 有重复配置项"; return 1; }
                printf -v "$key" '%s' "$value" ;;
            *) fail "$file 存在未知配置项"; return 1 ;;
        esac
    done < "$file"
    for value in "${WEB_PORT:-}" "${APP_PORT:-}"; do
        if [[ ! $value =~ ^[1-9][0-9]{3,4}$ ]] || (( value < 1024 || value > 65535 )); then
            fail "$file 的端口须为 1024 到 65535 之间的十进制整数"; return 1
        fi
    done
    for value in "${APP_UID:-}" "${APP_GID:-}"; do
        if [[ ! $value =~ ^[1-9][0-9]{0,9}$ ]] || (( value > 2147483647 )); then
            fail "$file 的 APP_UID、APP_GID 必须是非零用户和组编号"; return 1
        fi
    done
    name=$(instance_name) || return 1
    [[ ${COMPOSE_PROJECT_NAME:-} == "$name" ]] || { fail "$file 实例名与项目目录不符"; return 1; }
    export WEB_PORT APP_PORT APP_UID APP_GID COMPOSE_PROJECT_NAME
}

prepare_log() {
    local file=data/logs/access-$1.log
    [[ $1 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && ! -L $file ]] || return 1
    [[ -f $file ]] || (set -C; : > "$file") || return 1
    if (( EUID == 0 )); then
        chown "$APP_UID:$APP_GID" "$file" || return 1
        chmod u+rw "$file" || return 1
    fi
    [[ -w $file ]] || fail "$file 不可写"
}

# 两个配置目录交替使用。巡检只看已经通过全部部署步骤的版本。
active_slot() {
    local target
    if [[ -L .state/runtime/current ]]; then
        target=$(readlink .state/runtime/current) || return 1
        case "$target" in
            ../../conf) return 0 ;;
            a/conf|b/conf) printf '%s\n' "${target%%/*}" ;;
            *) fail '当前配置链接不属于此项目'; return 1 ;;
        esac
    elif [[ -e .state/runtime/current ]]; then
        fail '当前配置记录损坏'; return 1
    fi
}

report_complete() {
    local d=$1 pub=out/public/days/$1 pri=out/reports/$1
    [[ -s $pub/index.html && -s $pub/summary.csv && -s $pri/report.md &&
       -s $pri/summary.csv && -s $pri/status.tsv && ! -e $pri/problem &&
       -f out/ops/docker-$d.log ]] && cmp -s "$pub/summary.csv" "$pri/summary.csv"
}

# 文件号、长度、修改时间和状态变更时间共同标识已封存的日文件。
version_of() { stat -c '%d:%i:%s:%y:%z' -- "$1"; }

source_matches() {
    local input=data/logs/access-$1.log info=out/reports/$1/status.tsv saved
    [[ -f $input && -r $input && ! -L $input && -s $info && ! -L $info ]] || return 1
    saved=$(awk -F '\t' -v d="$1" '
        NR==1 && NF==7 && $1=="day" && $2==d && $3~/^[0-9]+$/ &&
        $4~/^[0-9]+$/ && $5~/^[0-9]+$/ && length($7) {print $7; ok=1}
        END{exit !(NR==1 && ok)}' "$info") || return 1
    [[ $saved == "$(version_of "$input")" ]]
}

use_slot() {
    local slot=$1
    if [[ -n $slot ]]; then
        runtime_dir=.state/runtime/$slot
        load_env "$runtime_dir/vars" || return 1
        export LOGOPS_CONF="./$runtime_dir/conf"
        runtime_env=$runtime_dir/vars
    else
        runtime_dir=.
        runtime_env=.env
        load_env || return 1
    fi
}

compose() {
    docker compose --project-directory "$PWD" -p "$COMPOSE_PROJECT_NAME" \
        --env-file "$runtime_env" -f "$runtime_dir/compose.yml" "$@"
}

service_state() {
    local id
    id=$(compose ps --all --quiet "$1") || return 1
    [[ -n $id && $id != *$'\n'* ]] || return 1
    docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' "$id"
}

web_ready() {
    local port body
    port=$(compose port web "$APP_PORT") || return 1
    [[ $port == "127.0.0.1:$WEB_PORT" ]] || return 1
    body=$(curl --noproxy '*' -fsS --max-time 4 "http://127.0.0.1:$WEB_PORT/healthz") || return 1
    [[ $body == 'web ok' ]]
}
