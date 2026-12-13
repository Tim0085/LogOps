#!/usr/bin/env bash
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
export TZ=CST-8
umask 022
# shellcheck source=lib/runtime.sh
source lib/runtime.sh
# shellcheck source=lib/runtime-cron.sh
source lib/runtime-cron.sh
# shellcheck source=lib/runtime-docker.sh
source lib/runtime-docker.sh

usage() {
    echo '用法：./deploy.sh [--no-cron | --remove-cron | --help]'
    echo '默认部署并安装本实例定时任务。--no-cron 保持定时表原样，--remove-cron 仅移除本实例任务。'
}
if (( $# > 1 )); then usage >&2; exit 2; fi
case ${1-} in
    --help) usage; exit 0 ;;
    --remove-cron) mode=remove ;;
    --no-cron) mode=skip ;;
    '') if (( $# )); then usage >&2; exit 2; fi; mode=install ;;
    *) usage >&2; exit 2 ;;
esac

need flock
mkdir -p .state/runtime
exec 9>.state/runtime/deploy.lock
flock -n 9 || { fail '另一次部署正在进行'; exit 1; }
temp=$(mktemp -d .state/runtime/deploy.XXXXXXXX)
stage=准备
building=0 started=0 published=0 cron_changed=0 first_day=0 portal=0
entry_files=(out/public/archive/index.html out/public/archive/incomplete out/public/today/index.html .state/preview-day)

# EXIT 统一收尾。只撤销本次已触及的资源，回滚成功仍以 1 退出。
finish() {
    local rc=$? broken=0
    trap - EXIT INT TERM HUP
    if (( rc )); then
        log "部署失败：$stage" >&2
        if [[ -L $temp/old-current ]]; then
            mv -fT "$temp/old-current" .state/runtime/current || broken=1
        fi
        if (( cron_changed )); then restore_cron || broken=1; fi
        if (( first_day )); then rm -f .state/first-day || broken=1; fi
        if (( portal )); then
            if [[ -L $temp/before-pages/latest ]]; then
                mv -fT "$temp/before-pages/latest" out/public/latest || broken=1
            elif [[ -L out/public/latest ]]; then
                rm -- out/public/latest || broken=1
            fi
            for file in "${entry_files[@]}"; do
                if [[ -f $temp/before-pages/$file ]]; then
                    mv -fT "$temp/before-pages/$file" "$file" || broken=1
                else
                    rm -f -- "$file" || broken=1
                fi
            done
        fi
        if (( published )) && [[ ! -d $temp/demo ]]; then mv out/public/demo "$temp/failed" || broken=1; fi
        if [[ -d $temp/old-demo ]]; then mv "$temp/old-demo" out/public/demo || broken=1; fi
        if (( building )); then restore_services || broken=1; fi
        if (( broken )); then
            log "恢复未完成，请保留并检查 $temp" >&2; exit 1
        fi
        if (( building )); then log '已撤销本次服务变更，保留数据卷和日志' >&2; fi
        rc=1
    fi
    rm -rf -- "$temp"
    exit "$rc"
}
trap finish EXIT
trap 'exit 1' INT TERM HUP

if [[ $mode == remove ]]; then
    stage=移除定时任务
    COMPOSE_PROJECT_NAME=$(instance_name)
    plan_cron remove
    if ! cmp -s "$temp/before" "$temp/after"; then apply_cron; fi
    log '本实例的定时任务已移除'
    exit 0
fi

stage=初始化
./init.sh
need curl
need ss
load_env
if [[ $mode == install ]]; then
    stage=定时任务预检
    if ! systemctl is-active --quiet cron 2>/dev/null && ! ps -C cron -o pid= >/dev/null; then
        fail '未发现正在运行的 cron。仅供临时演示可显式选择 --no-cron'
    fi
    PATH=/usr/local/bin:/usr/bin:/bin docker version --format '{{.Server.Version}}' >/dev/null ||
        fail '定时环境中无法访问 Docker'
    plan_cron install
else
    log '本次不安装定时任务，保留已有调度'
fi

# 固定两份配置与镜像标签；更新只写入未使用的一份。
stage=检查实例和配置
previous=$(active_slot)
image=${COMPOSE_PROJECT_NAME}-web
check_owners
# 只复用上一版自己的端口，其他服务的监听一律保持原状。
listening=$(ss -H -ltn "sport = :$WEB_PORT")
if [[ -n $listening ]]; then
    published_port=''
    if [[ -n $previous ]]; then
        published_port=$(use_slot "$previous" && compose port web "$APP_PORT" 2>/dev/null) || published_port=''
    fi
    [[ $published_port == "127.0.0.1:$WEB_PORT" ]] || fail "端口 $WEB_PORT 已占用，请修改 .env 中的 WEB_PORT"
fi
if [[ -n $previous ]]; then
    docker image inspect "$image:$previous" >/dev/null
    use_slot "$previous"
    compose config --quiet
    load_env
fi
if [[ $previous == a ]]; then next=b; else next=a; fi
target=.state/runtime/$next
mkdir -p "$target/conf"
cp compose.yml "$target/"
cp conf/*.conf.template "$target/conf/"
chmod 644 "$target/conf/"*.conf.template
printf 'WEB_PORT=%s\nAPP_PORT=%s\nAPP_UID=%s\nAPP_GID=%s\nCOMPOSE_PROJECT_NAME=%s\n' \
    "$WEB_PORT" "$APP_PORT" "$APP_UID" "$APP_GID" "$COMPOSE_PROJECT_NAME" > "$target/vars"
use_slot "$next"
compose config --quiet

stage=构建镜像
building=1
compose build web
docker image tag "$image:local" "$image:$next"
stage=生成日报下载凭据
write_export_auth "$image:local" "$temp/export.htpasswd"
mv "$temp/export.htpasswd" "$target/conf/export.htpasswd"
stage=启动容器
started=1
compose up -d --no-build
stage=等待服务健康
wait_healthy
log 'web 和 site 均已健康'

stage=生成并发布样例报告
LOGOPS_VIEW=demo ./analyze.sh --log data/samples/access.log --top 10 --out "$temp/report"
mkdir "$temp/demo"
for file in index.html summary.csv report.md; do
    [[ -s $temp/report/$file ]] || { fail "样例报告缺少 $file"; exit 1; }
    cp "$temp/report/$file" "$temp/demo/"
done
chmod 644 "$temp/demo/"*
./daily.sh --compare "$temp/demo"
if [[ -d out/public/demo ]]; then mv out/public/demo "$temp/old-demo"; fi
published=1
mv "$temp/demo" out/public/demo
mkdir "$temp/before-pages"
if [[ -L out/public/latest ]]; then
    cp -P out/public/latest "$temp/before-pages/latest"
elif [[ -e out/public/latest ]]; then
    fail 'out/public/latest 已被其他文件占用'
fi
for file in "${entry_files[@]}"; do
    if [[ -f $file ]]; then cp --parents -p "$file" "$temp/before-pages/"; fi
done
portal=1
./daily.sh --bootstrap
stage=验证公开页面
url="http://127.0.0.1:$WEB_PORT"
# 检查实际返回的内容。重定向、空白页或仅能访问健康端点均不能算交付成功。
for page in demo/ demo/summary.csv demo/report.md demo/compare/ demo/spread/ \
            demo/spread/summary.csv demo/spread/report.md archive/ today/; do
    file=out/public/$page
    if [[ $page == */ ]]; then file+=index.html; fi
    code=$(curl --noproxy '*' -sS --max-time 5 -o "$temp/response" -w '%{http_code}' "$url/$page")
    if [[ $code != 200 || ! -s $file ]] || ! cmp -s "$file" "$temp/response"; then
        fail "页面 /$page 与本次发布内容不一致（HTTP $code）"
    fi
done
entry=demo
if [[ -L out/public/latest ]]; then entry=latest; fi
if [[ -f out/public/archive/incomplete ]]; then entry=archive; fi
route=$(curl --noproxy '*' -sS --max-time 5 -o /dev/null -w '%{http_code} %{redirect_url}' "$url/")
[[ $route == "302 $url/$entry/" ]] || fail '首页跳转地址有误'
code=$(curl --noproxy '*' -sS --max-time 5 -o "$temp/response" -w '%{http_code}' "$url/$entry/")
if [[ $code != 200 ]] || ! cmp -s "out/public/$entry/index.html" "$temp/response"; then
    fail "首页未显示预期的 $entry 日报"
fi

if [[ $mode == install ]] && ! cmp -s "$temp/before" "$temp/after"; then
    stage=安装定时任务
    cron_changed=1
    apply_cron
fi
stage=保存首次日期和版本
if [[ ! -e .state/first-day ]]; then
    date +%F > "$temp/day"
    first_day=1
    mv "$temp/day" .state/first-day
fi
# 一个链接同时供巡检与单独执行的 Compose 识别当前配置，避免丢失下载凭据。
ln -s "$next/conf" "$temp/current"
cp -P .state/runtime/current "$temp/old-current"
mv -fT "$temp/current" .state/runtime/current
log "部署完成：$url/    课程入口：$url/course/"
