# LogOps · Nginx 访问日志分析与日报

**[打开前端演示](https://logops.gantim.pw/)**　·　[对照实验](https://logops.gantim.pw/demo/compare/)　·　[源码阅读指南](docs/源码阅读指南.md)　·　[八行样例日志](tests/mini.log)

LogOps 用 Bash 和 AWK 分析 Nginx 访问日志，生成交互式看板、CSV 汇总和 Markdown 日报。在看板上选中一个小时，就能按十分钟查看请求量和错误率，找出返回 5xx 的路径，再定位到原始日志行。

**网站最忙的时候，出错也最多吗？** 在示例日报里分别点选 10 时和 20 时。10 时有 18,000 次请求，只有 18 次 5xx。20 时的请求量降到 12,000 次，5xx 却增加到 480 次。展开「核对原始记录」，可以追到第 79,309 行的那次提交。

[![示例日报选中 20 时，右侧展示六个十分钟窗口和提交页的 502 占比](docs/images/dashboard.png)](https://logops.gantim.pw/)

线上演示提供两组合成数据。可以切换时段、对照两组的错误分布，下载 CSV 和 Markdown 报告。今日预览、每日归档和课程站在本地完整服务中使用。

## 从哪里开始

| 想做什么 | 从这里开始 |
| --- | --- |
| 看懂一个数字怎么来的 | 跟着[源码阅读指南](docs/源码阅读指南.md)追踪样例第 3 行的 502 |
| 修改图表、文字或移动端布局 | [页面生成逻辑](lib/view.awk) 和 [看板样式](ui/sheet.css) |
| 修改课程页或访问路径 | [课程站首页](course/index.html)、[入口配置](conf/web.conf.template) 和 [课程站配置](conf/site.conf.template) |
| 理解容器怎样启动、日报怎样定时生成 | [部署脚本](deploy.sh)、[服务编排](compose.yml)、[日报脚本](daily.sh) 和 [巡检脚本](check.sh) |

## 课堂演示（v1.3.3）

登录后，在老师分配的空工作区中克隆仓库。以 `g01` 为例，克隆和进入目录时请换成本组登录名。

```bash
cd work
git clone https://github.com/Tim0085/LogOps.git g01
cd g01
```

以下三条命令对应初始化、分析和部署。演示时按下方六步操作，无需事先跑一遍。请先确认老师允许外部访问并已限制来源。服务器需要空闲的 8080 端口和 `nginx:1.28.0-alpine` 镜像。缺少镜像时，可在获准后拉取该版本或从离线包导入。

```bash
./init.sh --external
./analyze.sh --log data/samples/access.log --top 10 --out out
./deploy.sh
```

在老师电脑上打开 `http://服务器地址:8080/demo/`，地址由老师提供。服务器本机仍用 `http://127.0.0.1:8080/`。外部访问会公开看板和课程页，请勿在明文网络输入下载密码。新账号无法使用定时表时，第三条改用 `./deploy.sh --no-cron`，手动执行 `./daily.sh --preview` 刷新今日预览。

- 首次使用 `--external` 时，若账号为 g 加 1 至 6 位数字且目录末级名称和账号相同，Compose 项目沿用组名。其他目录默认按物理路径独立命名。在自己的独立练习机上，可在首次初始化时用 `--group g01` 模拟组名。课堂上只使用老师分配给自己的名称。
- 组名、路径和属主一经登记，重跑不会改名。请核实环境变量 `COMPOSE_PROJECT_NAME` 与项目名一致，或使用未设置该变量的终端。仅由原账号在原目录操作，停用前可运行 `./deploy.sh --plan-down` 预览。
- 默认 `WEB_HOST=127.0.0.1`，旧配置和旧槽也按回环处理。`--external` 首次创建配置时写入 `WEB_HOST=0.0.0.0`，发布到所有 IPv4 接口。切换方式时由本人修改 `.env` 中这一项并重新部署，保留原有调度策略。不要将 `0.0.0.0` 当作浏览器目标地址。

### 手动演示六步

| 步骤 | 现场操作 |
| --- | --- |
| 1. 仓库 | 克隆后运行 `git log -3 --oneline` 和 `git ls-files`，对照目录树展示上面的三条命令。 |
| 2. 初始化 | 先执行 `./init.sh --external`，再运行 `./init.sh`。第二次应显示已有配置被跳过。 |
| 3. 分析 | 执行上面的分析命令，用 `head out/report.md out/summary.csv` 打开两份结果。按固定样例核对总请求数 100000、独立 IP 数 537 和 5xx 次数 600。 |
| 4. 部署 | 执行 `time ./deploy.sh`，用 `docker compose ps` 确认两个服务都为 healthy。记下本组容器名，在教师机浏览器打开看板。 |
| 5. 故障 | 用 `docker stop g01-web-1` 只停本组入口，运行 `./check.sh` 后立即执行 `echo $?`，应返回 1。按时间核对 `out/ops/alert.log` 中的新增告警。 |
| 6. 恢复 | 用 `docker inspect g01-web-1 g01-site-1` 查看 Mounts，记录日志和报表文件。运行 `docker start g01-web-1`，等两个容器健康后复查文件和页面，巡检应返回 0。 |

第 5、6 步的容器名以第 4 步的实际输出为准。现场还需按任务书验收清单展示依赖与参数报错、手工复算、镜像和运行身份，并讲清脚本、容器与阈值的取舍。

### 课堂助手（可选）

默认按原流程手动操作。若老师允许使用辅助脚本，可在克隆后的仓库根目录运行 `bash s --help`。仓库自带 `s`，无需单独上传。即使脚本没有执行权限，也可以直接用 `bash s` 加步骤号。每次只执行选中的一步。

| 步骤 | 手动操作 | 可选命令 |
| --- | --- | --- |
| 1 | 克隆并进入项目目录 | `bash s 1` 展示提交、目录和 README 三条命令 |
| 2 | 首次执行 `./init.sh --external` | `bash s 2` 再次初始化，核对配置并模拟缺少 Docker |
| 3 | 核对报告和原始样例 | `bash s 3` 实际执行分析、展示参数检查并复算三项指标 |
| 4 | 执行 `./deploy.sh`，在教师机浏览器打开网页 | `bash s 4` 查看镜像、运行身份和健康状态 |
| 5 | 确认本组容器名，只停本组 web | `bash s 5` 巡检并显示新增告警、挂载和内容指纹 |
| 6 | 启动原来的 web，等两个容器都健康 | `bash s 6` 再次显示指纹并巡检。对照两次输出后刷新网页 |

只在首次部署当天且没有历史报告的课堂实例上，可选用 `bash s week` 一次生成七份教学日报。需要逐日展示时，请按下节手动出报，两种方式选一种即可。

### 现场刷新日报和七日汇总

在课程页产生请求后运行 `./daily.sh --preview`，刷新浏览器的 `/today/`。当天预览与已结束自然日的正式归档分开。

仅在新建的课堂演示实例上，部署当天可由普通用户手动准备前七日的模拟日志。该步骤使用仓库内的八行教学样例，遇到不同内容的同名日志即停止，不替换当日实采日志。先生成昨天的日报，再逐日补齐。每次出报后刷新 `/archive/`，两天通过核对后可见跨日统计。

```bash
bash tests/replay.bash &&
./daily.sh --date "$(TZ=CST-8 date -d yesterday +%F)" &&
for i in 2 3 4 5 6 7; do
    ./daily.sh --date "$(TZ=CST-8 date -d "$i days ago" +%F)" || break
done
```

若回放提示停止，请先核查数据来源。不要对有真实历史记录的目录批量重算。

### 网络不通时从 U 盘克隆

将课堂包中的 `logops-class-133.tar.gz` 上传到本组的 `~/work`，在该目录解包。仅在两项校验均为 OK 后执行下面的克隆命令。保留已有目录，勿重复解包或覆盖旧项目。

```bash
tar -xkzf logops-class-133.tar.gz
(cd logops-class && sha256sum -c SHA256SUMS)
```

```bash
git clone logops-class/logops-v1.3.3.bundle g01
cd g01
```

若只缺镜像且老师允许导入，解包校验后在项目目录执行 `gzip -dc ~/work/logops-class/nginx-1.28.0-alpine-linux-amd64.tar.gz | docker image load`，不用重复克隆。

## 在本地生成第一份日报

下面的命令在 Ubuntu 的 Bash 终端运行。分析样例需要 Bash、AWK、GNU 命令行工具、gzip 和 flock，无需启动 Docker。

从仓库的 **Code → HTTPS** 复制克隆地址。已有源码时，直接进入含 `analyze.sh` 的项目根目录。

```bash
read -r -p '仓库 HTTPS 地址：' repo_url
git clone -- "$repo_url" logops && cd logops
```

如果解压 ZIP 后脚本没有执行权限，或运行时提示 `Permission denied`，可在项目根目录执行 `chmod +x init.sh analyze.sh deploy.sh daily.sh check.sh`。

```bash
./analyze.sh --log tests/mini.log --top 3 --out out/mini
```

预期输出为 **8 次请求、3 个独立 IP、2 次 5xx**。用浏览器打开 `out/mini/index.html`。同目录的 `summary.csv` 给出每项计数和分母，`report.md` 列出所有 5xx 的原始行号。导出按钮会读取这两个文件，请把它们和网页放在一起。

## 启动完整服务

在独立的 Linux x86_64 实验环境中运行。当前普通用户需要能访问本机 Docker Engine，并具备 Compose 插件、Buildx、`curl`、`ss`、`free` 和 `ps`。缺少 Docker 组件时可参考 [Ubuntu 安装说明](https://docs.docker.com/engine/install/ubuntu/)。Windows 用户可直接浏览线上演示，运行脚本时请切换到 Linux 环境。

### 1. 核对工具和基础镜像

```bash
docker version
docker compose version
docker buildx version
docker image inspect nginx:1.28.0-alpine --format '{{.Os}}/{{.Architecture}} {{.Id}}'
```

[Dockerfile](Dockerfile) 的两个阶段使用 `nginx:1.28.0-alpine`。如果本机缺少该镜像，可在独立实验环境执行 `docker pull --platform linux/amd64 nginx:1.28.0-alpine`，也可导入已核验的离线镜像。

同一镜像在不同 Docker 存储后端上可能显示不同的 ID。[部署预检](lib/lifecycle.sh)要求平台为 `linux/amd64`，并逐字核对完整 SHA-256。已核验的 ID 包括官方多平台索引、amd64 清单、镜像配置和原离线包导入后生成的清单。两份清单引用同一份配置。若提示摘要未经核验，请保留原镜像并核对来源，勿把本机 ID 直接写进脚本。

### 2. 首次试跑

```bash
./deploy.sh --no-cron
./check.sh
```

首次启动请使用 [deploy.sh](deploy.sh)。它会生成本机配置和两组各十万行的样例，构建并启动 `site` 和 `web`，再核对健康状态、页面和下载。直接运行 `docker compose up` 会跳过凭据和报告生成。看到「部署完成」和「巡检正常」后，在运行 Docker 的电脑上打开 `http://127.0.0.1:8080/`。

- **示例与对照**　打开 `/demo/` 和 `/demo/compare/`，比较同样 420 次 502 集中出现和分散出现时的差别。
- **自己的请求**　打开 `/course/`，点「打开讲义」或「提交一次」。回到终端运行 `./daily.sh --preview`，再打开 `/today/` 查看快照。每次需要新数据时重新生成。
- **每日归档**　打开 `/archive/` 查看已结束的日期。启用下方自动任务后，次日生成第一份日报，累计两份可核对的日报后可查看跨日汇总。下载实采 CSV 时，用户名是 `report`，口令在本机 `.env` 的 `APP_PASSWORD` 中。

若 8080 已占用，先运行 `./init.sh`，在本机 `.env` 中把 `WEB_PORT` 改成空闲端口，再部署。`APP_PORT` 默认是容器内部的 8081。端口说明见 [配置模板](.env.example)。

### 3. 自动运行与停用

`--no-cron` 保留原调度。新实例或调度已关闭时，手动部署和停用都无需读取定时表。已有任务时仍须核对原表，读取失败请恢复权限。自动出报要求 cron 或 crond 正在运行，先用 `./deploy.sh --plan` 检查环境和实例归属，通过后在同一目录执行 `./deploy.sh`。它会在当前用户的定时表中安装两条任务。旧版本的运行目录和数据应单独保留，新版首次运行使用干净目录和空闲端口。

- 每小时第 05 分运行 `daily.sh --due`，正常在北京时间 00:05 首次结算昨天，并补齐最近七个已结束自然日内的缺报。
- 从每小时第 02 分开始，每隔五分钟运行一次 `check.sh`，直到第 57 分。巡检覆盖容器、端口、磁盘、内存和昨日日报。

先用 `./deploy.sh --plan-down` 查看范围，确认后用 `./deploy.sh --down` 停用本实例，保留数据卷、配置、镜像和报告。若只撤销调度，使用 `./deploy.sh --remove-cron`。

## 验证改动

在项目根目录按需运行。没有安装 GNU Make 时可依次运行 `bash tests/base-image.bash` 和 `bash tests/acceptance.bash "$PWD"`。

```bash
make test
bash tests/experiment.bash
```

第一条模拟 Docker 返回的镜像标识，核对平台与摘要，再检查 12 组日志分析用例。第二条生成集中组与分散组，核对每段的分母和 502 次数，结果写入 `out/study/windows.csv`，耗时记录写入 `out/study/timing.csv`。

## 数据与协作

- 本机的 `.env`、`.state/`、`data/` 和 `out/` 已由 [.gitignore](.gitignore) 排除。分享问题时优先使用合成样例，附上复现步骤、预期值和实际值。
- 本地服务默认只向宿主回环地址发布端口。实采日志含来源 IP，`out/public/` 也会出现实采页面，不能将它直接作为公网演示目录。
- 页面使用的字体随项目提供，许可文件见 [ui/licenses](ui/licenses/)。

## 贡献者

[@Tim0085](https://github.com/Tim0085)
