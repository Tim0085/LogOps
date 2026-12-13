# 这是对教学样例的独立复核。只对这两份格式固定的合成输入使用固定列号。
BEGIN {OFS="\t"}
FNR==1 {group++}
{
    total[group]++
    if ($9 ~ /^5[0-9][0-9]$/) bad[group]++
    split($4,p,":")
    if (group==1) {
        ip[$1]=1
        if (p[2]=="20") {
            hour_total++
            if ($9 ~ /^5[0-9][0-9]$/) hour_bad++
        }
    }
    if (p[2]=="20" && $7=="/course/submit") {
        bucket=int(p[3]/10)
        base[group,bucket]++
        if ($9==502) count[group,bucket]++
    }
}
END {
    if (group!=2 || total[1]!=100000 || total[1]!=total[2] || bad[1]!=bad[2]) exit 1
    for (address in ip) unique++
    print "pair",total[1],bad[1],unique,hour_total,hour_bad
    for (i=0;i<6;i++) {
        if (base[1,i]!=base[2,i] || base[1,i]!=(i==0?3000:600) ||
            count[1,i]!=(i==0?420:0) || count[2,i]!=70) {
            print "对照样例与实验设定不符，请检查源日志" > "/dev/stderr"
            exit 1
        }
        print "slot",i,base[1,i],count[1,i]+0,count[2,i]+0
        a+=count[1,i]; b+=count[2,i]
    }
    if (a!=b || !a) exit 1
}
