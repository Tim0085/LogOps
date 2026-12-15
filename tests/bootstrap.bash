#!/usr/bin/env bash
# 只使用临时文件与假定时表，不访问系统 crontab 或 Docker。
set -euo pipefail
src=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
cd "$src"
source lib/runtime.sh
source lib/instance.sh
INSTANCE_ID=11111111111111111111111111111111
export INSTANCE_ID
source lib/runtime-cron.sh
work=$(mktemp -d "$src/.work-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir -p conf tmp .state/instance
write_state generation off
temp=$PWD/tmp
COMPOSE_PROJECT_NAME=logops_test
crontab() {
    if [[ $1 == -l ]]; then cat schedule; else cp "$1" schedule; fi
}
user_area() { USER_AREA=$temp; export USER_AREA; }
echo '0 1 * * * other' > schedule
try_template() {
    local item=$1 expected=$2 actual=0
    if ! plan_cron install 2>result; then actual=1; fi
    printf '%s expected=%s actual=%s\n' "$item" "$expected" "$actual"
    [[ $expected == "$actual" ]] || failures=$((failures+1))
}
failures=0
cp "$src/conf/crontab.template" conf/
try_template valid 0
: > conf/crontab.template
try_template empty 1
head -1 "$src/conf/crontab.template" >conf/crontab.template
try_template single 1
cat "$src/conf/crontab.template" "$src/conf/crontab.template" >conf/crontab.template
try_template duplicate 1
sed '1s/^5 /6 /' "$src/conf/crontab.template" >conf/crontab.template
try_template frequency 1
sed 's/@ROOT@/@OTHER@/g' "$src/conf/crontab.template" >conf/crontab.template
try_template placeholder 1
sed '1s/daily.sh/check.sh/g' "$src/conf/crontab.template" >conf/crontab.template
try_template command 1
[[ $(<schedule) == '0 1 * * * other' ]]
mkdir -p app/lib
cp "$src/daily.sh" app/
cp "$src"/lib/*.sh app/lib/
for opt in --help -h --due --preview;do
    rc=0
    bash app/daily.sh --compare "$opt" >result 2>&1 || rc=$?
    echo "compare $opt expected=2 actual=$rc"
    if [[ $rc != 2 || -e app/out ]] || ! grep -q '用法' result;then failures=$((failures+1));fi
done
[[ $failures == 0 ]]
echo 'PASS schedule syntax and missing compare directory'
