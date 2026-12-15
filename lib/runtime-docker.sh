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
    : "${status:?}" "${image:?}" "${started:?}"
    local tag old_id ref before
    : "${next:?}"
    inventory || return 1
    : "${resources?}"
    before=$(get_state before) || return 1
    if [[ $status == active || ( $status == stopped && -n $previous && $before == *"image $image:$previous "* ) ]]; then
        use_slot "$previous" || return 1
        docker image tag "$image:$previous" "$image:local" || return 1
    fi
    if (( started )); then
        if [[ $status == active ]]; then
            compose up -d --no-build --force-recreate || return 1
            wait_healthy || return 1
        else
            stop_objects || return 1
        fi
    fi
    # 失败候选不能取代旧标签。卷和访问记录仍保留，首次失败也可走受控停用。
    for tag in "$next" local; do
        ref=$image:$tag
        old_id=$(awk -v ref="$ref" '$1=="image" && $2==ref {print $3}' <<<"$before") || return 1
        if [[ -n $old_id ]]; then
            docker image tag "$old_id" "$ref" || return 1
        elif grep -Fq "image $ref " <<<"$resources"; then
            docker image rm --no-prune "$ref" || return 1
        fi
    done
}
