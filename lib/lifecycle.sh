# shellcheck shell=bash
# 盘点仅输出可复核的资源名与标识。路径相同不足以证明归属。
check_instance_resources() {
    local project=$COMPOSE_PROJECT_NAME id role meta bind port ids actor kind suffix name found fingerprint
    local -A seen=()
    local labels='{{index .Config.Labels "org.logops.instance"}} {{index .Config.Labels "org.logops.uid"}}'
    ids=$(docker ps -aq --no-trunc --filter "label=com.docker.compose.project=$project") || return 1
    for id in $ids; do
        meta=$(docker inspect --format "$labels"' {{index .Config.Labels "com.docker.compose.service"}}' "$id") || return 1
        role=${meta##* }
        [[ ( $role == site || $role == web ) && $meta == "$project $INSTANCE_ID $role" &&
           -z ${seen[$role]:-} ]] || { fail '同名容器归属不明或重复'; return 1; }
        seen[$role]=1
        bind=$(docker inspect --format '{{range .Mounts}}{{if eq .Type "bind"}}{{.Destination}}={{.Source}};{{else if eq .Type "volume"}}{{.Destination}}={{.Name}};{{end}}{{end}}' "$id") || return 1
        if [[ $role == web ]]; then
            [[ $bind == *"/srv/logs=$PWD/data/logs;"* && $bind == *"/srv/public=$PWD/out/public;"* &&
               ( $bind == *"/opt/logops=$PWD/.state/runtime/a/conf;"* || $bind == *"/opt/logops=$PWD/.state/runtime/b/conf;"* ) ]] ||
                { fail '入口挂载与实例不符'; return 1; }
            port=$(docker inspect --format '{{range $k,$v := .HostConfig.PortBindings}}{{range $v}}{{.HostIp}}:{{.HostPort}}:{{$k}}{{end}}{{end}}' "$id") || return 1
            [[ $port =~ ^(127\.0\.0\.1|0\.0\.0\.0):[0-9]+:[0-9]+/tcp$ ]] || { fail '端口绑定异常'; return 1; }
        else
            [[ $bind == "/srv/materials=${project}_materials;" ]] || { fail '资料挂载异常'; return 1; }
            port=-
        fi
        # Docker 返回挂载的顺序可能改变。先按目标路径排序再比较。
        fingerprint=$(printf '%s' "$bind" | tr ';' '\n' | LC_ALL=C sort | sha256sum) || return 1
        printf 'container %s %s %s %s\n' "$role" "$id" "$port" "${fingerprint%% *}"
    done
    for kind in volume network; do
        if [[ $kind == volume ]]; then suffix=materials; else suffix=classroom; fi
        name=${project}_$suffix
        found=$(docker "$kind" ls --filter "label=com.docker.compose.project=$project" --format '{{.Name}}') || return 1
        [[ -z $found || $found == "$name" ]] || { fail "项目有额外的 $kind"; return 1; }
        found=$(docker "$kind" ls --format '{{.Name}}' | grep -Fx "$name" || [[ $? == 1 ]]) || return 1
        [[ -n $found ]] || continue
        meta=$(docker "$kind" inspect --format '{{index .Labels "org.logops.instance"}} {{index .Labels "org.logops.uid"}} {{index .Labels "com.docker.compose.project"}} {{index .Labels "com.docker.compose.'"$kind"'"}}' "$name") || return 1
        [[ $meta == "$project $INSTANCE_ID $project $suffix" ]] || { fail "同名 $kind 不属于本实例"; return 1; }
        if [[ $kind == volume ]]; then
            fingerprint=$(docker volume inspect --format '{{.CreatedAt}}/{{.Driver}}/{{.Scope}}/{{len .Options}}' "$name") || return 1
            [[ $fingerprint == ?*/local/local/0 ]] || return 1
            found=$(docker ps -aq --no-trunc --filter "volume=$name") || return 1
        else
            fingerprint=$(docker network inspect --format '{{.Id}}/{{.Driver}}' "$name") || return 1
            [[ $fingerprint == ?*/bridge ]] || return 1
            found=$(docker network inspect --format '{{range $key,$val := .Containers}}{{$key}} {{end}}' "$name") || return 1
        fi
        for actor in $found; do
            grep -Fxq "$actor" <<<"$ids" || { fail "$name 仍被其他容器使用"; return 1; }
        done
        printf '%s %s %s\n' "$kind" "$name" "$fingerprint"
    done
    for name in "$image:local" "$image:a" "$image:b"; do
        found=$(docker image ls -q "$name") || return 1
        [[ -n $found ]] || continue
        meta=$(docker image inspect --format "$labels {{.Id}}" "$name") || return 1
        [[ $meta == "$project $INSTANCE_ID sha256:"* ]] || { fail '同名镜像归属不符'; return 1; }
        printf 'image %s %s\n' "$name" "${meta##* }"
    done
}

inventory() {
    resources=$(check_instance_resources | LC_ALL=C sort) || return 1
}
verify_inventory() {
    local saved item
    saved=$(get_state inventory) || return 1
    if [[ $status == initial && ( -z $saved || $saved == "image $image:local sha256:"* ) &&
          $saved != *$'\n'* && $resources == "image $image:local sha256:"* &&
          $resources != *$'\n'* ]]; then return 0; fi
    if [[ $status == purging || $status == stopping ]]; then
        while IFS= read -r item; do
            [[ ! $item ]] || grep -Fxq "$item" <<<"$saved" || { fail '存在计划外资源'; return 1; }
        done <<<"$resources"
    elif [[ $saved != "$resources" ]]; then
        fail '资源与已登记清单不符，请核查容器、挂载、标签与卷'; return 1
    fi
}
base_check() {
    local base
    # 同一份 nginx:1.28.0-alpine，Docker 可能返回索引、amd64 清单或其配置的摘要。
    local index=sha256:30f1c0d78e0ad60901648be663a710bdadf19e4c10ac6782c235200619158284
    local manifest=sha256:09ab424a8c788f8d0fe3a64429f6d19dfa526885c8609b748d0943a75dcb9f8c
    local config=sha256:c318e336065b17ff460aeac6d14bce5d0b13e35f25d5cb1843b635359fc00c9a
    # containerd 导入原 Docker 离线包时，按未压缩层生成另一份引用同一配置的清单。
    local offline=sha256:dc8e6d3967a06c0c9bb10d16cfc5770686de05da4c34d4224ef2aec61142e8f1
    base=$(docker image inspect nginx:1.28.0-alpine --format '{{.Os}}/{{.Architecture}} {{.Id}}') ||
        { fail '无法读取 nginx:1.28.0-alpine，请检查 Docker 或先拉取、导入基础镜像'; return 1; }
    [[ $base == 'linux/amd64 '* ]] ||
        { fail "基础镜像平台不符，需要 linux/amd64，实际为 ${base%% *}"; return 1; }
    case ${base#* } in
        "$index"|"$manifest"|"$config"|"$offline") return 0 ;;
        *) fail "nginx:1.28.0-alpine 摘要未经核验，请保留现有镜像并核对来源。实际 ID 为 ${base#* }"; return 1 ;;
    esac
}
port_check() {
    local occupied
    occupied=$(ss -H -ltn "sport = :$WEB_PORT") || return 1
    # 只豁免已经过实例清单核对的旧绑定，允许同一端口在回环和全部 IPv4 接口之间切换。
    if [[ -n $occupied && $resources != *" 127.0.0.1:$WEB_PORT:"* && $resources != *" 0.0.0.0:$WEB_PORT:"* ]]; then
        fail "端口 $WEB_PORT 已占用，请联系环境负责人或另选授权端口"; return 1
    fi
}
preflight() {
    : "${mode:?}" "${state_dir:?}"
    local key name
    guard_paths || return 1
    name=$(instance_name) || return 1
    check_project_env "$name" || return 1
    COMPOSE_PROJECT_NAME=$name
    echo "项目 $COMPOSE_PROJECT_NAME，操作用户 $EUID，时区 Asia/Shanghai"
    engine_identity || return 1
    image=$COMPOSE_PROJECT_NAME-web
    previous=$(active_slot) || return 1
    if [[ -d $state_dir ]]; then
        read_identity || return 1
        status=$(get_state status) || return 1
        case $status in
            initial|purged|stopped|active|stopping|purging) ;;
            *) fail "上次操作未完成，核查 $state_dir/step 和 before 后再处理"; return 1 ;;
        esac
        [[ $status == initial || ( -s $state_dir/engine && -f $state_dir/inventory ) ]] || return 1
        [[ $status != active || -n $previous ]] || { fail '缺少生效槽位'; return 1; }
        if [[ -n $previous ]]; then use_slot "$previous" || return 1; fi
        if [[ $mode == install || $mode == skip || $mode == plan || $mode == build || -z $previous ]]; then
            load_env || return 1
        fi
    else
        [[ ! -e .env && ! -e .state/first-day && ! -L .state/runtime/current ]] ||
            { fail '检测到旧安装或缺失实例记录。保留原目录，另选干净路径及端口'; return 1; }
        INSTANCE_ID='' status=initial
        WEB_HOST=127.0.0.1
        WEB_PORT=$(awk -F= '$1=="WEB_PORT"{print $2}' .env.example) || return 1
        [[ $WEB_PORT =~ ^[1-9][0-9]{3,4}$ ]] || return 1
    fi
    echo "状态 $status，最后生效槽 ${previous:-无}，入口 $WEB_HOST:$WEB_PORT"
    inventory && verify_inventory || return 1
    if [[ -n $resources ]]; then printf '%s\n' "$resources"; fi
    case $mode in
        install|skip|plan|build)
            [[ $status != stopping && $status != purging ]] || { fail '请先完成撤场'; return 1; }
            for key in docker bash curl ss sed awk grep od tr sha256sum flock sort mktemp gzip df getent; do need "$key" || return 1; done
            [[ $(uname -m) == x86_64 ]] || { fail '交付镜像需要 x86_64'; return 1; }
            docker version --format 'Docker {{.Server.Version}}' && docker compose version &&
                docker buildx version && base_check && df -Pk "$PWD" || return 1
            if [[ $mode != build ]]; then port_check || return 1; fi
            if [[ $status == active ]]; then
                (use_slot "$previous" && [[ $(service_state site) == 'running healthy' &&
                    $(service_state web) == 'running healthy' ]] && web_ready) ||
                    { fail '当前实例部分停止或异常，请先排查或受控停用'; return 1; }
            fi
            if [[ $mode == install || $mode == plan ]]; then
                systemctl is-active --quiet cron crond 2>/dev/null || ps -C cron,crond -o pid= >/dev/null ||
                    { fail 'cron 或 crond 尚未就绪，请检查调度服务。未登记任务的新实例可用 ./deploy.sh --no-cron'; return 1; }
                plan_cron install || return 1
                echo '每小时05分出报，每5分钟巡检'
            else
                plan_cron keep || return 1
            fi
            ;;
        down|plan-down|remove) plan_cron remove || return 1 ;;
    esac
}

snapshot_resources() {
    inventory && write_state inventory "$resources"
}
check_disposal() {
    local kind name id result refs
    case $status in stopped|purging|purged) ;; *) fail '先核实并停用本实例'; return 1 ;; esac
    [[ $(get_state generation) == off ]] || return 1
    plan_cron remove || return 1
    while read -r kind name id; do
        case $kind in
            image)
                refs=$(docker ps -aq --filter "ancestor=$id") || return 1
                [[ -z $refs ]] || { fail "$name 仍有其他容器引用"; return 1; }
                ;;
            volume)
                base_check || return 1
                # 用固定的本机基础镜像只读查看卷，禁网络、禁自动填充，不执行资源内的程序。
                result=$(docker run --rm --pull=never --network none --read-only --cap-drop ALL \
                    --mount "type=volume,src=$name,dst=/verify,readonly,volume-nocopy" \
                    --entrypoint /bin/sh nginx:1.28.0-alpine -ec '
                    cd /verify
                    test "$(ls -A)" = checklist.txt
                    test -f checklist.txt && test ! -L checklist.txt || exit 1
                    sha256sum <checklist.txt') || { fail '资料卷含额外或异常内容，已保留'; return 1; }
                [[ ${result%% *} == "$(get_state material)" ]] || { fail '课程资料已被修改，已保留'; return 1; }
                ;;
            '') ;;
            *) fail '仍有运行资源，禁止清理'; return 1 ;;
        esac
    done <<<"$resources"
    digest=$(printf '%s\n' "$ENGINE_ID" "$PWD" "$INSTANCE_ID" "$EUID" "$status" \
        "$(get_state revision)" "$resources" purge | sha256sum) || return 1
    digest=${digest%% *}
}
stop_objects() {
    local kind role id
    while read -r kind role id _; do
        case $kind in
            container)
                docker stop "$id" && docker rm "$id" || return 1 ;;
            network)
                docker network rm "${id%/*}" || return 1 ;;
        esac
    done <<<"$resources"
}
keep_notice() {
    echo "保留 .env、.state、data、out、用户定时锁及引擎缓存。"
}
teardown() {
    local kind name rest
    keep_notice
    case $mode in
        plan-down|down)
            [[ $status != purging ]] || { fail '清理尚未完成'; return 1; }
            if [[ -z $INSTANCE_ID ]]; then echo '没有本实例记录，未接管任何资源'; return 0; fi
            if [[ $status == stopped || $status == purged ]]; then
                [[ ${old_gen:?} == off && $resources != *"container "* && $resources != *"network "* ]] || return 1
                echo '已经停用，本次无变更'; return 0
            fi
            echo '预计移除本实例定时任务、容器和网络。保留专属镜像及资料卷。'
            if [[ $mode == plan-down ]]; then return 0; fi
            write_state before "$resources"
            write_state inventory "$resources"
            write_state engine "$ENGINE_ID"
            write_state step stopping
            write_state status stopping
            apply_cron
            # shellcheck disable=SC2034  # finish 只撤销尚未提交的定时变更。
            cron_changed=0
            exec 7<&-
            inventory || return 1
            verify_inventory || return 1
            stop_objects
            snapshot_resources
            [[ $resources != *"container "* && $resources != *"network "* ]] || return 1
            write_state revision "$(nonce)"
            write_state status stopped
            echo '停用完成。本机执行 ./deploy.sh 可恢复。'
            ;;
        plan-purge|purge)
            check_disposal
            if [[ $status == purged ]]; then
                [[ -z $resources ]] || return 1
                echo '专属资源已清理，本次无变更'; return 0
            fi
            echo '仅清理上述已核实的卷和镜像标签'
            echo "确认摘要 $digest"
            if [[ $mode == plan-purge ]]; then return 0; fi
            [[ ${confirm:?} == "$digest" ]] || { fail '摘要失效，请重新预览'; return 1; }
            write_state step purging
            write_state status purging
            if [[ $resources == *"volume "* ]]; then
                docker volume rm "${COMPOSE_PROJECT_NAME}_materials"
            fi
            while read -r kind name rest; do
                [[ $kind == image ]] || continue
                [[ $(docker image inspect --format '{{.Id}}' "$name") == "$rest" ]] || return 1
                docker image rm --no-prune "$name"
            done <<<"$resources"
            inventory
            [[ -z $resources ]] || return 1
            write_state inventory ''
            write_state status purged
            echo '清理完成'
            ;;
    esac
}
