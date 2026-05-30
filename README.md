# fnOS Certificate Auto-Renewal Script · 飞牛OS 证书自动续期脚本

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

[English](#english) | [中文](#中文)

Automated SSL/TLS certificate renewal for [fnOS (飞牛OS)](https://www.fnnas.com/) using [acme.sh](https://github.com/acmesh-official/acme.sh) with DNS validation.

使用 acme.sh + DNS 验证，为飞牛OS 自动续期 SSL/TLS 证书。

---

## 中文

### 背景：为什么飞牛OS 不支持自定义证书的自动更新

飞牛OS 的证书系统并非简单的"替换文件即生效"，而是由 **三层状态共同决定**：

```
┌─────────────────────────────────────────────────┐
│                fnOS 证书生效链路                    │
├───────────────┬────────────────┬────────────────┤
│  文件系统       │  PostgreSQL DB  │   运行时配置      │
│  .crt / .key  │  trim_connect  │  network_cert    │
│               │  库 cert 表     │  _all.conf       │
└───────┬───────┴───────┬────────┴───────┬─────────┘
        │               │                │
        └───────────────┴────────────────┘
                 三者必须一致
```

**1. 文件系统** — 证书实际存放位置，通常在 `/usr/trim/var/trim_connect/ssls/<域名>/<时间戳>/`。系统运行时直接读取这些文件建立 TLS 连接。

**2. PostgreSQL 数据库** — `trim_connect` 库的 `cert` 表记录了每张证书的元数据：

| 字段 | 含义 | 说明 |
|------|------|------|
| `status` | 证书状态 | `suc` 才被系统视为有效；`expired` 会被直接跳过 |
| `valid_from` | 生效时间 | epoch 毫秒时间戳，必须与实际证书的 notBefore 一致 |
| `valid_to` | 过期时间 | epoch 毫秒时间戳，必须与实际证书的 notAfter 一致 |
| `certificate` | 证书路径 | 指向 .crt 文件的路径 |
| `private_key` | 私钥路径 | 指向 .key 文件的路径 |
| `source` | 来源 | `system` 系统自带 / `trim` 系统签发 / `upload` 用户上传 |

**3. 运行时配置** — `/usr/trim/etc/network_cert_all.conf`。这是 UI 读取的证书列表，由 `network_service` 根据 DB 中 `status='suc'` 的记录动态生成。

#### 问题出在哪

飞牛OS UI 的"上传证书"流程只做了两件事：写入文件 + 插入 DB 记录（`source='upload'`）。但 **系统没有内置的证书续期机制** — 当用户用外部工具（acme.sh、lucky 等）更新证书后：

1. UI 不知道证书已更新 — 没有定时任务来检测
2. DB 里的 `valid_from` / `valid_to` 还是旧值
3. Let's Encrypt 90 天证书过期后，DB `status` 可能被标记为 `expired`
4. `network_service` 加载时校验 DB 记录 → `status='expired'` 或时间戳不匹配 → 跳过该证书 → `network_cert_all.conf` 不包含它 → **UI 保存后自动回退默认证书**

这就是本脚本要解决的问题。

### 社区脚本的常见遗漏

大部分社区脚本（包括 GitHub 上 100+ star 的版本）只更新了 `valid_to`：

```sql
-- 常见但不完整的做法
UPDATE cert SET valid_to = ... WHERE domain = '...';
```

遗漏了：
- **`status`** — 如果证书之前过期被标记为 `expired`，只更新 `valid_to` 不会重置状态
- **`valid_from`** — 新证书的 notBefore 变了，旧值会导致系统校验失败

### 本脚本做了什么

1. 通过 acme.sh (Docker) + DNS 验证申请/续期证书
2. 将证书文件软链接到 fnOS SSL 目录
3. 设置 755 权限
4. **同时更新 DB 的三个关键字段**（`status`、`valid_from`、`valid_to`）
5. 重启 webdav、smbftp、trim_nginx 服务
6. 提示用户访问证书页面触发 `network_cert_all.conf` 刷新

### 快速开始

#### 环境要求

- 飞牛OS NAS，已开启 SSH
- root 或 sudo 权限
- Docker 已安装
- Cloudflare 或阿里云 API 凭证（用于 DNS 验证）

#### 1. 首次配置

在飞牛OS 网页端手动上传一次证书：**系统设置 → 安全性 → 证书 → 上传证书**。

然后获取证书路径：

```bash
cat /usr/trim/etc/network_cert_all.conf
```

记下 `certificate` 和 `privateKey` 的路径，取目录部分作为 `SSL_DIR`。

#### 2. 编辑脚本配置

修改 `update_cert.sh` 顶部变量：

```bash
DOMAIN="your-domain.com"
DOMAIN2="*.your-domain.com"
SSL_DIR="/usr/trim/var/trim_connect/ssls/your-domain.com/<时间戳>"
ACME_DIR="/home/<用户名>/acme"

# Cloudflare
CF_Key="你的_cloudflare_api_key"
CF_Email="你的邮箱@example.com"
```

#### 3. 执行

```bash
sudo bash update_cert.sh
```

#### 4. UI 刷新

打开飞牛OS 网页 → **系统设置 → 安全性 → 证书 → 服务配置**，进入页面即触发证书配置刷新。

#### 5. 设置定时任务

```bash
# 每月 1 号凌晨 3 点执行
0 3 1 * * /bin/bash /path/to/update_cert.sh >> /var/log/fnos_cert_update.log 2>&1
```

### DNS 验证方式

#### Cloudflare

```bash
CF_Key="你的_api_key"
CF_Email="你的邮箱"
# 默认使用 dns_cf，无需额外配置
```

#### 阿里云

注释掉 `CF_*`，启用：

```bash
Ali_Key="你的_aliyun_key"
Ali_Secret="你的_aliyun_secret"
# 同时把 --issue 行里的 --dns dns_cf 改为 --dns dns_ali
```

### 数据库参考

证书状态存储在 PostgreSQL `trim_connect` 库的 `cert` 表：

```sql
-- 查看所有证书状态
SELECT domain, status, valid_from, valid_to, source FROM cert ORDER BY id;

-- 手动修复证书（如需要）
UPDATE cert SET
    valid_from = <新notBefore的epoch毫秒>,
    valid_to   = <新notAfter的epoch毫秒>,
    status     = 'suc'
WHERE domain = '你的域名';
```

### 排查命令

证书切换异常时，按顺序排查：

```bash
# 1. 检查证书是否在运行时配置中
cat /usr/trim/etc/network_cert_all.conf

# 2. 检查数据库状态（重点看 status 是否为 suc）
psql -U postgres -d trim_connect -c "SELECT domain, status, valid_from, valid_to, source FROM cert;"

# 3. 检查实际证书有效期是否与 DB 一致
openssl x509 -in /path/to/cert.crt -noout -dates -subject

# 4. 检查文件权限（.crt 和 .key 都应为 755）
ls -la /path/to/cert.crt /path/to/cert.key

# 5. 检查证书源文件（如果用了软链接）
ls -la /usr/trim/var/trim_connect/ssls/<域名>/<时间戳>/
```

### 相关资源

- [BUG 反馈帖 (club.fnnas.com)](https://club.fnnas.com/forum.php?mod=viewthread&tid=57566)
- [社区教程帖 (club.fnnas.com)](https://club.fnnas.com/forum.php?mod=viewthread&tid=9593)
- [社区脚本 (lfgyx/fnos_certificate_update)](https://github.com/lfgyx/fnos_certificate_update)

---

## English

### Background: Why fnOS Doesn't Support Custom Cert Auto-Renewal

fnOS's certificate system relies on **three synchronized layers**:

1. **Filesystem** — actual `.crt` / `.key` files under `/usr/trim/var/trim_connect/ssls/`
2. **PostgreSQL** — the `cert` table in the `trim_connect` database stores metadata including `status`, `valid_from`, and `valid_to`
3. **Runtime config** — `/usr/trim/etc/network_cert_all.conf`, generated by `network_service` from DB records with `status='suc'`

When a certificate is renewed externally (via acme.sh, lucky, etc.), the UI doesn't detect the change. The DB still holds stale timestamps and potentially an `expired` status. On next load, `network_service` validates each cert against its DB record — if validation fails, the cert is silently excluded from the config, and the UI falls back to the default certificate.

### The Bug

fnOS v1.1.20: after renewing a cert and saving via **Settings → Security → Certificates → Service Config**, the UI briefly shows success but immediately reverts to the default certificate.

**Root cause**: most community scripts only update `valid_to`, leaving `status='expired'` and stale `valid_from`. The system requires all three to match.

### What This Script Does

1. Issues/renews certificates via acme.sh with Cloudflare or Alibaba Cloud DNS validation
2. Symlinks certificates to the fnOS SSL directory
3. Sets correct file permissions (755)
4. **Updates all three DB fields**: `status`, `valid_from`, `valid_to`
5. Restarts webdav, smbftp, and trim_nginx services
6. Reminds you to visit the cert page in fnOS UI to trigger config refresh

### Quick Start

#### Prerequisites

- fnOS NAS with SSH access
- Root or sudo privileges
- Docker installed
- Cloudflare or Alibaba Cloud API credentials

#### 1. Initial Setup

Upload your certificate manually in fnOS: **Settings → Security → Certificates → Upload**.

Find the certificate paths:

```bash
cat /usr/trim/etc/network_cert_all.conf
```

Use the directory part of `certificate` / `privateKey` paths as `SSL_DIR`.

#### 2. Configure

Edit `update_cert.sh`:

```bash
DOMAIN="your-domain.com"
DOMAIN2="*.your-domain.com"
SSL_DIR="/usr/trim/var/trim_connect/ssls/your-domain.com/<timestamp>"
ACME_DIR="/home/<user>/acme"

# Cloudflare
CF_Key="your_cloudflare_api_key"
CF_Email="your_email@example.com"
```

#### 3. Run

```bash
sudo bash update_cert.sh
```

#### 4. UI Refresh

Visit **Settings → Security → Certificates → Service Config** in the fnOS web UI to trigger config regeneration.

#### 5. Schedule

```bash
# Monthly at 3:00 AM
0 3 1 * * /bin/bash /path/to/update_cert.sh >> /var/log/fnos_cert_update.log 2>&1
```

### Database Reference

```sql
-- Check all certs
SELECT domain, status, valid_from, valid_to, source FROM cert ORDER BY id;

-- Manually fix
UPDATE cert SET
    valid_from = <new_notbefore_epoch_ms>,
    valid_to   = <new_notafter_epoch_ms>,
    status     = 'suc'
WHERE domain = 'your-domain.com';
```

### Diagnosis

```bash
# 1. Config file
cat /usr/trim/etc/network_cert_all.conf

# 2. Database
psql -U postgres -d trim_connect -c "SELECT domain, status, valid_from, valid_to, source FROM cert;"

# 3. Cert validity
openssl x509 -in /path/to/cert.crt -noout -dates -subject

# 4. Permissions (both should be 755)
ls -la /path/to/cert.crt /path/to/cert.key
```

### Related Resources

- [BUG Report](https://club.fnnas.com/forum.php?mod=viewthread&tid=57566)
- [Community Guide](https://club.fnnas.com/forum.php?mod=viewthread&tid=9593)
- [Community Script](https://github.com/lfgyx/fnos_certificate_update)

## License

MIT
