#!/usr/bin/env bash
# 只对 tests/seed.awk 的固定格式按列复算。默认不访问 Docker。
set -euo pipefail
cd -P -- "$(dirname -- "$0")/.."
export LC_ALL=C
umask 077

usage() { echo '用法：bash tests/skills.bash [--isolated-vm | --help]'; }
if [[ $# == 1 && $1 == --help ]]; then usage; exit 0; fi
if (( $# )) && [[ $# != 1 || $1 != --isolated-vm ]]; then usage >&2; exit 2; fi
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
log=$work/sample.log

# grep -c 没有匹配时打印 0 并返回 1。读取错误须传递给调用方。
count_5xx() {
    local n rc=0
    n=$(grep -cE '" 5[0-9]{2} ' -- "$1") || rc=$?
    case $rc in
        0|1) printf '%s\n' "$n" ;;
        *) return "$rc" ;;
    esac
}

awk -f tests/seed.awk > "$log"
./analyze.sh --log "$log" --top 10 --out "$work/report"
sed 's/\r$//' "$work/report/summary.csv" > "$work/actual"

total=$(wc -l < "$log")
ips=$(cut -d ' ' -f1 "$log" | sort | uniq | wc -l)
errors=$(count_5xx "$log")
[[ $total == 100000 && $ips == 537 && $errors == 600 ]] || {
    echo '固定样例的请求数、独立 IP 数或 5xx 数有误' >&2
    exit 1
}
{
    printf 'requests,all,%s,\nunique_ip,all,%s,\nerrors_5xx,all,%s,%s\n' "$total" "$ips" "$errors" "$total"
    cut -d ' ' -f9 "$log" | sort | uniq -c |
        awk -v n="$total" '{print "status," $2 "," $1 "," n}'
    awk -v n="$total" '
        {split($4, stamp, ":"); count[stamp[2]+0]++}
        END {for (i=0; i<24; i++) printf "hour_requests,%02d,%d,%d\n", i, count[i], n}
    ' "$log"
    # 次数降序，同数按路径升序。awk 读取完整排序流，避免提前关闭管道。
    grep -oE '/course/[a-z]+' "$log" | sort | uniq -c | sort -k1,1nr -k2,2 |
        awk -v n="$total" 'NR<=10 {print "url," $2 "," $1 "," n}'
} > "$work/expected"
grep -E '^(requests|unique_ip|errors_5xx|status|hour_requests|url),' "$work/actual" > "$work/selected"
diff -u "$work/expected" "$work/selected"
printf 'PASS  %s 次请求，%s 个独立 IP，%s 次 5xx，状态分布、逐小时请求与 TOP 10 一致\n' "$total" "$ips" "$errors"

grep -vE '" 5[0-9]{2} ' "$log" > "$work/no-error.log"
zero=$(count_5xx "$work/no-error.log")
[[ $zero == 0 ]] || { echo '无 5xx 时计数应为 0' >&2; exit 1; }
rc=0
count_5xx "$work/missing.log" > "$work/missing.out" 2> "$work/missing.err" || rc=$?
[[ $rc == 2 && ! -s $work/missing.out && -s $work/missing.err ]] ||
    { echo '读取错误应返回 2 并报告原因' >&2; exit 1; }
printf 'PASS  无匹配计数为 %s，文件不存在返回 %s\n' "$zero" "$rc"

(( $# )) || exit 0
# 仅在已部署的一次性隔离机执行。构建不指定标签，临时容器不挂载目录、不发布端口。
unset DOCKER_CONTEXT
export DOCKER_HOST=unix:///var/run/docker.sock
# shellcheck source=lib/runtime.sh
source lib/runtime.sh
load_env
configured="$WEB_PORT:$APP_PORT:$APP_UID:$APP_GID"
docker compose config --quiet
slot=$(active_slot)
[[ -n $slot ]] || fail '请先在隔离机执行 ./deploy.sh --no-cron'
use_slot "$slot"
[[ $configured == "$WEB_PORT:$APP_PORT:$APP_UID:$APP_GID" ]] || fail '当前实例与配置不一致'
web_ready || fail '回环入口或健康检查异常'
for role in web site; do
    id=$(compose ps -q "$role")
    [[ $id =~ ^[0-9a-f]{64}$ && $(docker ps -q --no-trunc --filter "id=$id") == "$id" ]] ||
        fail "$role 不在运行"
    [[ $(service_state "$role") == 'running healthy' ]] || fail "$role 未就绪"
    [[ $(docker exec "$id" whoami) == nginx && $(docker exec "$id" id -u) == "$APP_UID" ]] ||
        fail "$role 用户不符"
    docker logs --tail 1 "$id" >/dev/null 2>&1 || fail "$role 无法读取容器日志"
    echo "PASS  $role 运行健康，用户 nginx，UID $APP_UID，可读容器日志"
done
docker build --network=none --build-arg APP_PORT --build-arg APP_UID --build-arg APP_GID \
    --iidfile "$work/image" .
image=$(< "$work/image")
identity=$(docker run --rm --pull=never --network=none --entrypoint /bin/sh "$image" \
    -ec 'whoami; id -u; id -g; printenv APP_PORT')
expected=$(printf 'nginx\n%s\n%s\n%s' "$APP_UID" "$APP_GID" "$APP_PORT")
[[ $identity == "$expected" ]] || fail '原生镜像的身份或端口不符'
echo "PASS  原生构建，用户 nginx，UID $APP_UID，GID $APP_GID，端口 $WEB_PORT → $APP_PORT"
