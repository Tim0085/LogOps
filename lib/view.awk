# HTML 是报告的第三种输出。各视图复用相同指标、字体和导航，不需运行前端服务。
BEGIN { FS="\t"; max_req=1; max_err=1; peak=worst=0 }
$1=="period"       {begin=$2;ending=$3;lines=$4;bad=$5;outside=$6}
$1=="requests"     {requests=$3+0}
$1=="unique_ip"    {ips=$3+0}
$1=="errors_5xx"   {errors=$3+0}
$1=="status"       {codes[$2]=$3+0}
$1=="url"          {url[++nu]=$2; nurl[nu]=$3+0; eurl[nu]=$5+0}
$1=="hour_requests"{i=$2+0; traffic[i]=$3+0; if ($3>traffic[peak]) peak=i}
$1=="hour_5xx"     {i=$2+0; faults[i]=$3+0; if ($3>faults[worst]) worst=i}
$1=="bin"          {i=$2+0; req[i]=$3+0; err[i]=$4+0; if ($3>max_req) max_req=$3; if ($4>err[needle]) {max_err=$4; needle=i}}
$1=="focus"        {i=$2+0; date[i]=$3; block[i]=$4; path[i]=$5; code[i]=$6; hits[i]=$7; base[i]=$8; line[i]=$9; ties[i]=$10; same[i]=$11; least[i]=$12}
$1=="pair"         {requests=$2; errors=$3; ips=$4; hour_n=$5; hour_e=$6}
$1=="slot"         {i=$2; divisor[i]=$3; group[1,i]=$4; group[2,i]=$5}
$1=="day" || $1=="gap" {date[++nd]=$2; visits[nd]=$3; addresses[nd]=$4; issues[nd]=$5; note[nd]=$6; gap[nd]=($1=="gap")}
$1=="week" {days=$2; combined=$3; across=$4; failures=$5; skipped=$6}

function html(s) {
    gsub(/&/,"\\&amp;",s); gsub(/</,"\\&lt;",s); gsub(/>/,"\\&gt;",s)
    gsub(/"/,"\\&quot;",s); gsub(/'/,"\\&#39;",s); return s
}
# 仅给本页的固定 Shell / awk 示例着色。逐段转义，空格、引号和换行原样保留。
function command(s,    out,t,kind) {
    out="<pre><code>"
    while (match(s, /"[^"]*"|'[0-9]+p'|\/:[^/]*\/|\.\/daily\.sh|data\/[[:alnum:]_.\/-]+|--?[a-z]+|\$[0-9]+|[a-zA-Z_]+|[0-9]+/)) {
        out=out html(substr(s,1,RSTART-1))
        t=substr(s,RSTART,RLENGTH)
        s=substr(s,RSTART+RLENGTH)
        if (t~/^(sed|awk|gzip|echo|\.\/daily\.sh)$/) kind="cmd"
        else if (t~/^(for|in|do|done|END|if|next|print|split|int)$/) kind="kw"
        else if (t~/^(-|\$|"\$L")/) kind="arg"
        else if (t~/^[0-9]/) kind="num"
        else if (t~/^data\//) kind="path"
        else if (t~/^("|'|\/)/) kind="str"
        else kind=""
        out=out (kind ? "<span class='sh-" kind "'>" html(t) "</span>" : html(t))
    }
    return out html(s) "</code></pre>"
}
# 所有统计均已完成。实采页的焦点、TOP 与抽样共用同一张代号表。
function display_path(s) {
    if (view!="day" && view!="today") return s
    if (s=="-" || s~/^\/course\/(index|index\.html|syllabus|checklist\.txt|submit|not-found-demo|server-error-demo)?$/) return s
    if (!(s in alias_path)) alias_path[s]=sprintf("其他路径%02d",++alias_count)
    return alias_path[s]
}
function address(s) {
    s=html(display_path(s))
    if (length(s)>22) {
        gsub(/[/?]/,"&<wbr>",s)
        gsub(/&amp;/,"&<wbr>",s)
    }
    return s
}
function fmt(n,ans) {
    n=sprintf("%.0f",n)
    while (length(n)>3) {ans="," substr(n,length(n)-2) ans; n=substr(n,1,length(n)-3)}
    return n ans
}
function pct(n,d) {return d ? sprintf("%.2f%%",100*n/d) : "—"}
function hour(i) {return sprintf("%02d",i)}
function time_at(b) {return sprintf("%02d:%02d",int(b/6),10*(b%6))}
function read_style(f,ln,r) {
    while ((r=getline ln < f)>0) print ln
    if (r<0) { print "缺少样式文件 " f > "/dev/stderr"; exit 1 }
    close(f)
}
function icon(name,d) {
    if (name=="down") d="M12 3v12m-5-5 5 5 5-5M4 15v5h16v-5"
    if (name=="next") d="M3 12h17m-6-6 6 6-6 6"
    if (name=="corner") d="M6 18 18 6M6 6h12v12"
    if (name=="time") d="M5 4h14v16H5zM8 2v4m8-4v4M5 9h14"
    if (name=="arr") d="m7 10 5 5 5-5"
    if (name=="check") d="M4 12l5 5L20 6"
    return "<svg class='icon' viewBox='0 0 24 24' aria-hidden='true'><path d='" d "'/></svg>"
}
function nav(href,title,sel,subpage) {
    return "<a href='" href "'" (sel?" aria-current='page'":(subpage?" class='parent'":"")) ">" title "</a>"
}
function topbar(   active,localonly,links,button) {
    active=(view=="demo" || view=="spread")
    localonly=(view=="manual")
    prefix=(view=="compare"||view=="spread"||view=="day") ? "../../" : "../"
    print "<!doctype html><html lang='zh-CN'><head><meta charset='utf-8'>"
    print "<meta name='viewport' content='width=device-width,initial-scale=1'><meta name='color-scheme' content='light'>"
    print "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; style-src 'unsafe-inline'; font-src data:; img-src data:; base-uri 'none'; form-action 'none'\">"
    print "<link rel='icon' href='data:,'><title>" html(title) " · LogOps</title><style>"
    read_style(theme "/type.css"); read_style(theme "/sheet.css")
    print "</style></head><body class='" view "'><a class='skip' href='#main'>跳到正文</a>"
    print "<header><div class='wrap bar'><a class='logo' href='" (localonly?"#main":"/") "' aria-label='LogOps 首页'>"
    print "<svg viewBox='0 0 40 36' aria-hidden='true'><path d='M1 17h37v2H1zM5 15V9h3v6zm5 0V5h3v10zm5 0V1h3v14zm5 0V8h3v7zm5 0v-4h3v4zm5 0V4h3v11z'/><path fill='var(--red)' d='M5 21h3v3H5zm5 0h3v2h-3zm5 0h3v5h-3zm5 0h3v2h-3zm5 0h3v3h-3zm5 0h3v14h-3z'/></svg>LogOps</a>"
    if (!localonly) {
        print "<nav aria-label='主导航'>" nav(prefix "demo/index.html","示例日报",view=="demo") nav(prefix "demo/compare/index.html","对照实验",view=="compare",view=="spread") nav(prefix "archive/index.html","每日归档",view=="archive",view=="day") nav(prefix "today/index.html","今日预览",view=="today" || view=="waiting") "</nav>"
        print "<a class='course' href='" prefix "course/'>课程站 " icon("corner") "</a>"
    } else print "<span class='local'>本地报告</span>"
    if (active || localonly) {
        button=icon("down") "导出报告 " icon("arr")
        links="<a download href='summary.csv'>汇总数据 <small>CSV</small></a><a download href='report.md'>完整报告 <small>MD</small></a>"
        print "<div class='export modern'><button class='button' type='button' popovertarget='files'>" button "</button><div popover id='files'>" links "</div></div>"
        print "<details class='export fallback'><summary>" button "</summary><div>" links "</div></details>"
    } else if (view=="day") print "<a class='button' href='summary.csv' download title='账号 report，口令见部署目录 .env 中的 APP_PASSWORD'>" icon("down") "下载 CSV</a>"
    print "</div></header><main class='wrap' id='main'>"
}
function caption(    when,source) {
    when=(begin=="" ? "无日志日期" : (begin==ending ? begin : begin " 至 " ending))
    gsub(/-/,".",when)
    heading=title
    sub(/，/,"<span class='pause'>，</span><wbr>",heading)
    source=html(kind)
    if (view=="day") source="<a href='" prefix "archive/index.html'>返回每日归档</a>"
    if (view=="spread") source="分散组 · <a href='../compare/index.html'>返回对照实验</a>"
    print "<div class='edition'><h1>" heading "</h1><div class='stamp'><span>" source "</span><time>" when "</time></div></div>"
    print "<p class='deck'>"
    if (requests) {
        print "共 <b>" fmt(requests) "</b> 次请求，来自 <b>" fmt(ips) "</b> 个独立 IP。其中 <b>" fmt(errors) "</b> 次返回 5xx，占 <b>" pct(errors,requests) "</b>。"
    } else print "本次统计没有请求记录，5xx 占比留空。"
    if (view=="day" || view=="today") print " <span>" html(coverage) "</span>"
    print "</p>"
    if (view=="today") print "<p class='notice'>运行 <code>./daily.sh --preview</code> 更新快照，再刷新本页。</p>"
    if (view=="day") print "<p class='notice'>下载汇总表请用账号 <code>report</code>，口令见部署目录 <code>.env</code> 中的 <code>APP_PASSWORD</code>。</p>"
    if (bad) print "<p class='warn'>仅供复查。已排除 " bad " 条格式异常记录，所有比例仅计算有效记录。</p>"
}
# 共用一条从左到右的时间轴。两侧分别从 0 伸展，各柱表示十分钟的实际计数。
function tracks(    h,b,j,label) {
    print "<div class='trace'><div class='chart-meta'><h2>全天分布</h2><span>每柱 10 分钟</span></div>"
    print "<div class='axis'><span>请求数</span><span>每 10 分钟最高 " fmt(max_req) " 次</span></div><div class='track'>"
    if (peak_n==1) print "<span class='annotation " (peak>18?"near-end":peak<5?"near-start":"") "' style='left:" (peak+.5)*100/24 "%'>" hour(peak) " 时共 " fmt(traffic[peak]) " 次</span>"
    if (errors && antenna==1) print "<span class='annotation errtip " (needle<72?"forward":"") "' style='left:" (needle+.5)*100/144 "%'>" time_at(needle) " 起 10 分钟 · " fmt(max_err) " 次</span>"
    for (h=0;h<24;h++) {
        label=hour(h) " 时，" fmt(traffic[h]) " 次请求，" fmt(faults[h]) " 次 5xx"
        print "<label for='h" h "' class='tick t" h "' title='" label "'><span class='bars up'>"
        for (j=0;j<6;j++) {
            b=h*6+j
            printf "<i title='%s　%d 次请求' style='height:%.5f%%'%s></i>",time_at(b),req[b],100*req[b]/max_req,(req[b]?" class='nonzero'":"")
        }
        print "</span><span class='ticktext'>" hour(h) "</span><span class='bars below'>"
        for (j=0;j<6;j++) {
            b=h*6+j
            printf "<i title='%s　%d 次 5xx' style='height:%.5f%%'%s></i>",time_at(b),err[b],100*err[b]/max_err,(err[b]?" class='nonzero'":"")
        }
        print "</span></label>"
    }
    print "</div><div class='axis" (errors?" error":" zero") "'><span>5xx 响应</span><span>" (errors ? "每 10 分钟最高 " fmt(max_err) " 次" : "共 0 次") "</span></div>"
    print "<div class='footline'><span>点选小时，查看十分钟明细</span><a href='#hours'>完整小时表 " icon("arr") "</a></div>"
    print "<details class='choose'><summary>选择小时 <span class='picked'></span>" icon("arr") "</summary><div>"
    for (j=0;j<24;j++) print "<label for='h" j "' class='t" j "'>" hour(j) "</label>"
    print "</div></details></div>"
}
function detail(h,   j,b,tip,source,cmd) {
    print "<article class='piece p" h "'><div class='chart-meta'><h2>" hour(h) ":00 – " hour(h) ":59</h2><span>小时明细</span></div>"
    print "<p class='sumline'>本小时 " fmt(traffic[h]) " 次请求 <span" (faults[h]?" class='error'":"") ">" fmt(faults[h]) " 次 5xx</span> " pct(faults[h],traffic[h]) "</p>"
    print "<table class='slice'><thead><tr><th>时段起点</th><th>全站请求</th><th>5xx</th><th>全站占比</th></tr></thead><tbody>"
    for (j=0;j<6;j++) {
        b=6*h+j
        print "<tr" ((hits[h] && ties[h]==1 && b==block[h])?" class='mark'":"") "><td>" time_at(b) "</td><td>" fmt(req[b]) "</td><td>" fmt(err[b]) "</td><td>" pct(err[b],req[b]) "</td></tr>"
    }
    print "</tbody></table>"
    if (hits[h]) {
        b=block[h]
        tip=(begin==ending?"":date[h] " ") time_at(b) "–" hour(h) ":" hour((b%6)*10+9)
        print "<p class='leadpath'><strong>" tip "</strong> <code>" address(path[h]) "</code></p>"
        if (same[h]>1) {
            print "<p class='why'>该地址有 " same[h] " 段各出现 <b>" fmt(hits[h]) "</b> 次 <b>" code[h] "</b>。首段占 " pct(hits[h],base[h]) "（" fmt(hits[h]) "/" fmt(base[h]) "）" (base[h]!=least[h]?"，最高占 " pct(hits[h],least[h]) "（" fmt(hits[h]) "/" fmt(least[h]) "）":"") "。</p>"
        } else {
            print "<p class='why'>仅看该地址，" fmt(base[h]) " 次请求中有 <b>" fmt(hits[h]) "</b> 次返回 <b>" code[h] "</b>，占 " pct(hits[h],base[h]) "。" (ties[h]>1?"另有 " (ties[h]-1) " 组并列。":"") "</p>"
        }
        print "<details class='proof'><summary>核对原始记录 <span>第 " line[h] " 行起</span></summary>"
        source=""
        if (sample!="") source="data/samples/" sample ".log"
        else if (view=="today" || view=="day") source="data/logs/access-" date[h] ".log"
        cmd="sed -n '" line[h] "p' "
        if (source!="") cmd=cmd source
        else if (gz) cmd="gzip -dc -- \"$L\" | " cmd
        else cmd=cmd "\"$L\""
        print "<p>这组 " code[h] " 占全部 5xx 的 <span class='share'>" pct(hits[h],errors) "（" fmt(hits[h]) " / " fmt(errors) "）。</span></p>"
        print "<p>" (source!=""?"在项目目录查看第一条记录。":"将输入文件路径赋给变量 L，查看第一条记录。") "</p>"
        print command(cmd)
        if ((view=="demo" || view=="spread") && h==20) {
            print "<p>复算 20:00–20:09 的 502 次数和提交总数。</p>"
            print command("awk '$7==\"/course/submit\" && $4~/:20:0[0-9]:/ {n++; if ($9==502) e++} END {print e+0,n+0}' " source)
        }
        print "</details>"
        if ((view=="demo" || view=="spread") && h==20) print "<a class='experiment' href='" prefix "demo/compare/index.html'>比较这 420 次 502 的两种分布 " icon("next") "</a>"
    } else print "<p class='quiet'>" (traffic[h] ? "这段时间未记录到 5xx 响应。" : "此小时没有访问记录，比例留空。") "</p>"
    print "</article>"
}
function dashboards(   h,choice) {
    choice=errors?worst:peak
    if (errors && worst_n>1) for (h=0;h<24;h++)
        if (faults[h]==faults[worst] && hits[h]>hits[choice]) choice=h
    print "<section class='scope' aria-label='逐小时查看请求和错误'><style>"
    for (h=0;h<24;h++) {
        print "#h" h ":checked~.trace .t" h "{background:var(--pick)}#h" h ":checked~.trace .t" h " .ticktext{color:white;background:var(--ink)}"
        print "#h" h ":checked~.trace .choose .t" h "{color:white;background:var(--ink)}"
        print "#h" h ":checked~.trace .picked::after{content:'" hour(h) " 时 · " fmt(traffic[h]) " 次" (faults[h]?" · " fmt(faults[h]) " 次 5xx":"") "'}"
        print "@media(max-width:820px){#h" h ":checked~.trace .t" h " .ticktext{font-size:.61rem}}"
        print "@media(max-width:380px){#h" h ":checked~.trace .t" h " .ticktext{font-size:.55rem}}"
        print "#h" h ":focus-visible~.trace .t" h "{outline:2px solid var(--hot)}#h" h ":checked~.lens .p" h "{display:block}"
    }
    print "</style>"
    for (h=0;h<24;h++) print "<input class='sr' type='radio' name='hour' aria-label='" hour(h) " 时，" traffic[h] " 次请求，" faults[h] " 次 5xx' id='h" h "'" (h==choice?" checked":"") ">"
    tracks()
    print "<div class='lens' aria-live='polite'>"
    for (h=0;h<24;h++) detail(h)
    print "</div></section>"
}
function tables(   i,s,m) {
    print "<div class='lists'><section><div class='chart-meta'><h2>访问最多的页面</h2><span>" (nu?"前 " nu " 个地址":"无请求目标") "</span></div>"
    if (nu) print "<table class='urls'><thead><tr><th>请求目标</th><th>请求数</th><th>5xx</th><th>5xx 占比</th></tr></thead><tbody>"
    for (i=1;i<=nu;i++) {
        print "<tr><td><span class='rank'>" hour(i) "</span><code>" address(url[i]) "</code><i style='width:" sprintf("%.2f",100*nurl[i]/nurl[1]) "%'></i></td><td>" fmt(nurl[i]) "</td><td>" fmt(eurl[i]) "</td><td>" pct(eurl[i],nurl[i]) "</td></tr>"
    }
    if (nu) print "</tbody></table>"
    else print "<p class='quiet'>日志没有给出请求地址，仍可查看响应状态。</p>"
    print "</section><section><div class='chart-meta'><h2>响应状态</h2><span>按原始状态码统计</span></div><table><thead><tr><th>状态码</th><th>次数</th><th>占比</th></tr></thead><tbody>"
    for (s=100;s<=599;s++) if (s in codes) {
        m=(s>=500?"服务端错误":(s>=400?"客户端错误":(s>=300?"重定向":(s>=200?"成功":"信息"))))
        print "<tr><td><strong" (s>=500?" class='error'":"") ">" s "</strong> <small>" m "</small></td><td>" fmt(codes[s]) "</td><td>" pct(codes[s],requests) "</td></tr>"
    }
    print "</tbody></table>"
    print "</section></div>"
    if (errors) samples()
    print "<section><details class='hourtab'><summary>完整小时表 " icon("arr") "</summary><table id='hours'><thead><tr><th>时段</th><th>请求数</th><th>5xx</th><th>占比</th></tr></thead><tbody>"
    for (i=0;i<24;i++) print "<tr><td>" hour(i) " 时</td><td>" fmt(traffic[i]) "</td><td>" fmt(faults[i]) "</td><td>" pct(faults[i],traffic[i]) "</td></tr>"
    print "</tbody></table></details></section>"
}
function details_note() {
    print "<details class='hourtab'><summary>统计口径与输入校验 " icon("arr") "</summary>"
    print "<p>按日志本地时间分组，每小时分六段，包含起点、不含终点。请求数与 5xx 使用独立刻度。IP 按原文去重，同一人可能使用多个地址。</p>"
    if (errors) print "<p>同一天、同一十分钟内，地址与错误码都相同的记录算一组。先选 5xx 最多的小时，若有并列，先看其中单组次数最多的一小时，再按时间先后选择。小时内多组并列时列出最早一组。</p>"
    print "<p>读取 " fmt(lines) " 行，所选范围内 " fmt(requests) " 行，日期外 " fmt(outside) " 行，格式异常 " fmt(bad) " 行。统计表保留每次请求，极小的非零错误用细线标记。状态码、小时与十分钟分组已分别核对总量。</p>"
    print "<p>输入 SHA-256</p><code>" hash "</code></details>"
}
function samples(    example,x,k,seen,got) {
    print "<details class='hourtab'><summary>5xx 记录抽样 · 共 " fmt(errors) " 条 " icon("arr") "</summary>"
    print "<p>各小时、各状态码首条记录，最多 48 条。行号按原始文本计，压缩文件先解压。不显示 IP。</p>"
    print "<table class='records'><thead><tr><th>原行号</th><th>时间</th><th>状态码</th><th>请求目标</th></tr></thead><tbody>"
    while ((getline example < "errors.tsv")>0) {
        split(example,x,"\t")
        k=x[2] substr(x[3],1,2) x[4]
        if (seen[k]++) continue
        print "<tr><td>" x[1] "</td><td>" (begin!=ending?x[2] " ":"") x[3] "</td><td class='error'>" x[4] "</td><td><code>" html(display_path(x[6])) "</code></td></tr>"
        if (++got>=48) break
    }
    close("errors.tsv")
    print "</tbody></table></details>"
}
function compare(    a,j,maxn,maxp,c,r,txt) {
    print "<div class='edition'><h1>相同的小时报表<span class='pause'>，</span><wbr>不同的错误分布</h1><div class='stamp'><span>合成样例 · 对照实验</span><time>2026.11.16</time></div></div>"
    print "<p class='deck'>两组各 " fmt(requests) " 次请求、" fmt(ips) " 个独立 IP。20 时均有 " fmt(hour_n) " 次请求，其中 " fmt(hour_e) " 次返回 5xx，占 " pct(hour_e,hour_n) "。</p>"
    print "<section class='comparepanel'><input id='count' class='sr' type='radio' name='measure' checked><input class='sr' id='rate' type='radio' name='measure'>"
    print "<div class='chart-meta'><div><h2>提交页的一个小时</h2><code>/course/submit</code></div><div class='switch'><label for='count'>502 次数</label><label for='rate'>502 比例</label></div></div>"
    for (a=1;a<=2;a++) for(j=0;j<6;j++) {
        c=group[a,j];r=c/divisor[j]
        if (c>maxn) maxn=c
        if (r>maxp) maxp=r
    }
    print "<p class='print-measure'><span class='freq'>每十分钟的 502 次数</span><span class='ratio'>502 次数占该时段提交总量的比例</span></p><div class='twins'>"
    for (a=1;a<=2;a++) {
        print "<section><h3>" (a==1?"集中组":"分散组") "</h3><div class='bars6'>"
        for(j=0;j<6;j++) {
            c=group[a,j];r=c/divisor[j]
            print "<div><i style='--n:" 100*c/maxn "%;--p:" 100*r/maxp "%'><b class='freq'>" c "</b><b class='ratio'>" pct(c,divisor[j]) "<small>" c "/" divisor[j] "</small></b></i><span>20:" hour(j*10) "</span></div>"
        }
        print "</div><div class='denoms'>"
        for(j=0;j<6;j++)print "<span><i style='height:" 1.25*divisor[j]/divisor[0] "rem'></i>" fmt(divisor[j]) "</span>"
        print "</div><p class='baseinfo'>每段提交请求数</p>"
        print "<a href='" (a==1?"../index.html":"../spread/index.html") "'>打开" (a==1?"集中":"分散") "组日报 " icon("next") "</a></section>"
    }
    print "</div></section>"
    print "<section class='finding'><h2>同为 70 次<span class='pause'>，</span><wbr>为何占比是原来的 5 倍？</h2>"
    print "<p>分散组每段都有 70 次 502。前十分钟为 <b>70 / 3,000 = 2.33%</b>。20:10 之后，提交量减少 80%，每段变成 <b>70 / 600 = 11.67%</b>。集中组的 420 次 502 则全在前十分钟，占该段提交量的 14.00%。</p>"
    print "<p>两组的请求时间、地址、IP、状态码总量和每小时统计都相同。缩短观察窗口，可以看清错误持续了多久。访问日志本身无法解释故障原因。</p></section>"
    print "<details class='hourtab'><summary>核对六个时间窗口 " icon("arr") "</summary><table><thead><tr><th>起点</th><th>请求数</th><th>集中组</th><th>分散组</th></tr></thead><tbody>"
    for (j=0;j<6;j++) print "<tr><td>20:" hour(j*10) "</td><td>" divisor[j] "</td><td>" group[1,j] " / " pct(group[1,j],divisor[j]) "</td><td>" group[2,j] " / " pct(group[2,j],divisor[j]) "</td></tr>"
    print "</tbody></table><p>在项目目录执行，依次读出两组每段的起始分钟、502 次数与提交总量。</p>"
    print command("for L in data/samples/access.log data/samples/access-spread.log; do\n  echo \"$L\"\n  awk '$7==\"/course/submit\" {split($4,a,\":\"); if(a[2]!=20) next; b=int(a[3]/10); n[b]++; if ($9==502) e[b]++} END {for (b=0;b<6;b++) print b*10,e[b]+0,n[b]+0}' \"$L\"\ndone")
    print "</details>"
}
function archive(    j) {
    print "<div class='edition'><h1>每日归档</h1><div class='stamp'><span>课程站实采</span><time>" current "</time></div></div>"
    if (gap[1]) print "<p class='warn'>" date[1] " 的日报待核对。" (available?"可查看下方其他日期的完整日报。":"近七日暂无可核对的完整日报。") "</p>"
    if (days>=2) {
        if (combined) print "<p class='deck'>近七日可核对的 <b>" days "</b> 份日报共 <b>" fmt(combined) "</b> 次请求。跨日去重后有 <b>" fmt(across) "</b> 个独立 IP，<b>" fmt(failures) "</b> 次返回 5xx，占 <b>" pct(failures,combined) "</b>。</p>"
        else print "<p class='deck'>近七日可核对的 <b>" days "</b> 份日报均未记录到请求。</p>"
        print "<p class='calendar-note'>只统计已归档的请求，跨日出现的同一地址只计一次。" (skipped ? "另有 " skipped " 天资料不全，未计入汇总。" : "") "</p>"
    } else if (nd) print "<p class='deck'>按北京时间列出最近七个已结束的自然日。缺档和零请求分开标记。</p>"
    if (!nd) {
        print "<section class='empty'><h2>还没有结束的采集日</h2><p>首次部署后，从下一个自然日开始汇总。可以先在课程站留下请求，再由管理员生成今日预览。</p>"
        print "<a href='../demo/index.html'>查看教学样例 " icon("next") "</a></section>"
    } else {
        for (j=1;j<=nd;j++) {
            if (gap[j]) print "<div class='dayrow warn'><strong>" date[j] "</strong><span>" html(visits[j]) "</span></div>"
            else print "<a class='dayrow' href='../days/" date[j] "/index.html'><strong>" date[j] "</strong><span>" fmt(visits[j]) " 次请求</span><span>" fmt(addresses[j]) " 个 IP</span><span>" fmt(issues[j]) " 次 5xx</span><span>" html(note[j]) "</span>" icon("next") "</a>"
        }
    }
}
function waiting() {
    print "<div class='edition'><h1>今日预览</h1><div class='stamp'><span>课程站实采</span><time>" current "</time></div></div>"
    print "<section class='empty'><h2>等待第一份快照</h2><p>在课程站访问或提交一次，然后在部署目录运行下列命令。预览只读当天日志，不会更改昨日归档。</p>"
    print command("./daily.sh --preview")
    print "<a href='../course/'>前往课程站 " icon("corner") "</a></section>"
}
function peak_name(which,other,n,metric) {
    if (n==1) return hour(which) " 时" metric "最多"
    if (n==2) return hour(which) " 时和 " hour(other) " 时" metric "并列最多"
    return n " 个小时的" metric "并列最多"
}
END {
    gsub(/-/,".",current)
    for (i=1;i<=nd;i++) if (!gap[i]) available++
    for (i=0;i<24;i++) {
        if (traffic[i]) active_hours++
        if (traffic[i]==traffic[peak]) { peak_n++;other_peak=i }
        if (faults[i]==faults[worst]) { worst_n++;other_worst=i }
    }
    for (i=0;i<144;i++) if (err[i]==max_err) antenna++
    if (view=="compare") title="对照实验"
    else if (view=="archive") title="每日归档"
    else if (view=="waiting") title="今日预览"
    else if (!requests) title="当前范围没有请求"
    else if (active_hours==1) title="请求均在 " hour(peak) " 时，" (errors?"含 " fmt(errors) " 次 5xx":"无 5xx")
    else if (!errors) title=peak_name(peak,other_peak,peak_n,"请求") "，未发现 5xx 响应"
    else if (errors==faults[worst]) title=peak_name(peak,other_peak,peak_n,"请求") "，" (errors==1?hour(worst) " 时有 1 次 5xx":"5xx 均在 " hour(worst) " 时")
    else if (peak_n==2 && worst_n==2 && peak==worst && other_peak==other_worst) title=hour(peak) " 时与 " hour(other_peak) " 时的请求和 5xx 均并列最多"
    else if (peak_n>1 || worst_n>1) title=peak_name(peak,other_peak,peak_n,"请求") "，" peak_name(worst,other_worst,worst_n," 5xx ")
    else if (worst==peak) title=hour(peak) " 时的请求和 5xx 都最多"
    else title=hour(peak) " 时请求最多，" hour(worst) " 时 5xx 最多"
    topbar()
    if (view=="compare") compare()
    else if (view=="archive") archive()
    else if (view=="waiting") waiting()
    else {
        caption()
        if (requests) { dashboards(); tables() }
        else print "<section class='empty'><h2>" (lines?"所选日期没有匹配记录":"日志文件为空") "</h2><p>" (lines?"请核对筛选日期与日志中的日期。":"文件可以读取，尚未写入访问记录。") "</p></section>"
        details_note()
    }
    print "</main><footer class='wrap'><span>LogOps　课程网站访问分析</span><span>" (view=="manual"?"日志本地时间":"UTC+8") "</span></footer></body></html>"
}
