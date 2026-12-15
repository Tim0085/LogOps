# 从同一份指标表生成 CSV 和 Markdown。大文件的明细逐行输出，不拼成长字符串。
BEGIN {
    FS="\t"
    csv="summary.csv"; md="report.md"
    printf "\357\273\277metric,key,count,base\r\n" > csv
}
function quote(s) {
    if (s~/^[=+@-]/) s="'" s
    if (s~/[",]/) { gsub(/"/,"\"\"",s); return "\"" s "\"" }
    return s
}
function clean(s) {
    gsub(/&/,"\\&amp;",s); gsub(/</,"\\&lt;",s); gsub(/>/,"\\&gt;",s)
    gsub(/[|]/,"\\&#124;",s); gsub(/`/,"\\&#96;",s)
    gsub(/\[/,"\\&#91;",s); gsub(/\]/,"\\&#93;",s)
    return s
}
function row(metric,key,n,base) {printf "%s,%s,%d,%s\r\n",metric,quote(key),n,base > csv}
function pct(a,b) {return b ? sprintf("%.2f%%",100*a/b) : "—"}
function trace_summary(    r,ln,t,valid,stages,h,base,period_name,span,rows) {
    print "\n## 受管请求追踪\n" > md
    while ((r=getline ln < "trace.tsv")>0) {
        split(ln,t,"\t")
        if (t[1]=="counts") {
            valid=t[2]
            if (t[2]+t[3]+t[4]!=total) return 0
            print "有效追踪 " t[2] " 次，旧格式 " t[3] " 次，元数据异常 " t[4] " 次。\n" > md
            print "|观测结果|次数|\n|:---|---:|" > md
        } else if (t[1]=="stage") {
            stages+=t[3]
            print "|" t[2] "|" t[3] "|" > md
        } else if (t[1]=="time") {
            h=t[2]+0
            base=(h<0 ? total : hh[h])
            if (t[4]>base) return 0
            span[t[3]]=t[4] " / " base "，" (t[4] ? t[5] "–" t[6] : "暂无记录")
            if (t[3]!=3) continue
            if (!rows++) {
                print "\n耗时按有效读数 / 请求数列出，区间为最小值至最大值，单位为秒。多次尝试只统计入口总耗时。上游两项读数从同一起点累计，超时阶段需核对入口错误日志。\n" > md
                print "|时段|入口总耗时|上游连接|上游响应头|\n|:---|:---|:---|:---|" > md
            }
            period_name=(h<0 ? "合计" : sprintf("%02d 时",h))
            print "|" period_name "|" span[1] "|" span[2] "|" span[3] "|" > md
        }
    }
    close("trace.tsv")
    return r==0 && rows>0 && stages+0==valid
}
$1=="period" {lo=$2;hi=$3;read_n=$4;rejected=$5;outside=$6;next}
$1=="bin" {
    hour=int($2/6); stamp=sprintf("%02d:%02d",hour,10*($2%6))
    row("window_requests",stamp,$3,total)
    row("window_5xx",stamp,$4,$3)
    bin_sum+=$3; bin_err+=$4;next
}
$1=="focus" {
    h=$2+0
    text[h]=sprintf("%s %02d:%02d 至 %02d:%02d，%s 返回 %d 共 %d 次，同一窗口该地址共 %d 次请求（%s）。首条位于输入第 %d 行。",$3,h,10*($4%6),h,10*($4%6)+9,clean($5),$6,$7,$8,pct($7,$8),$9)
    if ($11>1) text[h]=text[h] sprintf("同日该小时内，这个地址有 %d 段各返回 %d 次 %d，最高占比为 %s（%d / %d）。",$11,$7,$6,pct($7,$12),$7,$12)
    if ($10>$11) text[h]=text[h] sprintf("另有 %d 组并列。",$10-$11)
    row("focus_" $6,$3 " " sprintf("%02d:%02d",h,10*($4%6)) " " $5,$7,$8); next
}
{
    row($1,$2,$3,$4)
    if ($1=="requests") total=$3
    if ($1=="unique_ip") unique=$3
    if ($1=="unknown_target") unknown=$3
    if ($1=="errors_5xx") errors=$3
    if ($1=="url") {u[++n]=$2;hits[n]=$3;urlerr[n]=$5}
    if ($1=="status") {codes[$2]=$3;ns+=$3; if ($2>=500) ne+=$3}
    if ($1=="hour_requests") {hh[$2+0]=$3;nh+=$3;if ($3>hh[busiest]) busiest=$2+0}
    if ($1=="hour_5xx") {he[$2+0]=$3;nherr+=$3;if ($3>he[worst]) worst=$2+0}
}
END {
    if (total!=ns+0 || total!=nh || total!=bin_sum || errors!=ne+0 || errors!=nherr || errors!=bin_err) {
        print "状态码、小时或十分钟汇总与总数不一致" > "/dev/stderr";exit 1
    }
    period=(lo=="" ? "无日期" : (lo==hi ? lo : lo " 至 " hi))
    print "# 课程网站访问日报 · " period "\n" > md
    print kind "　·　" coverage "　·　输入 SHA-256 `" hash "`\n" > md
    print "## 1. 总请求数\n\n" total " 次。读入 " read_n " 行，日期外 " outside " 行，格式异常 " rejected " 行。无请求目标 " unknown " 次。\n" > md
    print "## 2. 独立 IP 数\n\n" unique " 个。地址数不代表独立访问人数。\n" > md
    if (total) {
        for (i=0;i<24;i++) if (hh[i]==hh[busiest]) {
            peaks=peaks sep sprintf("%02d 时",i); sep="、"
        }
        if (total==hh[busiest]) printf "请求均在 %s。\n\n",peaks > md
        else printf "请求数最多的时段为 %s，%s%d 次。\n\n",peaks,(sep!="" && index(peaks,sep) ? "各 " : ""),hh[busiest] > md
    }
    if (errors) {
        for (i=0;i<24;i++) if (he[i]==he[worst]) {
            error_hours=error_hours joiner sprintf("%02d 时",i); joiner="、"; tied++
        }
        if (tied>1) printf "有 %d 个小时的 5xx 次数并列最多，分别为 %s，各 %d 次。\n\n",tied,error_hours,he[worst] > md
        else if (he[worst]==errors) printf "全部 %d 次 5xx 都在 %02d 时。\n\n",errors,worst > md
        else printf "5xx 次数最多的是 %02d 时，共 %d 次。\n\n",worst,he[worst] > md
        for (i=0;i<24;i++) if (he[i]==he[worst]) print text[i] "\n" > md
    }
    print "## 3. TOP " top " URL\n\n|排名|请求目标|请求数|5xx|\n|---:|:---|---:|---:|" > md
    for (i=1;i<=n;i++) print "|" i "|" clean(u[i]) "|" hits[i] "|" urlerr[i] "|" > md
    if (!n) print "\n没有可排名的请求目标。" > md
    print "\n## 4. 状态码分布\n\n|状态码|请求数|占比|\n|---:|---:|---:|" > md
    for (s=100;s<=599;s++) if (s in codes) print "|" s "|" codes[s] "|" pct(codes[s],total) "|" > md
    print "\n## 5. 5xx 明细\n\n共 " errors " 次" (total?"，占 " pct(errors,total):"") "。\n" > md
    if (errors) {
        print "|原始行号|日期|时间|状态码|方法|请求目标|" (managed?"请求号|连接及序号|总耗时（秒）|连接（秒）|响应头（秒）|阶段|":"") > md
        print "|---:|:---|:---|---:|:---|:---|" (managed?":---|:---|---:|---:|---:|:---|":"") > md
    }
    while ((ret=getline line < "errors.tsv")>0) {
        if (split(line,a,"\t")!=(managed?12:6)) {print "5xx 明细列数异常" > "/dev/stderr"; exit 1}
        count++
        more=(managed ? a[7] "|" a[8] "|" a[9] "|" a[10] "|" a[11] "|" a[12] "|" : "")
        print "|" a[1] "|" a[2] "|" a[3] "|" a[4] "|" clean(a[5]) "|" clean(a[6]) "|" more > md
    }
    if (ret<0 || count+0!=errors) {print "5xx 明细数与状态汇总不一致" > "/dev/stderr"; exit 1}
    if (!errors) print "没有记录到 5xx。" > md
    print "\n## 6. 按小时请求趋势\n\n|小时|请求数|5xx|5xx 占比|\n|---:|---:|---:|---:|" > md
    for (i=0;i<24;i++) printf "|%02d|%d|%d|%s|\n",i,hh[i],he[i],pct(he[i],hh[i]) > md
    print "\n分时统计按日志本地小时汇总。多日文件可用 `--date` 单独复查某一天。请求量并列时列出全部高峰小时，5xx 明细定位优先选较早时段。URL 同次数按字节序排列。" > md
    if (managed && !trace_summary()) {print "追踪汇总与请求数不一致" > "/dev/stderr"; exit 1}
}
