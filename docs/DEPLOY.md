# 部署

机器人由三部分组成，任何能跑 Docker 或 Node.js 24 的地方都能部署：

| 组件       | 作用                                                         | 数量                    |
| ---------- | ------------------------------------------------------------ | ----------------------- |
| PostgreSQL | 唯一的数据源：用户、工单、消息、发件箱                       | 1（14 及以上，推荐 17） |
| Bot        | 接收 Telegram 更新（polling 或 webhook），写数据库后立即返回 | polling 只能 1 个       |
| Worker     | 发送所有消息、清理过期数据、写心跳                           | 1 个即可，多个也安全    |
| 迁移       | `prisma migrate deploy`，每次升级先跑一次                    | 一次性任务              |

Redis 可选，只在多个 Bot 实例需要共享限流时使用。

## 选哪种方式

- **完全免费：Oracle Cloud 永久免费服务器**：在 Oracle Cloud Shell 里粘贴一条命令，见 [Oracle 永久免费服务器一键部署](#oracle-永久免费服务器一键部署)。
- **Google Cloud 免费服务器**：同样一条命令，但公网 IPv4 单独计费（试用赠金期后约 3.6 美元/月），见 [GCP 免费服务器一键部署](#gcp-免费服务器一键部署)。
- **一台服务器（VPS、家里的机器、云主机）**：用下面的 Docker Compose，一条命令完成。默认 polling 模式，不需要域名、不开放端口。
- **Google Cloud（Cloud Run + Cloud SQL）**：见 [GCP_DEPLOY.md](GCP_DEPLOY.md)，带 GitHub Actions 审批发布。
- **其他平台（Railway、Fly.io、Render、Kubernetes 等）**：用同一个 Dockerfile。镜像 target `runtime` 跑 Bot（`node dist/index.js`）和 Worker（`node dist/worker.js`），target `migrations` 跑迁移；环境变量见 [.env.example](../.env.example)。平台的连接池如果是事务模式（PgBouncer、Supabase pooler），设 `OUTBOX_LISTEN=false`。

## Oracle 永久免费服务器一键部署

Oracle Cloud 的 Always Free 资源不限期免费，公网 IP 不另收费。脚本默认在你的主区域（Home Region）创建一台 Ampere A1（Arm，2 核、12 GB 内存、50 GB 磁盘，即全部 A1 免费额度）；Arm 暂时没有空闲时，自动改用 1 GB 的 AMD 免费机器。Bot、Worker 和 PostgreSQL 都跑在这一台机器上。

你需要做的：

1. 在 Telegram 里找 [@BotFather](https://t.me/BotFather)，发 `/newbot` 创建机器人，复制它给的 Token。
2. 在 [signup.cloud.oracle.com](https://signup.cloud.oracle.com) 注册（需要绑卡验证，不扣费）。主区域选离你近的，注册后不能改。
3. 登录 Oracle Cloud 控制台，点右上角的 `>_` 图标打开 Cloud Shell，粘贴并回车：

   ```bash
   bash <(curl -fsSL https://raw.githubusercontent.com/Kukutx/gram/develop/deploy/oracle-free.sh)
   ```

4. 按提示粘贴 Token；看到提示后在 Telegram 里给你的机器人发 `/start`。
5. 等脚本跑完（首次 10–20 分钟），给机器人发 `/start` 和 `/help` 试一下。

脚本 [`deploy/oracle-free.sh`](../deploy/oracle-free.sh) 做的事：找到主区域；创建网络 `gram-vcn`（只允许 SSH 进入，出站不限）；校验 Token、读取你的 Telegram ID；在各个可用域依次尝试创建机器（`gram-bot`，Ubuntu 24.04）；SSH 钥匙保存在 Cloud Shell 的 `~/.ssh/gram_oci`；然后和 GCP 一样运行 [`deploy/server-install.sh`](../deploy/server-install.sh)，安装在服务器上以 systemd 任务运行，断线不影响；设置每日备份上传到存储桶 `gram-backups`；最后建一个 1 元预算，有任何费用就发邮件。

**装好以后基本不用管**（Oracle 和 GCP 一样）：

- **自动更新**：服务器每天凌晨（服务器时间 4 点多）检查代码有没有更新，有就自动安装。新版本带数据库迁移时，先停下 Bot 和 Worker 把数据库存一份（`deploy/backups/pre-update.sql.gz`，这几分钟里的新消息由 Telegram 暂存，启动后照常处理）。新版本没通过迁移、启动或自检，会把这份数据库放回去，再退回原来的版本。不管成功还是退回，都会在 Telegram 里通知管理员。不想自动更新，就在 `/opt/gram/.env` 里加 `AUTO_UPDATE=false`。
- **主动提醒**：消息发不出去、发送卡住、后台进程停止、备份失败时，机器人会在 Telegram 里提醒管理员；恢复后再说一声。同一个问题不会反复提醒。发送进程卡住时会自动重启。
- **系统安全更新**每天自动安装；需要重启时在早上 5:30（服务器时间）自动重启，机器人随后自己恢复。
- **重新运行同一条命令**会立刻更新，中间什么都不问，沿用服务器上的 Token 和管理员。要换 Token，在命令前加 `GRAM_CHANGE_TOKEN=1`。

可选环境变量：`OCI_TENANCY`、`GRAM_VM`、`GRAM_REF`、`GRAM_OCPUS`、`GRAM_MEMORY_GB`、`BOT_TOKEN`、`ADMIN_IDS`、`GRAM_TIME_ZONE`、`GRAM_CHANGE_TOKEN`。

聊天里显示的时间默认用主区域所在地的时区（米兰 → Europe/Rome，东京 → Asia/Tokyo），服务器上已经设过的不会被改。想指定，在命令前加上时区，例如 `GRAM_TIME_ZONE=Asia/Shanghai bash <(curl -fsSL …/oracle-free.sh)`；GCP 脚本也支持（不指定就是 UTC）。其他部署方式在 `.env` 里设 `TIME_ZONE`。

需要注意：

- **没有空闲机器**：Oracle 热门区域常提示 "Out of host capacity"。过一两个小时再运行同一条命令即可。
- **闲置回收**：Oracle 可能回收 7 天内 CPU、网络、内存使用率都低于 20% 的免费机器（免费试用账号；升级为 Pay As You Go 的账号不回收），客服机器人通常就是这种状态。所以脚本会建一个私有存储桶 `gram-backups`（Always Free 对象存储，20 GB），每天的备份除了留在服务器上，还会上传一份（按日期命名 `gram-day-01` … `gram-day-31`，滚动保留一个月）。机器被回收或删除后，重新运行脚本即可：新机器在第一次启动前会自动恢复存储桶里最新的一份备份。想彻底避免回收，可以把账号升级为 Pay As You Go：Always Free 资源升级后照样免费，但账号从此可以产生费用，个人试用一般不必升级。
- **从存储桶恢复**：新服务器自动恢复（只恢复到空数据库，已有数据的服务器不会被覆盖）。恢复的内容就是服务器自己上传的备份，所以服务器如果曾被入侵，备份也不可信，这时应换 Token 并从更早的备份手动恢复。要在现有服务器上恢复某一天的备份：在控制台 Storage → Buckets → `gram-backups` 下载 `gram-day-XX.sql.gz`，上传到服务器（Cloud Shell 里 `scp -i ~/.ssh/gram_oci 文件 ubuntu@服务器IP:`），然后在服务器上运行 `cd /opt/gram && sudo bash -c '. deploy/lib.sh && restore_database ~ubuntu/gram-day-XX.sql.gz && bash deploy/up.sh'`。
- **两个项目共用免费额度**：A1 一共 2 核 12 GB，可以拆成两台。给这个机器人用一半：`GRAM_OCPUS=1 GRAM_MEMORY_GB=6 bash <(curl -fsSL …/oracle-free.sh)`，另一半留给别的项目。
- **钥匙**：SSH 钥匙保存在主区域 Cloud Shell 的 `~/.ssh/gram_oci`，并在另一个私有存储桶 `gram-keys` 里另存一份（备份用的只写链接碰不到它）。Cloud Shell 六个月不用会通知、再过 60 天清空主目录；之后再运行脚本，会先从存储桶取回钥匙。万一还是连不上服务器，在控制台终止 `gram-bot` 再运行脚本：新服务器会恢复最近一次的每日备份。
- 2026 年 6 月起 A1 免费额度为 2 核、12 GB；`GRAM_OCPUS` / `GRAM_MEMORY_GB` 调大会超出免费额度。

## GCP 免费服务器一键部署

用 Google Cloud 永久免费的 e2-micro（1 GB 内存，30 GB 标准磁盘，us-central1 / us-west1 / us-east1），Bot、Worker 和 PostgreSQL 都跑在这一台机器上。

你需要做的：

1. 在 Telegram 里找 [@BotFather](https://t.me/BotFather)，发 `/newbot` 创建机器人，复制它给的 Token。
2. 打开 [Google Cloud 结算](https://console.cloud.google.com/billing) 开通免费试用（需要绑卡，免费额度内不扣费）。
3. 打开 [Cloud Shell](https://shell.cloud.google.com)，粘贴并回车：

   ```bash
   bash <(curl -fsSL https://raw.githubusercontent.com/Kukutx/gram/develop/deploy/gcp-free.sh)
   ```

4. 按提示粘贴 Token；看到提示后在 Telegram 里给你的机器人发 `/start`（脚本据此识别你是管理员）。
5. 等脚本跑完（首次 15–25 分钟），给机器人发 `/start` 和 `/help` 试一下。

脚本 [`deploy/gcp-free.sh`](../deploy/gcp-free.sh) 做的事：选用或新建项目并绑定结算账号；校验 Token；自动读取你的 Telegram ID；在免费区域依次尝试创建 e2-micro（只开 SSH 端口，不挂服务账号）；把设置传到服务器上的 `/etc/gram/env.install`（权限 600），然后运行 [`deploy/server-install.sh`](../deploy/server-install.sh)：加 2 GB 交换空间、装 Docker 和自动安全更新、拉取代码到 `/opt/gram`、生成数据库密码、设每天 3:15 备份（保留 14 份）、每天自动更新（[`deploy/auto-update.sh`](../deploy/auto-update.sh)）和每周清理旧镜像，最后执行 `deploy/up.sh`。安装在服务器上以 systemd 任务运行，Cloud Shell 断线不影响；最后还会建一个预算提醒，产生任何费用都会发邮件。

**再次运行同一条命令**就是立刻更新，中间什么都不问，沿用原来的设置；平时服务器每天会自动更新（见上面 Oracle 部分的「装好以后基本不用管」）。要换 Token，在命令前加 `GRAM_CHANGE_TOKEN=1`。可选环境变量：`GCP_PROJECT`、`GRAM_VM`、`GRAM_ZONE`、`GRAM_REF`、`BOT_TOKEN`、`ADMIN_IDS`、`GRAM_TIME_ZONE`、`GRAM_CHANGE_TOKEN`。

费用说明：机器和磁盘在免费额度内。Google 对外网 IPv4 地址单独计费（约 0.005 美元/小时，约 3.6 美元/月），90 天试用赠金期间由赠金抵扣，之后会产生这笔费用；预算提醒会在第一笔费用时通知你。不用时可以在控制台停止或删除 `gram-bot` 这台机器。

`server-install.sh` 不依赖 GCP，任何 Debian/Ubuntu 服务器都能用：`curl -fsSL https://raw.githubusercontent.com/Kukutx/gram/develop/deploy/server-install.sh | sudo bash`，第一次运行后在 `/opt/gram/.env` 填 `BOT_TOKEN`、`ADMIN_IDS` 再运行一次。

以后要扩容：给这台机器换更大的机型（停机后改机型即可，数据在磁盘上），或者把数据库换成托管 PostgreSQL（设 `EXTERNAL_DATABASE_URL`），再进一步可以迁到 [Cloud Run](GCP_DEPLOY.md)。

## Docker Compose（任意服务器）

需要 Docker 24+ 和 Compose v2。

```bash
git clone https://github.com/Kukutx/gram.git && cd gram
cp .env.example .env
```

编辑 `.env`，至少填：

```dotenv
BOT_TOKEN=从 BotFather 获取
POSTGRES_PASSWORD=一个随机密码       # openssl rand -hex 24
ADMIN_IDS=你的 Telegram ID          # 给机器人发 /id 可查
```

然后：

```bash
bash deploy/up.sh
```

脚本会构建镜像、启动 PostgreSQL、执行迁移、启动 Bot 和 Worker（等到健康检查通过）、同步命令菜单，最后运行自检 `doctor`，每项显示 PASS/FAIL。之后给机器人发 `/start` 试一下。

升级：`git pull && bash deploy/up.sh`。迁移总是先跑，失败时 Bot 和 Worker 不会用新版本启动。

### Webhook 模式（可选）

polling 已经够用；有域名、想要更低延迟或多实例时再用 webhook。在 `.env` 里加上：

```dotenv
BOT_MODE=webhook
DOMAIN=bot.example.com
PUBLIC_URL=https://bot.example.com
WEBHOOK_SECRET=随机串        # openssl rand -base64 48 | tr '+/' '-_' | tr -d '='
```

把域名解析到服务器并开放 80/443 端口，再运行 `bash deploy/up.sh`。脚本会多启动一个 Caddy，自动申请 HTTPS 证书，只对外暴露 webhook 路径，并向 Telegram 注册 webhook。

### 使用已有的数据库

在 `.env` 设置 `EXTERNAL_DATABASE_URL=postgresql://...`，Bot、Worker 和迁移都会连它。自带的 postgres 容器仍会启动（`POSTGRES_PASSWORD` 仍需填写），但不再使用。

### 备份与恢复

```bash
bash deploy/backup.sh                 # 写入 deploy/backups/，默认保留最近 14 份（KEEP=30 可改）
# 每天 3:15 自动备份：
# 15 3 * * * cd /srv/gram && bash deploy/backup.sh
```

恢复会整个替换当前数据库。`restore_database` 先停 Bot 和 Worker，在一个事务里清空并导入，失败时数据库保持原样；之后用 `up.sh` 重新启动：

```bash
. deploy/lib.sh && restore_database deploy/backups/<文件>.sql.gz && bash deploy/up.sh
```

备份之后才发出的消息，恢复后可能再发一次。

备份要再复制到服务器以外的地方。恢复后，先重新执行备份时间点之后用户提出的删除请求（见 [OPERATIONS.md](OPERATIONS.md)）。

### 日常命令

```bash
alias gram='docker compose --env-file .env -f deploy/compose.yaml'
gram ps                                   # 状态与健康
gram logs -f bot worker                   # 日志（不含消息正文）
gram run --rm --no-deps bot node dist/cli/doctor.js         # 自检
gram run --rm --no-deps bot node dist/cli/outbox-status.js  # 发件箱统计
gram restart worker
```

## 设置客服群（可选）

1. 新建超级群，把机器人拉进去并设为**管理员**。不是管理员的话，机器人看不到群里的普通回复。
2. 想要每个工单一个话题：在群设置里开启「话题」，并给机器人「管理话题」权限。
3. 在群里发 `/id`，把负数群 ID 填到 `ADMIN_CHAT_ID`。需要话题时设 `ADMIN_USE_TOPICS=true`。重新部署。
4. 群里**所有成员**都可以处理工单，只拉信任的客服进群。`ADMIN_IDS` 里的人在私聊中也能使用管理命令。
5. `doctor` 会检查群是否可达、机器人是否为管理员、话题是否开启以及权限是否足够。

## 从 v1.5 升级

1. 备份数据库。
2. 停掉旧 Worker。旧 Worker 不认识新表，必须在迁移前停掉。
3. 执行迁移（Compose 部署时 `up.sh` 会自动执行）。迁移会把每条反馈转成一个工单，把管理员回复转成工单消息，把未送达的通知和回复转成待发消息，并保留操作历史。旧的反馈 ID 仍然可以用来查找工单。
4. 启动新版本的 Bot 和 Worker。Worker 启动时会把旧的未送达管理员通知分发给当前配置的管理员或客服群。
5. `ADMIN_TELEGRAM_ID` 仍然有效，但建议改成 `ADMIN_IDS`。`REDIS_URL` 现在只用于限流，不用限流时可以删掉。

## 上线检查清单

- [ ] `doctor` 全部 PASS；`/start`、`/feedback`、客服回复、用户再回复、结案通知都在真实 Telegram 里走通一遍。
- [ ] 生产和测试使用不同的 Bot Token，`.env` 不进 Git（`.gitignore` 已包含）。
- [ ] 设置了 `SUPPORT_CONTACT`，需要时设置 `PRIVACY_POLICY_URL`。`FEEDBACK_RETENTION_DAYS` 是有意选择的值。
- [ ] 每天自动备份，并且至少做过一次恢复演练。
- [ ] 外部监控每分钟检查 `/ops/health`（需要 `METRICS_TOKEN`），或用 `scripts/probe-http.mjs`。停掉 Worker 演练一次，确认告警能送到人。
- [ ] 服务器磁盘、内存告警；Docker 日志已限制大小（compose 中每个服务最多 50 MB）。
