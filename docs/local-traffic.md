# 本机流量上报（local traffic）

CDT 的 `ListCdtInternetTraffic` 是**账号级合计、小时级延迟**。个别机器需要踩边运行时，
小时级延迟意味着超了才发现。这个补丁给每台机器一个开关：读数可以来自机器自己，
延迟降到分钟级。

## 两个开关

实例编辑弹窗里有：

- **流量来源**：`阿里云接口`（默认，账号级合计）/ `本机上报`（读这台机器 agent 报上来的数）
- **计费口径**：`上行/下行取大` / `上下行相加`（只影响本机上报那一路）

选 `本机上报` 后，面板**只信**这份数：没有上报记录、或记录超过 30 分钟没更新，
读数判为「不可用」，**不会退回阿里云接口，也不会当成 0**。0 意味着「这个月没跑流量、
不用停机」，把保护悄悄关掉比读数缺失危险得多。

## 机器上装 agent

```bash
CDT_TRAFFIC_TOKEN=<面板给的 token> \
CDT_INSTANCE_ID=<阿里云实例 ID> \
  bash <(curl -fsSL https://822229.xyz/dl/install-cdt-agent.sh)
```

安装脚本做四件事：装 `vnstat`（没有就装，顺带补 `python3-minimal`，agent 要用它解析
JSON）、把 `cdt-agent.sh` 放到 `/usr/local/bin`、写 `/etc/default/cdt-agent`（600）、
配 cron 每分钟上报一次，最后立刻报一次验证。

agent 读 `vnstat --json m` 的当月 `rx`/`tx`，两个数都上报，口径交给面板按实例配置算。


## 面板里一行命令装 agent

编辑实例 → 流量来源选「本机上报」→ 点「生成安装命令」，面板会给出：

```bash
curl -fsSL https://raw.githubusercontent.com/nluva/cdt-management/main/scripts/cdt-agent.sh | \
  CDT_TRAFFIC_TOKEN=<面板自动生成> CDT_INSTANCE_ID=i-xxxx CDT_REPORTER_URL=https://<面板域名> bash
```

正文一律从 GitHub 取（可用 `CDT_AGENT_RAW` 覆盖），面板端只负责收数——所以目标机器
要能访问 `raw.githubusercontent.com`，这一点是刻意选的：脚本只有一份，改了不用重发镜像。

- 一个脚本干两件事：带参数跑就是安装（存自己、装 vnstat、写 `/etc/default/cdt-agent`、配 cron），不带参数跑就只上报；cron 里跑的是不带参数的那条
- 面板仍保留 `GET /agent.sh` 做兜底（同版本镜像里的副本），但命令默认走 GitHub，不依赖任何第三方站点；
- token 不用手填：面板第一次启动时在数据目录生成 `local_traffic.token`（600），
  之后一直用它；要换就删掉这个文件重启。
- 那台机器上什么都不用改，脚本自己装 vnstat、写 `/etc/default/cdt-agent`、配 cron。

## 接口

```
POST /api/v1/local-traffic
X-Traffic-Token: <token>
{"instance_id": "i-xxxx", "month": "2026-12", "rx": 123, "tx": 456}
```

- 服务端没设 `CDT_LOCAL_TRAFFIC_TOKEN` → `403 未开启本地流量上报`
- token 不对 → `401 token 不正确`
- `month` 省略则用服务器当前月（容器 TZ=Asia/Shanghai）

## 数据与判定

表 `local_traffic(instance_id, month, rx, tx, bytes, updated_at)`，每实例每月一行。
「新鲜度」上限 `CDT_LOCAL_TRAFFIC_FRESH`，默认 1800 秒。

## 踩过的坑

1. `.dockerignore` 里有 `app/static`，前端产物要靠 `static-dist/` 转一道才进得了镜像。
2. 运行时包在 `/app/app/`，`COPY app/ /app/` 落错层级会一改就没反应。
3. 容器以 uid 10001 跑，`COPY` 要带 `--chown=10001:10001`，否则 `PermissionError`。
4. 列表接口 `server_summary()` 必须把 `traffic_source`/`traffic_calc` 回给前端，
   否则编辑弹窗拿不到原值，一保存就按默认值写回去（本地 → 阿里云接口）。
5. 安装脚本里 `crontab -l | grep -v …` 在「本来没有旧行」时返回 1，`set -e` 下
   整条管道提前退出，cron 行写不进去；要 `|| true`。
