# shellcheck shell=bash
# 调用方持有输出目录锁或实例锁。每个目标在本目录暂存，跨挂载点只复制、不直接移动。
# 事务清单只记录新旧摘要，恢复时的文件名始终取自程序固定列表。
publication_hash() {
    local sum
    [[ -f $1 && ! -L $1 ]] || return 1
    sum=$(sha256sum < "$1") || return 1
    printf '%s\n' "${sum%% *}"
}

# 仅处理本工具创建、且从未进入提交或已提交的暂存区。未知文件和陌生目录原样保留。
publication_sweep() {
    local root=$1 area proof stamp
    [[ -d $root && ! -L $root ]] || return 1
    for area in "$root"/.publish.????????; do
        [[ -d $area && ! -L $area && -O $area && ${area##*/} =~ ^\.publish\.[a-zA-Z0-9]{8}$ ]] || continue
        proof=$area/.owner
        [[ -f $proof && ! -L $proof && -O $proof ]] || continue
        stamp=$(stat -c '%d:%i' "$area") || return 1
        [[ $(<"$proof") == "logops ${area##*/} $stamp" ]] || continue
        rm -f -- "$area"/{new,old}{0..5} "$area"/{plan,marker,sums} || return 1
        rm -- "$proof" || return 1
        rmdir -- "$area" 2>/dev/null || echo "保留暂存区内的其他文件 $area" >&2
    done
}
publication_mark() {
    local stamp
    stamp=$(stat -c '%d:%i' "$1") || return 1
    printf 'logops %s %s\n' "${1##*/}" "$stamp" > "$1/.owner"
}

publication_cleanup() {
    local i
    for i in "${!targets[@]}"; do
        rm -f -- "${stages[i]}/new$i" "${stages[i]}/old$i" || return 1
    done
    rm -f -- "$stage/plan" "$stage/marker" "$stage/sums" || return 1
    if [[ -n $web ]]; then
        rm -f -- "$web/$tag/.owner" || return 1
        rmdir -- "$web/$tag" || return 1
    fi
    rm -f -- "$stage/.owner" || return 1
    rmdir -- "$stage"
}

# 先核实整组仍可恢复，再逐个还原。中途再次退出时，已恢复的文件无需第二份备份。
publication_restore() {
    local i path actual before after checksum
    local -a rows saved
    [[ -f $marker && ! -L $marker && -O $marker ]] || return 1
    read -r tag checksum < "$marker" || return 1
    [[ $tag =~ ^\.publish\.[a-zA-Z0-9]{8}$ && $checksum =~ ^[a-f0-9]{64}$ ]] || return 1
    stage=$base/$tag
    [[ -d $stage && ! -L $stage && -O $stage && $marker -ef $stage/marker ]] || return 1
    [[ $(publication_hash "$stage/plan") == "$checksum" ]] || return 1
    mapfile -t rows < "$stage/plan" || return 1
    (( ${#rows[@]} == ${#targets[@]} )) || return 1
    for i in "${!targets[@]}"; do
        path=${targets[i]}
        stages[i]=${path%/*}/$tag
        [[ -d ${stages[i]} && ! -L ${stages[i]} && -O ${stages[i]} ]] || return 1
        read -r before after <<< "${rows[i]}" || return 1
        [[ $before =~ ^(-|[a-f0-9]{64})$ && $after =~ ^[a-f0-9]{64}$ ]] || return 1
        actual=-
        if [[ -e $path ]]; then actual=$(publication_hash "$path") || return 1; fi
        [[ ! -L $path ]] || return 1
        if [[ $actual == "$before" ]]; then continue; fi
        [[ $actual == "$after" || $actual == - ]] || return 1
        if [[ $before != - ]]; then
            [[ $(publication_hash "${stages[i]}/old$i") == "$before" ]] || return 1
        fi
        saved[i]=$before
    done
    for i in "${!saved[@]}"; do
        path=${targets[i]}
        if [[ ${saved[i]} == - ]]; then
            rm -f -- "$path" || return 1
        else
            mv -fT -- "${stages[i]}/old$i" "$path" || return 1
            [[ $(publication_hash "$path") == "${saved[i]}" ]] || return 1
        fi
    done
    rm -- "$marker" || return 1
    publication_cleanup || echo "已还原，暂存目录需检查 $stage" >&2
}

publication_write() {
    local i old file
    local -a next
    if [[ -n $web ]]; then
        cmp -s "$input_dir/summary.csv" "$input_dir/export.csv" || return 1
        for file in report.md summary.csv export.csv index.html status.tsv; do
            publication_hash "$input_dir/$file" || return 1
        done > "$stage/sums" || return 1
    fi
    for i in "${!targets[@]}"; do
        file=${sources[i]}
        [[ -s $file && -f $file && ! -L $file ]] || return 1
        cp -p -- "$file" "${stages[i]}/new$i" || return 1
        if [[ -n $web && ${targets[i]} == "$base/"* ]]; then chmod 600 "${stages[i]}/new$i" || return 1; fi
        next[i]=$(publication_hash "$file") || return 1
        [[ $(publication_hash "${stages[i]}/new$i") == "${next[i]}" ]] || return 1
        old=-
        file=${targets[i]}
        if [[ -e $file ]]; then
            old=$(publication_hash "$file") || return 1
            cp -p -- "$file" "${stages[i]}/old$i" || return 1
            [[ $(publication_hash "${stages[i]}/old$i") == "$old" ]] || return 1
        fi
        printf '%s %s\n' "$old" "${next[i]}" >> "$stage/plan" || return 1
    done
    # 硬链接原子创建标记，不能覆盖陌生文件。解除标记前一律视为未完成。
    local checksum
    checksum=$(publication_hash "$stage/plan") || return 1
    printf '%s %s\n' "$tag" "$checksum" > "$stage/marker" || return 1
    ln -T -- "$stage/marker" "$marker" || return 1
    for i in "${!targets[@]}"; do
        file=${targets[i]}
        [[ ! -L $file ]] || return 1
        mv -fT -- "${stages[i]}/new$i" "$file" || return 1
        [[ $(publication_hash "$file") == "${next[i]}" ]] || return 1
    done
    rm -- "$marker"
}

# 参数为私有目录、公开目录（手工报告传空）、候选目录。省略候选目录时只恢复。
publication() {
    local base=$1 web=$2 input_dir=${3-} marker=$1/.publishing tag stage i file
    local -a targets=("$1/report.md" "$1/summary.csv") stages
    local -a sources=("$input_dir/report.md" "$input_dir/summary.csv")
    [[ -d $base && ! -L $base ]] || return 1
    if [[ -n $web ]]; then
        [[ -d $web && ! -L $web && ! $web -ef $base ]] || return 1
        targets+=("$web/summary.csv" "$web/index.html" "$base/.published.sha256" "$base/status.tsv")
        sources+=("$input_dir/export.csv" "$input_dir/index.html")
    else
        targets+=("$base/index.html")
        sources+=("$input_dir/index.html")
    fi
    for file in "${targets[@]}"; do
        [[ ! -L $file && ( ! -e $file || -f $file ) ]] || return 1
    done
    if [[ -e $marker || -L $marker ]]; then
        publication_restore || { echo "上次发布未完成，保留现场 $marker" >&2; return 1; }
        echo "已恢复上次发布前的文件 $base" >&2
    fi
    publication_sweep "$base" || return 1
    if [[ -n $web ]]; then publication_sweep "$web" || return 1; fi
    [[ -n $input_dir ]] || return 0
    stage=$(mktemp -d "$base/.publish.XXXXXXXX") || return 1
    tag=${stage##*/}
    if [[ -n $web ]]; then
        (umask 077; mkdir -- "$web/$tag") || { rmdir -- "$stage"; return 1; }
        sources+=("$stage/sums" "$input_dir/status.tsv")
    fi
    publication_mark "$stage" || return 1
    if [[ -n $web ]]; then publication_mark "$web/$tag" || return 1; fi
    for i in "${!targets[@]}"; do stages[i]=${targets[i]%/*}/$tag; done
    if publication_write; then
        publication_cleanup || echo "报告已提交，暂存目录需检查 $stage" >&2
        return 0
    fi
    if [[ -e $marker || -L $marker ]]; then
        publication_restore || echo "发布恢复未完成，保留现场 $marker" >&2
    else
        publication_cleanup || echo "暂存目录需检查 $stage" >&2
    fi
    return 1
}
