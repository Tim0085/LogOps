#!/usr/bin/env bash
# 用固定的 inspect 输出复现不同后端的 .Id。无需 Docker，也不拉取或修改镜像。
set -euo pipefail
cd -P -- "$(dirname -- "$0")/.."
source lib/runtime.sh
source lib/lifecycle.sh

docker() {
    [[ $# == 5 && $1 == image && $2 == inspect && $3 == nginx:1.28.0-alpine &&
       $4 == --format && $5 == '{{.Os}}/{{.Architecture}} {{.Id}}' ]] || return 2
    [[ -n $reply ]] || return 1
    printf '%s\n' "$reply"
}
check() {
    local reply=$1 expected=${2:-} output rc=0
    output=$(base_check 2>&1) || rc=$?
    if [[ -z $expected ]]; then
        [[ $rc == 0 && -z $output ]] || { echo "误拒绝 $reply $output" >&2; exit 1; }
    else
        [[ $rc == 1 && $output == *"$expected"* ]] || { echo "错误处理异常 $reply $output" >&2; exit 1; }
    fi
}

idx=sha256:30f1c0d78e0ad60901648be663a710bdadf19e4c10ac6782c235200619158284
amd=sha256:09ab424a8c788f8d0fe3a64429f6d19dfa526885c8609b748d0943a75dcb9f8c
cfg=sha256:c318e336065b17ff460aeac6d14bce5d0b13e35f25d5cb1843b635359fc00c9a
saved=sha256:dc8e6d3967a06c0c9bb10d16cfc5770686de05da4c34d4224ef2aec61142e8f1
for digest in "$idx" "$amd" "$cfg" "$saved"; do
    check "linux/amd64 $digest"
    check "linux/arm64 $digest" 平台不符
    check "windows/amd64 $digest" 平台不符
    check "linux/amd64 ${digest:0:15}" 摘要未经核验
    check "linux/amd64 ${digest%?}0" 摘要未经核验
done
check '' 无法读取
check 'linux/amd64 ' 摘要未经核验
check "linux/amd64 $cfg $idx" 摘要未经核验
echo 'PASS  基础镜像平台与完整摘要校验'
