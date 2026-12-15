#!/usr/bin/env bash
# 在临时目录给 mv 注入一次失败或中断。无需服务、容器和实际日志。
set -euo pipefail
if [[ $# == 1 && $1 == --help ]]; then echo '用法：bash tests/publication.bash'; exit 0; fi
(( $# == 0 )) || { echo '用法：bash tests/publication.bash' >&2; exit 2; }
src=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
cd "$src"
source lib/runtime.sh
source lib/publication.sh
work=$(mktemp -d "${TMPDIR:-$src}/.work-publication.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
d=2026-01-02
pri=out/reports/$d
pub=out/public/days/$d
mkdir -p "$pri" "$pub" out/ops manual in
: > "out/ops/docker-$d.log"
sample() {
    local file
    for file in report.md summary.csv index.html; do printf '%s %s\n' "$1" "$file" > "in/$file"; done
    cp in/summary.csv in/export.csv
    chmod 600 in/export.csv
    printf 'day\t%s\t1\t1\t0\tcoverage\t%s\n' "$d" "$1" > in/status.tsv
}
fault=''
mv() {
    if [[ ${!#} == "$fault" ]]; then
        fault=''
        if [[ ${interrupt:-0} == 1 ]]; then kill -KILL "$BASHPID"; fi
        return 1
    fi
    command mv "$@"
}
fail_if_ok() { if "$@"; then echo "意外成功 $*" >&2; exit 1; fi; }
sample OLD
publication manual '' in
publication "$pri" "$pub" in
report_complete "$d"
[[ $(stat -c %a "$pub/summary.csv") == 600 ]]
sha256sum manual/{report.md,summary.csv,index.html} > manual.sha
sha256sum "$pri"/{report.md,summary.csv,status.tsv,.published.sha256} "$pub"/{summary.csv,index.html} > day.sha
sample NEW
fault=manual/index.html
fail_if_ok publication manual '' in
sha256sum --quiet -c manual.sha
[[ ! -e manual/.publishing ]]
echo 'PASS manual rollback'
for fault in "$pub/index.html" "$pri/status.tsv"; do
    fail_if_ok publication "$pri" "$pub" in
    sha256sum --quiet -c day.sha
    report_complete "$d"
done
echo 'PASS daily rollback before HTML and status'
rc=0
( fault=$pub/index.html; interrupt=1; publication "$pri" "$pub" in ) || rc=$?
[[ $rc == 137 && -f $pri/.publishing ]]
cmp "$pub/summary.csv" "$pri/summary.csv"
cmp "$pub/summary.csv" in/summary.csv
fail_if_ok report_complete "$d"
publication "$pri" "$pub"
sha256sum --quiet -c day.sha
report_complete "$d"
echo 'PASS interrupted at matching CSVs, old HTML, recovery'
rm -- manual/{report.md,summary.csv,index.html}
fault=manual/index.html
fail_if_ok publication manual '' in
[[ ! -e manual/summary.csv && ! -e manual/report.md && ! -e manual/index.html ]]
ln -s "$pri/status.tsv" manual/.publishing
fail_if_ok publication manual '' in
[[ -L manual/.publishing ]]
rm -- manual/.publishing
ln -s ../in/index.html manual/index.html
fail_if_ok publication manual '' in
[[ -L manual/index.html && ! -e manual/summary.csv ]]
echo 'PASS first-write rollback and link rejection'
printf 'tampered\n' > "$pub/index.html"
fail_if_ok report_complete "$d"
publication "$pri" "$pub" in
report_complete "$d"
cmp "$pub/index.html" in/index.html
echo 'PASS digest mismatch and successful retry'

# 确认遗留暂存区的归属，避免误删别人的同名前缀目录。
orphan=$(mktemp -d "$pri/.publish.XXXXXXXX")
foreign=$(mktemp -d "$pri/.publish.XXXXXXXX")
publication_mark "$orphan"
printf 'temporary' >"$orphan/new0"
printf 'keep' >"$foreign/new0"
cp "$orphan/.owner" "$foreign/.owner"
publication "$pri" "$pub"
[[ ! -e $orphan && $(<"$foreign/new0") == keep ]]
echo 'PASS abandoned stage removed, unrelated directory retained'
