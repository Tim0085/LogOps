#!/usr/bin/env bash
# LogOps 可选课堂助手。正常部署、巡检与定时任务都不依赖本文件。
set -euo pipefail
export LC_ALL=C TZ=CST-8
usage() {
    cat <<'END'
在仓库根目录执行 ./s 步骤号，每次只执行所选步骤。
  1  显示 Git 历史、目录和 README 命令
  2  首次手动初始化后，再次初始化并模拟缺少 Docker
  3  演示参数检查，生成十万行样例报告并复算三个指标
  4  手动部署后查看服务、镜像、用户和健康状态
  5  手动停 web 后巡检，显示新增告警、挂载和内容指纹
  6  手动启动 web 并等待健康后，复查指纹和服务
  week  仅限全新教学实例，写入七天教学日志并生成日报
END
}
if (( $# != 1 )); then usage >&2; exit 2; fi
case $1 in
    -h|--help) usage; exit 0 ;;
    1|2|3|4|5|6|week) ;;
    *) usage >&2; exit 2 ;;
esac
stop() { echo "停止：$*" >&2; exit 1; }
run() { printf '\n$ %s\n' "$*"; "$@"; }
expect() {
    local want=$1 rc=0
    shift
    run "$@" || rc=$?
    echo "退出码 $rc，预期 $want"
    [[ $rc == "$want" ]] || stop '与预期不符'
}
[[ $(git rev-parse --show-toplevel) == "$(pwd -P)" && ${BASH_SOURCE[0]} -ef ./s ]] ||
    stop '请进入 LogOps 仓库根目录，使用仓库自带的 ./s'
git ls-files --error-unmatch -- s init.sh analyze.sh deploy.sh check.sh daily.sh tests/replay.bash >/dev/null ||
    stop '请使用包含课堂助手的完整 Git 仓库'
git diff --quiet HEAD -- || stop '仓库受控文件有改动，请先核查'
if [[ $1 == 4 || $1 == 5 || $1 == 6 ]]; then
    source lib/runtime.sh
    load_env
fi
missing_docker() (
    d=$(mktemp -d)
    trap 'unlink "$d/bash"; unlink "$d/date"; unlink "$d/dirname"; rmdir "$d"' EXIT
    for cmd in bash date dirname; do ln -s "$(command -v "$cmd")" "$d/$cmd"; done
    echo '只对本次子进程临时隐藏 docker，其他进程不受影响。'
    expect 1 env PATH="$d" ./init.sh
)
show_data() {
    echo '宿主机内容指纹。恢复后、刷新网页前核对。'
    sha256sum data/logs/access-*.log | sha256sum | awk '{print "实采日志  " $1}'
    sha256sum out/public/demo/index.html out/public/demo/summary.csv | sha256sum | awk '{print "示例报表  " $1}'
}
case ${1:-} in
1)
    run git --no-pager log -4 --oneline
    echo '项目目录树（顶层）'
    git ls-tree --name-only HEAD | sed '$!s/^/├── /;$s/^/└── /'
    run grep -m3 '^\./' README.md
    ;;
2)
    [[ -f .env ]] || stop '先执行 ./init.sh --external'
    before=$(sha256sum .env)
    run ./init.sh
    printf '%s\n' "$before" | sha256sum -c -
    missing_docker
    ;;
3)
    run ./analyze.sh --help
    expect 2 ./analyze.sh --log tests/mini.log --top 3
    f=data/samples/access.log
    run ./analyze.sh --log "$f" --top 10 --out out
    run grep '^## ' out/report.md
    run head -n 11 out/report.md
    run head -n 4 out/summary.csv
    echo '用同一份原始样例独立复算'
    run wc -l "$f"
    echo "awk '{print \$1}' $f | sort -u | wc -l"
    awk '{print $1}' "$f" | sort -u | wc -l
    run awk '$9>=500 && $9<600 {n++} END{print n+0}' "$f"
    ;;
4)
    run docker compose config --quiet
    run docker compose ps
    web=$(docker compose ps -q web)
    [[ -n $web ]] || stop '本组 web 未运行'
    run docker images "$(docker inspect -f '{{.Config.Image}}' "$web")"
    run docker exec "$web" whoami
    run curl -fsS --noproxy '*' "http://127.0.0.1:$WEB_PORT/healthz"
    run ./check.sh
    echo '确认上方两个服务 healthy。按下列本组实际名称手动操作。'
    docker inspect -f '{{.Name}}' "$web" | sed 's|^/|web 名称  |'
    ;;
5)
    web=$(docker compose ps -a -q web)
    site=$(docker compose ps -q site)
    [[ -n $web && -n $site && $(docker inspect -f '{{.State.Status}}' "$web") == exited ]] ||
        stop '先确认只停了本组 web，site 仍在运行'
    log=out/ops/alert.log
    n=0
    if [[ -f $log ]]; then n=$(wc -l < "$log"); fi
    expect 1 ./check.sh
    echo '本次新增的 out/ops/alert.log'
    tail -n "+$((n+1))" "$log"
    [[ $(wc -l < "$log") -gt $n ]] || stop '没有新增告警'
    run docker inspect -f '{{.Name}}{{range .Mounts}}{{println}}{{.Type}} {{.Source}} -> {{.Destination}} RW={{.RW}}{{end}}' "$web" "$site"
    show_data
    ;;
6)
    run docker compose ps
    show_data
    run ./check.sh
    echo '巡检退出码 0。核对前后两组指纹，再刷新浏览器。'
    ;;
week)
    [[ -d out/reports && ! -L out/reports ]] && reports=$(ls -A out/reports) && [[ -z $reports ]] ||
        stop '仅给没有历史报告的新演示实例准备七日教学数据'
    run bash tests/replay.bash
    today=$(date +%F)
    for i in {1..7}; do
        [[ $(date +%F) == "$today" ]] || stop '已跨北京时间零点'
        run ./daily.sh --date "$(date -d "$today $i days ago" +%F)"
    done
    echo '教学数据已出报，浏览器查看 /latest/ 和 /archive/。'
    ;;
esac
