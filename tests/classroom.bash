#!/usr/bin/env bash
# 不访问 Docker 或真实 crontab。隔离配置、调度和授权边界。
set -euo pipefail
cd -P -- "$(dirname -- "$0")/.."
source lib/runtime.sh
source lib/instance.sh
source lib/runtime-cron.sh
src=$PWD
work=$(mktemp -d "$PWD/.work-class.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
reject() { if "$@" 2>error; then echo "意外通过 $1" >&2; exit 1; fi; }
valid_group g01
for bad in g G01 g1234567 'g01/a' 'g0.1' '--'; do reject valid_group "$bad"; done
mkdir -p .state/instance conf
cp "$src/conf/crontab.template" conf/
old=$(instance_name)
[[ $old == logops_* ]]
write_state id 11111111111111111111111111111111
printf 'COMPOSE_PROJECT_NAME=%s\nINSTANCE_ID=%s\nWEB_PORT=8080\nAPP_PORT=8081\nAPP_UID=101\nAPP_GID=101\n' \
    "$old" "$(get_state id)" >vars
WEB_HOST=0.0.0.0
load_env vars
[[ $WEB_HOST == 127.0.0.1 ]]
write_state group g01
reject load_env vars
sed "s/$old/g01/" vars >.env
load_env
check_project_env g01
reject check_project_env g02
for bad in '' localhost 10.1.2.3 '0.0.0.0:9000' '::'; do
    printf 'WEB_HOST=%s\n' "$bad" >bad
    cat .env >>bad
    reject load_env bad
done
echo WEB_HOST=0.0.0.0 >>.env
load_env
mock_port=0.0.0.0:8080
restore_config() {
    trap - EXIT
    load_env && [[ $WEB_HOST == 0.0.0.0 && $COMPOSE_PROJECT_NAME == g01 ]] && echo restored >restored
}
rc=0
(trap restore_config EXIT; exit 1) || rc=$?
[[ $rc == 1 && $(<restored) == restored ]]
compose() { printf '%s\n' "$mock_port"; }
curl() { [[ $* == *'http://127.0.0.1:8080/healthz' ]] && echo 'web ok'; }
web_ready
mock_port=127.0.0.1:8080
reject web_ready
echo WEB_HOST=0.0.0.0 >>.env
reject load_env
echo 'PASS  旧配置、组名、地址与探活'
COMPOSE_PROJECT_NAME=g01
INSTANCE_ID=$(get_state id)
user_area() { echo home >>calls; USER_AREA=$PWD; }
crontab() { echo cron >>calls; return 1; }
reject plan_cron keep
write_state generation off
plan_cron keep
plan_cron remove
apply_cron
[[ ! -e calls ]]
reject plan_cron install
grep -Fq -- '--no-cron' error
write_state generation 22222222222222222222222222222222
reject plan_cron keep
reject plan_cron remove
grep -Fq '恢复定时任务权限' error
[[ $(get_state generation) == 22222222222222222222222222222222 ]]
[[ $(grep -c cron calls) == 3 ]]
echo 'PASS  未登记时不访问定时表，已登记时拒绝盲改'

# 同一账号可在不同目录预演，卸载一个项目必须保留另一个项目的整个块。
USER_AREA=/home/g01/.local/state/logops
other=/home/g01/work/prep
{
    echo '# BEGIN logops_bbbbbbbbbbbb'
    schedule "$other" 33333333333333333333333333333333 44444444444444444444444444444444
    echo '# END logops_bbbbbbbbbbbb'
} >other
cron_filter off <other | cmp - other
gen=$(get_state generation)
{ cron_block "$gen"; cat other; } | cron_filter "$gen" | cmp - other
reject cron_filter "$gen" <other >/dev/null
reject cron_filter off <<< '# BEGIN g01'
reject cron_filter off <<< "5 * * * * '$PWD/daily.sh' --due"
reject cron_filter off <<< "5 * * * * /tmp/check.sh --scheduled $INSTANCE_ID $gen"
echo 'PASS  同账号多项目调度互不误认，残缺标记与游离任务仍被拒绝'
