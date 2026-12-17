#!/usr/bin/env bash
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
export TZ=CST-8
# shellcheck source=lib/runtime.sh
source lib/runtime.sh

usage() {
    echo '用法：./init.sh [--external] [--group g01]    检查依赖，创建配置、日志目录与样例。'
    echo '首次初始化默认仅本机访问。--external 发布到全部 IPv4 接口，仅用于已授权的受限网络。'
    echo '组名为 g 加 1 至 6 位数字。已登记的组名和已生成的配置不会被参数覆盖。'
}
invalid() { usage >&2; exit 2; }
host=127.0.0.1 group=''
while (( $# )); do
    case $1 in
        --help) usage; exit 0 ;;
        --external) [[ $host == 127.0.0.1 ]] || invalid; host=0.0.0.0 ;;
        --group) [[ -z $group ]] && valid_group "${2:-}" || invalid; group=$2; shift ;;
        *) invalid ;;
    esac
    shift
done
trap 'log "初始化失败（第 $LINENO 行）" >&2' ERR
for tool in bash docker awk sed grep sha256sum od tr mktemp sort flock; do need "$tool"; done
docker compose version >/dev/null || { fail '缺少 docker compose'; exit 1; }

source lib/instance.sh
umask 077
lock_instance 0 create || { fail '实例锁忙或不可用'; exit 1; }
name=$(instance_name)
if [[ ! -f $state_dir/id ]]; then
    # 仅在明确启用课堂访问、登录名和目录名同为组号时自动采用组名。
    if [[ -z $group && $host == 0.0.0.0 ]]; then
        account=$(id -un)
        if valid_group "$account" && [[ ${PWD##*/} == "$account" ]]; then group=$account; fi
    fi
    if [[ -n $group ]]; then name=$group; fi
elif [[ -n $group && $group != "$name" ]]; then
    fail "本目录已登记为 $name，不能改名"
fi
check_project_env "$name"
ensure_identity "$group"
case $(get_state status) in initial|active|stopped|purged) ;; *) fail '部署状态异常，先核查 --plan' ;; esac
umask 022
mkdir -p data/{logs,samples} out/{ops,public,reports} conf .state/runtime
chmod 700 .state .state/runtime data/logs out/reports out/ops
if [[ ! -e .state/runtime/current && ! -L .state/runtime/current ]]; then
    ln -s ../../conf .state/runtime/current
fi
temp=$(mktemp -d .state/init.XXXXXXXX)
trap 'rm -rf -- "$temp"' EXIT
if [[ -f .env && ! -L .env ]]; then
    log '.env 已存在，跳过'
else
    [[ ! -e .env && ! -L .env ]] || { fail '.env 必须为普通文件'; exit 1; }
    uid=$(id -u)
    gid=$(id -g)
    if (( uid == 0 )); then uid=101; fi
    if (( gid == 0 )); then gid=101; fi
    secret=$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')
    [[ ${#secret} == 32 ]] || { fail '无法生成随机密码'; exit 1; }
    # 用 shell 内置 printf 写入，密码不会出现在外部程序的参数中。
    sed -e "s/^APP_UID=.*/APP_UID=$uid/" -e "s/^APP_GID=.*/APP_GID=$gid/" \
        -e "s/^WEB_HOST=.*/WEB_HOST=$host/" \
        -e "s/^COMPOSE_PROJECT_NAME=.*/COMPOSE_PROJECT_NAME=$name/" \
        -e '/^APP_PASSWORD=/d' .env.example > "$temp/env"
    printf 'INSTANCE_ID=%s\n' "$INSTANCE_ID" >> "$temp/env"
    printf 'APP_PASSWORD=%s\n' "$secret" >> "$temp/env"
    unset secret
    chmod 600 "$temp/env"
    mv -n "$temp/env" .env
    log '.env 已生成'
fi
load_env
if [[ $host == 0.0.0.0 && $WEB_HOST != "$host" ]]; then
    fail '已有 .env 仍为本机访问。确认授权后手动设置 WEB_HOST=0.0.0.0，再重新部署'
fi
if [[ $WEB_HOST == 0.0.0.0 ]]; then
    log "项目 $COMPOSE_PROJECT_NAME 将发布到所有 IPv4 接口的 $WEB_PORT 端口，请限制访问来源"
fi
slot=$(active_slot)
if [[ -n $slot ]]; then
    current_ids=$APP_UID:$APP_GID
    load_env ".state/runtime/$slot/vars"
    [[ $APP_UID:$APP_GID == "$current_ids" ]] || { fail '不能在运行中更换日志用户或组'; exit 1; }
fi
if (( EUID == 0 )); then
    chown "$APP_UID:$APP_GID" data/logs
    chmod u+rwx data/logs
elif (( EUID != APP_UID )); then
    fail '请使用初始化本项目的用户运行'
fi
prepare_log "$(date +%F)"
prepare_log "$(date -d tomorrow +%F)"
for pattern in burst spread; do
    sample=data/samples/access.log
    if [[ $pattern == spread ]]; then sample=data/samples/access-spread.log; fi
    if [[ -f $sample && ! -L $sample ]]; then continue; fi
    [[ ! -e $sample && ! -L $sample ]] || { fail "样例路径须为普通文件 $sample"; exit 1; }
    LC_ALL=C awk -v pattern="$pattern" -f tests/seed.awk > "$temp/sample"
    [[ -s $temp/sample ]] || { fail '样例日志为空'; exit 1; }
    mv -n "$temp/sample" "$sample"
    log "样例日志已生成 $sample"
done
log '初始化完成'
