# shellcheck shell=bash
# 公共函数。调用方先切换到项目根目录，再加载本文件。
log() { printf '[%s] %s\n' "$(date +%T)" "$*"; }
fail() { log "错误：$*" >&2; return 1; }
need() { command -v "$1" >/dev/null || fail "缺少依赖 $1"; }

valid_group() { [[ $1 =~ ^g[0-9]{1,6}$ ]]; }

instance_name() {
    local hash group file=.state/instance/group
    if [[ -e $file || -L $file ]]; then
        [[ -f $file && ! -L $file && -O $file ]] ||
            { fail '组名登记文件异常或属主不符，请使用原账号在原目录操作'; return 1; }
        group=$(<"$file")
        valid_group "$group" || { fail '登记的组名异常'; return 1; }
        # 在失败部署的 EXIT 陷阱中，旧版 Bash 的无参数 return 会带回原退出码。
        printf '%s\n' "$group" || return 1
        return 0
    fi
    hash=$(printf '%s' "$PWD" | sha256sum) || return 1
    printf 'logops_%s\n' "${hash:0:12}"
}

check_project_env() {
    [[ -z ${COMPOSE_PROJECT_NAME:-} || $COMPOSE_PROJECT_NAME == "$1" ]] ||
        fail "环境变量 COMPOSE_PROJECT_NAME 与实例 $1 冲突，请核对账号和目录"
}

# 只读允许的键，不执行 .env 中的任何命令，不导出密码。
load_env() {
    local file=${1:-.env} key value name
    [[ -f $file && ! -L $file ]] || { fail "找不到常规配置文件 $file，请先运行 ./init.sh"; return 1; }
    unset WEB_HOST WEB_PORT APP_PORT APP_UID APP_GID COMPOSE_PROJECT_NAME APP_PASSWORD LOGOPS_CONF INSTANCE_ID
    while IFS='=' read -r key value || [[ -n $key ]]; do
        value=${value%$'\r'}
        case "$key" in
            ''|'#'*) continue ;;
            APP_PASSWORD) continue ;;
            WEB_HOST|WEB_PORT|APP_PORT|APP_UID|APP_GID|COMPOSE_PROJECT_NAME|INSTANCE_ID)
                [[ ! -v $key ]] || { fail "$file 有重复配置项"; return 1; }
                printf -v "$key" '%s' "$value" ;;
            *) fail "$file 存在未知配置项"; return 1 ;;
        esac
    done < "$file"
    # 旧版 .env 和已发布槽位均未记录地址，只能按回环处理。
    WEB_HOST=${WEB_HOST-127.0.0.1}
    [[ $WEB_HOST == 127.0.0.1 || $WEB_HOST == 0.0.0.0 ]] ||
        { fail "$file 的 WEB_HOST 只允许 127.0.0.1 或 0.0.0.0"; return 1; }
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
    [[ ${INSTANCE_ID:-} =~ ^[a-f0-9]{32}$ && -f .state/instance/id && ! -L .state/instance/id &&
       $INSTANCE_ID == "$(<.state/instance/id)" ]] || { fail '实例号缺失或不符，请使用原目录和版本核查'; return 1; }
    export INSTANCE_ID
    export WEB_HOST WEB_PORT APP_PORT APP_UID APP_GID COMPOSE_PROJECT_NAME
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
    local d=$1 pub=out/public/days/$1 pri=out/reports/$1 file sum actual=''
    [[ ! -L $pub && ! -L $pri && ! -e $pri/.publishing && ! -L $pri/.publishing &&
       ! -e $pri/problem && ! -L $pri/problem && ! -L $pri/.published.sha256 &&
       -f out/ops/docker-$d.log && ! -L out/ops/docker-$d.log ]] || return 1
    for file in "$pri/report.md" "$pri/summary.csv" "$pub/summary.csv" "$pub/index.html" "$pri/status.tsv"; do
        [[ -f $file && ! -L $file && -s $file ]] || return 1
        # 保留旧版无摘要日报的读法。新版五份产物按固定顺序逐项校验。
        if [[ -f $pri/.published.sha256 ]]; then
            sum=$(sha256sum < "$file") || return 1
            actual+=${sum%% *}$'\n'
        fi
    done
    if [[ -e $pri/.published.sha256 ]]; then
        [[ -f $pri/.published.sha256 && ${actual%$'\n'} == "$(<"$pri/.published.sha256")" ]] || return 1
    fi
    cmp -s "$pub/summary.csv" "$pri/summary.csv" && [[ ! -e $pri/.publishing && ! -L $pri/.publishing ]]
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
    [[ $port == "$WEB_HOST:$WEB_PORT" ]] || return 1
    body=$(curl --noproxy '*' -fsS --max-time 4 "http://127.0.0.1:$WEB_PORT/healthz") || return 1
    [[ $body == 'web ok' ]]
}
