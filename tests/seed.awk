# 固定 100 000 条访问。加 -v pattern=spread 可将同样的 420 条 502 分散到六段。
# 两种输入的 IP、时间、方法、URL、字节数都相同，只移动错误响应的位置。
function post_error(n, quota, total) {
    return int(n * quota / total) != int((n-1) * quota / total)
}
BEGIN {
    if (pattern != "" && pattern != "burst" && pattern != "spread") exit 2
    split("500 300 200 100 100 300 800 2200 6000 8500 18000 7000 3500 3500 5500 5300 5000 4500 3500 4500 12000 5000 2500 1200", hourly, " ")
    split("192.0.2 198.51.100 203.0.113", net, " ")
    split("index index index index index lessons lessons lessons lessons files files files timetable timetable login notice lab teachers faq archive", pages, " ")
    for (h=0; h<24; h++) {
        n=hourly[h+1]
        quota=(h==10 ? 18 : (h<15 ? 5 : 4))
        for (j=1; j<=n; j++) {
            k=i%537
            ip=net[int(k/200)+1] "." (1+k%200)
            page=pages[i%20+1]
            i++
            status=(i%41==0 ? 404 : (i%23==0 ? 302 : 200))
            if (h!=20) {
                # 保持每小时总量，用连续的分段时间刻度避免所有分钟等高。
                u=(j-1)/n
                t=int(3600*(u+0.042*sin(6.2831853*u+0.8*h)-0.042*sin(0.8*h)))
                if (post_error(++outside,1820,88000)) page="submit"
                if (post_error(j,quota,n)) status=500
            } else {
                # 20 时先安排 3600 条请求，其中 3000 次提交；随后每十分钟 600 次提交。
                if (j<=3600) {
                    t=int((j-1)/6)
                    is_submit=(j%6!=0)
                } else {
                    t=600+int((j-3601)*3000/8400)
                    is_submit=((j-3600)%14>=1 && (j-3600)%14<=5)
                    if ((j-3600)%140==0) status=503
                }
                if (is_submit) {
                    page="submit"
                    b=int(t/600)
                    target=(pattern=="spread" ? 70 : (b==0 ? 420 : 0))
                    status=(post_error(++seq[b],target,b==0 ? 3000 : 600) ? 502 : 200)
                }
            }
            method=(page=="submit" ? "POST" : "GET")
            printf "%s - - [16/Nov/2026:%02d:%02d:%02d +0800] \"%s /course/%s HTTP/1.1\" %d 512 \"-\" \"LogOps-Sample/2.0\"\n",ip,h,int(t/60),t%60,method,page,status
        }
    }
}
