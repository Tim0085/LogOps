# 读 Nginx Combined。请求中的引号界定请求段，响应码不靠猜 UA 或字节数获取。
BEGIN {
    OFS="\t"
    split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec",months," ")
    for (i=1;i<=12;i++) month[months[i]]=i
    split("31 28 31 30 31 30 31 31 30 31 30 31",days," ")
    if (managed) stages=split("已收到上游响应头 入口拒绝候选 连接阶段候选 等待响应头阶段候选 多次尝试 阶段待核实",stage_name," ")
}
function reject() {
    if (++bad<=3) print "第 " NR " 行不是受支持的访问日志" > "/dev/stderr"
}
function date_ok(y,m,d,limit) {
    limit=days[m]
    if (m==2 && (y%400==0 || (y%4==0 && y%100!=0))) limit++
    return y>=1 && d>=1 && d<=limit
}
function seconds(s) {
    return s ~ /^[0-9]+[.][0-9][0-9][0-9]$/
}
function upstream_ok(s,    list,i,n) {
    n=split(s,list,/ *[,:] */)
    for (i=1;i<=n;i++) if (list[i]!="-" && !seconds(list[i])) return 0
    return n>0
}
# 仅解析本站占用的末尾引号字段。完整验证后再写入当前行的值。
function parse_trace(t,    payload,p) {
    if (!match(t,/^ [0-9]+ ([0-9]+|-) "-" "LogOpsTrace\//)) return "旧格式"
    payload=substr(t,RLENGTH+1,length(t)-RLENGTH-1)
    if (split(payload,p,";")!=6 || p[1]!="1" ||
        length(p[2])!=35 || p[2]!~/^id=[[:xdigit:]]+$/ ||
        p[3]!~/^c=[0-9]+[.][0-9]+$/ || p[4]!~/^rt=/ || !seconds(substr(p[4],4)) ||
        p[5]!~/^ct=/ || !upstream_ok(substr(p[5],4)) ||
        p[6]!~/^ht=/ || !upstream_ok(substr(p[6],4))) return "元数据异常"
    rid=substr(p[2],4); conn=substr(p[3],3)
    rt=substr(p[4],4); ct=substr(p[5],4); ht=substr(p[6],4)
    return ""
}
# 只记录可观测的进度。超时阶段还需用同一窗口的入口错误日志核对。
function stage_for_request() {
    if (ct~/[,:]/ || ht~/[,:]/) return 5
    if (code==499 || (ct!="-" && ct+0>rt+0) ||
        (ht!="-" && (ct=="-" || ht+0<ct+0 || ht+0>rt+0))) return 6
    if (ht!="-") return 1
    if (code==413 && ct=="-") return 2
    if (code==504) return (ct=="-" ? 3 : 4)
    return 6
}
function timing(hour,field,s,    k) {
    if (s=="-") return
    k=hour SUBSEP field
    if (!samples[k] || s+0<low[k]) low[k]=s+0
    if (!samples[k] || s+0>high[k]) high[k]=s+0
    samples[k]++
}
function trace_row(    stage) {
    note=parse_trace(tail)
    if (note=="旧格式") {legacy++; return}
    if (note!="") {invalid_trace++; return}
    traced++
    stage=stage_for_request()
    note=stage_name[stage]; stage_count[stage]++
    timing(h,1,rt); timing(-1,1,rt)
    if (stage!=5) {
        timing(h,2,ct); timing(-1,2,ct)
        timing(h,3,ht); timing(-1,3,ht)
    }
}
# 私有汇总只占用合计和 24 小时的固定空间，不进入 CSV 指标表。
function write_trace(    hour,i,k) {
    print "counts",traced+0,legacy+0,invalid_trace+0 > "trace.tsv"
    for (i=1;i<=stages;i++) print "stage",stage_name[i],stage_count[i]+0 > "trace.tsv"
    for (hour=-1;hour<24;hour++) if (hour<0 || by_hour[hour]) {
        for (i=1;i<=3;i++) {
            k=hour SUBSEP i
            printf "time\t%d\t%d\t%d\t%.3f\t%.3f\n",hour,i,samples[k]+0,low[k]+0,high[k]+0 > "trace.tsv"
        }
    }
}
{
    if (managed) rid=conn=rt=ct=ht=note="-"
    sub(/\r$/,"")
    if ($0 ~ /[[:cntrl:]]/ || $1=="" || $4 !~ /^\[[0-9][0-9]\/[A-Za-z]+\/[0-9][0-9][0-9][0-9]:[0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/ ||
        $5 !~ /^[+-][0-9][0-9][0-9][0-9]\]$/) { reject(); next }
    split(substr($4,2),dt,/[\/:]/)
    m=month[dt[2]]; h=dt[4]+0; minute=dt[5]+0
    if (!date_ok(dt[3]+0,m,dt[1]+0) || h>23 || minute>59 || dt[6]+0>59 ||
        substr($5,2,2)+0>23 || substr($5,4,2)+0>59) { reject(); next }
    day=sprintf("%04d-%02d-%02d",dt[3],m,dt[1])
    if (forceday!="" && day!=forceday) {wrong_day=1;next}
    # 用两个引号之间的内容，后面的 referer 和 UA 可以包含空格。
    first=index($0,"\"")
    rest=substr($0,first+1)
    last=index(rest,"\"")
    if (!first || !last || substr($0,first-2,2)!="] ") { reject(); next }
    request=substr(rest,1,last-1)
    tail=substr(rest,last+1)
    # Common 格式可省略最后两列。Combined 中两列必须同时存在且引号完整。
    if (tail !~ /^ [1-5][0-9][0-9] ([0-9]+|-)( "([^"\\]|\\.)*" "([^"\\]|\\.)*")?$/) { reject(); next }
    code=substr(tail,2,3)+0
    if (request=="-") {
        method="-"; url="-"
    } else {
        n=split(request,r," ")
        if (n!=3 || r[3] !~ /^HTTP\/[0-9]+([.][0-9]+)?$/ || r[2]=="") {
            if (code!=400 && code!=408) {reject(); next}
            method="-"; url="-"
        } else {
            method=r[1]; url=r[2]
            if (forceday!="" || managed) sub(/[?].*/,"",url)
        }
    }
    # 先核对整行，再分日期。时间戳有效但缺少响应码的记录仍是坏行。
    if (wanted!="" && day!=wanted) {outside++; next}
    if (managed) trace_row()
    if (method=="-") no_url++
    else visits[url]++
    if (!total || day<lo) lo=day
    if (!total || day>hi) hi=day
    total++
    ip[$1]=1; codes[code]++
    by_hour[h]++
    bin=h*6+int(minute/10)
    bin_total[bin]++
    # 分母始终是同一自然日、同一十分钟、同一请求目标的访问次数。
    key=day SUBSEP bin SUBSEP url
    exposure[key]++
    if (code>=500) {
        errors++; by_error[h]++; bin_error[bin]++; failed[url]++
        clock=dt[4] ":" dt[5] ":" dt[6]
        if (managed) print NR,day,clock,code,method,url,rid,conn,rt,ct,ht,note > "errors.tsv"
        else print NR,day,clock,code,method,url > "errors.tsv"
        group=key SUBSEP code
        hits[group]++
        if (!(group in eg)) eg[group]=NR
    }
}
END {
    if (bad && (!salvage || !total)) { print "共 " bad " 行格式异常，本次不替换报告。" > "/dev/stderr"; exit 1 }
    if (wrong_day) {
        print "采集日期与日文件名不一致，请检查日志与时区。" > "/dev/stderr"; exit 1
    }
    if (NR != total+bad+outside) {print "输入与分类行数不一致" > "/dev/stderr";exit 1}
    if (managed) {
        if (total+0!=traced+legacy+invalid_trace) {print "追踪分类与请求数不一致" > "/dev/stderr";exit 1}
        write_trace()
    }
    for (a in ip) ips++
    if (!total) lo=hi=wanted
    print "period",lo,hi,NR,bad+0,outside+0
    if (bad) {print "rejected_lines","all",bad,NR; print "警告：排除 " bad " 条畸形记录，仅供复查。" > "/dev/stderr"}
    print "requests","all",total+0,""
    print "unique_ip","all",ips+0,""
    print "errors_5xx","all",errors+0,total+0
    print "unknown_target","all",no_url+0,total+0
    for (s=100;s<600;s++) if (s in codes) print "status",s,codes[s],total
    for (h=0;h<24;h++) {
        print "hour_requests",sprintf("%02d",h),by_hour[h]+0,total+0
        print "hour_5xx",sprintf("%02d",h),by_error[h]+0,by_hour[h]+0
    }
    for (b=0;b<144;b++) print "bin",b,bin_total[b]+0,bin_error[b]+0
    for (u in visits) print visits[u],u,failed[u]+0 > "urls.tsv"
    # 同次数先选更早的时段，再按 URL 和状态码的字节序稳定排序。
    for (g in hits) {
        split(g,k,SUBSEP)
        h=int(k[2]/6)
        t=k[1] sprintf("%03d",k[2]) k[3] SUBSEP k[4]
        if (hits[g]>peak[h] || (hits[g]==peak[h] && t<rank[h])) {
            rank[h]=t; peak[h]=hits[g]; winner[h]=g
        }
    }
    # 同次数不一定同占比。另数同一天、同一地址、同状态码的并列窗口。
    for (g in hits) {
        split(g,k,SUBSEP)
        h=int(k[2]/6)
        if (hits[g]!=peak[h]) continue
        tied[h]++
        split(winner[h],best,SUBSEP)
        if (k[1]==best[1] && k[3]==best[3] && k[4]==best[4]) {
            same[h]++
            denom=exposure[k[1],k[2],k[3]]
            if (!least[h] || denom<least[h]) least[h]=denom
        }
    }
    for (h=0;h<24;h++) if (h in winner) {
        g=winner[h]; split(g,k,SUBSEP)
        print "focus",h,k[1],k[2],k[3],k[4],hits[g],exposure[k[1],k[2],k[3]],eg[g],tied[h],same[h],least[h]
    }
}
