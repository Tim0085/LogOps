# shellcheck shell=bash
# 只把单个非空口令经管道送给临时容器，宿主状态目录仅保存加盐哈希。
write_export_auth() {
    local image_ref=$1 output=$2 digest
    digest=$(awk '
        /^APP_PASSWORD=/ {
            n++
            password=substr($0, length("APP_PASSWORD=")+1)
            sub(/\r$/, "", password)
        }
        END { if (n!=1 || !length(password)) exit 1; print password }
    ' .env | docker run --rm -i --network none --entrypoint /bin/busybox \
        "$image_ref" mkpasswd -m sha512 -P 0) || {
        fail '生成下载凭据失败，请检查 .env 的 APP_PASSWORD 和本地镜像'; return 1
    }
    if [[ $digest != \$6\$?* || $digest == *:* || $digest == *$'\n'* ]]; then
        fail '下载凭据哈希格式错误'; return 1
    fi
    (umask 077; printf 'report:%s\n' "$digest" > "$output") || return 1
    if (( EUID == 0 )); then chown "$APP_UID:$APP_GID" "$output" || return 1; fi
}

# 检查 Compose 项目和自定义标签。发现非本实例资源时不接管、不清理。
check_owners() {
    local ids id owner kind suffix name found
    : "${image:?}" "${started:?}"
    ids=$(docker ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME") || return 1
    for id in $ids; do
        owner=$(docker inspect --format '{{index .Config.Labels "org.logops.instance"}}/{{index .Config.Labels "com.docker.compose.service"}}' "$id") || return 1
        if [[ $owner != "$COMPOSE_PROJECT_NAME/site" && $owner != "$COMPOSE_PROJECT_NAME/web" ]]; then
            fail '存在同名项目的其他容器，停止操作'; return 1
        fi
    done
    if [[ -n $ids && -z $previous && $started == 0 ]]; then
        fail '同名容器已存在，缺少可回滚的配置记录。请查看 README 的首次部署说明'; return 1
    fi
    for kind in volume network; do
        if [[ $kind == volume ]]; then suffix=materials; else suffix=classroom; fi
        name=${COMPOSE_PROJECT_NAME}_$suffix
        found=$(docker "$kind" ls --filter "name=^$name$" --format '{{.Name}}') || return 1
        [[ -n $found ]] || continue
        owner=$(docker "$kind" inspect --format '{{index .Labels "org.logops.instance"}}' "$name") || return 1
        [[ $owner == "$COMPOSE_PROJECT_NAME" ]] || { fail "存在其他项目的 $kind，停止操作"; return 1; }
    done
    for name in "$image:local" "$image:a" "$image:b"; do
        found=$(docker image ls --quiet "$name") || return 1
        [[ -n $found ]] || continue
        owner=$(docker image inspect --format '{{index .Config.Labels "org.logops.instance"}}' "$name") || return 1
        [[ $owner == "$COMPOSE_PROJECT_NAME" ]] || { fail '同名镜像归属不符，停止操作'; return 1; }
    done
}

wait_healthy() {
    local i web site
    for ((i=0; i<30; i++)); do
        web=$(service_state web) || return 1
        site=$(service_state site) || return 1
        if [[ $web == 'running healthy' && $site == 'running healthy' ]] && web_ready; then
            return 0
        fi
        sleep 1
    done
    fail "健康等待超时，web=$web，site=$site，请检查端口与容器日志"
}

restore_services() {
    check_owners || return 1
    if [[ -n $previous ]]; then
        use_slot "$previous" || return 1
        docker image tag "$image:$previous" "$image:local" || return 1
        if (( started )); then
            compose up -d --no-build --force-recreate || return 1
            wait_healthy || return 1
        fi
    elif (( started )); then
        # 不加 -v，保留课程资料卷与宿主机日志。
        compose down || return 1
    fi
}
