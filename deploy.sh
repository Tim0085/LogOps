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

source lib/instance.sh
source lib/lifecycle.sh

usage() {
    echo '用法：./deploy.sh [--plan | --no-cron | --remove-cron | --build | --help]'
    echo '      ./deploy.sh --plan-down | --down | --plan-purge | --purge --confirm 摘要'
    echo '默认部署并安装定时任务。--no-cron 保持原调度，--remove-cron 仅撤调度。'
    echo '--down 保留日志、报表和卷。--purge 仅释放停用实例的专属镜像标签与资料卷。'
}
invalid() { usage >&2; exit 2; }
mode=install
confirm=''
if (( $# )); then
    if [[ $1 == --purge ]]; then
        [[ $# == 3 && $2 == --confirm && $3 =~ ^[0-9a-f]{64}$ ]] || invalid
        mode=purge; confirm=$3
    else
        (( $# == 1 )) || invalid
        case $1 in
            --help) usage; exit 0 ;;
            --remove-cron) mode=remove ;;
            --no-cron) mode=skip ;;
            --build|--plan|--plan-down|--plan-purge|--down) mode=${1#--} ;;
            *) invalid ;;
        esac
    fi
fi
unset INSTANCE_ID COMPOSE_FILE LOGOPS_CONF
need flock
need docker
case $mode in
    plan|plan-down|plan-purge)
        preflight
        if [[ $mode == plan ]]; then echo '预检通过，可执行 ./deploy.sh'
        else teardown; fi
        exit 0 ;;
    down|purge|remove)
        if [[ ! -e .state && ! -L .state && $mode != purge ]]; then
            preflight
            echo '该目录无实例记录和已登记任务，本次未变更'
            exit 0
        fi
        lock_instance 8 existing || { fail '实例锁不可用，请先核实 --plan-down'; exit 1; } ;;
    *)
        # 新目录先做一次纯读取预检，持锁后重新建立判断。
        if [[ ! -d .state/instance ]]; then preflight; fi
        lock_instance 8 create || { fail '另一次部署正在进行'; exit 1; } ;;
esac
preflight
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
        exec 7<&-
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
        if (( building )); then
            if ! restore_services || ! snapshot_resources; then
                broken=1
            elif [[ $status == purged && -n $resources ]]; then
                write_state status stopped || broken=1
            else
                write_state status "$status" || broken=1
            fi
        fi
        if [[ -d $state_dir ]]; then write_state last_failure "$stage" || broken=1; fi
        if (( broken )); then
            write_state status partial || :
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

if [[ $mode == down || $mode == purge ]]; then
    stage=撤场
    teardown
    exit 0
fi
if [[ $mode == remove ]]; then
    stage=移除定时任务
    [[ $status != purging && $status != stopping ]] || fail '请先完成撤场'
    if [[ $old_gen == off ]]; then log '本实例原来没有定时任务'
    else apply_cron; log '本实例的定时任务已移除'; fi
    exit 0
fi

stage=初始化
./init.sh
read_identity
load_env
if [[ ! -e out/ops/stale.log ]]; then (umask 077; set -C; : >out/ops/stale.log); fi
write_state engine "$ENGINE_ID"
if [[ $mode == install ]]; then
    stage=定时任务预检
    PATH=/usr/local/bin:/usr/bin:/bin docker version --format '{{.Server.Version}}' >/dev/null ||
        fail '定时环境中无法访问 Docker'
    plan_cron install
fi
inventory
verify_inventory
write_state before "$resources"
write_state step preparing
if [[ $resources != *"volume "* ]]; then
    checksum=$(sha256sum <course/checklist.txt)
    write_state material "${checksum%% *}"
fi
if [[ $mode == build ]]; then
    stage=单独构建
    if [[ $status == initial ]]; then
        docker compose build web
        snapshot_resources
    else
        docker buildx build --network=none --output=type=cacheonly --build-arg APP_PORT --build-arg APP_UID --build-arg APP_GID .
        log '已校验构建，运行中的镜像标签保持不变'
    fi
    exit 0
fi
# 清理后首次恢复失败可留有新卷，此时旧槽路径仍在，但没有旧镜像。
if [[ $status == active || ( $status == stopped && -n $previous && $resources == *"image $image:$previous "* ) ]]; then
    docker image inspect "$image:$previous" >/dev/null
    use_slot "$previous"
    compose config --quiet
    load_env
fi
port_check
if [[ $previous == a ]]; then next=b; else next=a; fi
target=.state/runtime/$next
mkdir -p "$target/conf"
cp compose.yml "$target/"
cp conf/*.conf.template "$target/conf/"
chmod 644 "$target/conf/"*.conf.template
printf 'WEB_HOST=%s\nWEB_PORT=%s\nAPP_PORT=%s\nAPP_UID=%s\nAPP_GID=%s\nCOMPOSE_PROJECT_NAME=%s\nINSTANCE_ID=%s\n' \
    "$WEB_HOST" "$WEB_PORT" "$APP_PORT" "$APP_UID" "$APP_GID" "$COMPOSE_PROJECT_NAME" "$INSTANCE_ID" > "$target/vars"
use_slot "$next"
compose config --quiet

stage=构建镜像
write_state step "$stage"
building=1
write_state status deploying
compose build web
docker image tag "$image:local" "$image:$next"
stage=生成日报下载凭据
write_export_auth "$image:local" "$temp/export.htpasswd"
mv "$temp/export.htpasswd" "$target/conf/export.htpasswd"
stage=启动容器
write_state step "$stage"
port_check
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

if [[ $mode == install ]]; then
    stage=安装定时任务
    write_state step "$stage"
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
snapshot_resources
write_state revision "$(nonce)"
write_state step committed
write_state status active
cron_changed=0
exec 7<&-
building=0
log "部署完成：$url/    课程入口：$url/course/"
if [[ $WEB_HOST == 0.0.0.0 ]]; then
    log "已绑定全部 IPv4 接口。外部浏览器请使用服务器的可达地址和端口 $WEB_PORT，勿经明文网络输入密码"
fi
if [[ $mode == skip ]]; then log '本次未安装定时任务，原调度状态保持不变'; fi
