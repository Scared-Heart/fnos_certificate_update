#!/bin/bash
set -e

# ============================================================
# fnOS 证书自动续期脚本
# 用法:
#   1. 填写下方配置变量
#   2. sudo bash update_cert.sh
#
# 支持的 DNS 验证方式:
#   - Cloudflare (dns_cf)
#   - 阿里云 (dns_ali)   # 取消注释对应段落并注释 Cloudflare 段落
# ============================================================

# ---------- 域名配置 ----------
DOMAIN="your-domain.com"           # 主域名
DOMAIN2="*.your-domain.com"        # 泛域名（不需要可注释掉 docker exec --issue 行中的 -d "${DOMAIN2}"）

# ---------- fnOS 证书路径 ----------
# 首次使用：在 fnOS 网页上传证书后，运行 cat /usr/trim/etc/network_cert_all.conf 获取路径
# 证书目录通常格式: /usr/trim/var/trim_connect/ssls/<域名>/<时间戳>/
SSL_DIR="/usr/trim/var/trim_connect/ssls/${DOMAIN}/<timestamp>"

# ---------- acme.sh 证书存储路径 ----------
ACME_DIR="/home/<your-user>/acme"

# ---------- Cloudflare API 凭证（用于 DNS 验证） ----------
# 在 Cloudflare Dashboard → 个人资料 → API 令牌 获取
CF_Key="your_cloudflare_api_key"
CF_Email="your_cloudflare_email"

# ---------- 阿里云 API 凭证（如果使用阿里云 DNS，取消注释以下两行并注释 CF_* 行）----------
# Ali_Key="your_aliyun_api_key"
# Ali_Secret="your_aliyun_api_secret"

# ---------- Traefik 证书目录（可选，没有 Traefik 可注释掉对应的 docker exec 行）----------
TRAEFIK_CERT_DIR="/vol1/1000/dockerResource/traefik/certs"


# ============================================================
# 以下为脚本逻辑，一般不需要修改
# ============================================================

echo "=== 启动 acme.sh Docker 容器 ==="
docker run --rm -itd \
    -v "${ACME_DIR}:/acme.sh" \
    -v "${TRAEFIK_CERT_DIR}:/traefik/certs" \
    -e CF_Key="${CF_Key}" \
    -e CF_Email="${CF_Email}" \
    --net=host \
    --entrypoint /bin/sh \
    --name=acme.sh \
    neilpang/acme.sh

# 设置默认 CA 为 Let's Encrypt
docker exec acme.sh --set-default-ca --server letsencrypt

# 申请证书
echo "=== 申请证书: ${DOMAIN} ${DOMAIN2} ==="
docker exec acme.sh --issue --dns dns_cf -d "${DOMAIN}" -d "${DOMAIN2}" --force

# 安装证书到 acme.sh 目录
docker exec acme.sh --install-cert -d "${DOMAIN}" \
    --key-file "/acme.sh/privkey.pem" \
    --fullchain-file "/acme.sh/fullchain.pem"

# 安装证书到 Traefik（可选）
docker exec acme.sh --install-cert -d "${DOMAIN}" \
    --key-file "/traefik/certs/local.key" \
    --fullchain-file "/traefik/certs/local.cert"

# 移动文件并设置权限
cd "${ACME_DIR}"

if [ -f "fullchain.pem" ]; then
    mv fullchain.pem "${DOMAIN}.crt"
    chmod 0755 "${DOMAIN}.crt"
    echo "已生成: ${ACME_DIR}/${DOMAIN}.crt"
else
    echo "错误: fullchain.pem 不存在" >&2
    exit 1
fi

if [ -f "privkey.pem" ]; then
    mv privkey.pem "${DOMAIN}.key"
    chmod 0755 "${DOMAIN}.key"
    echo "已生成: ${ACME_DIR}/${DOMAIN}.key"
else
    echo "错误: privkey.pem 不存在" >&2
    exit 1
fi

# 创建软链接到 fnOS 证书目录
if [ -f "${ACME_DIR}/${DOMAIN}.crt" ]; then
    ln -sf "${ACME_DIR}/${DOMAIN}.crt" "${SSL_DIR}/${DOMAIN}.crt"
    echo "已链接: ${SSL_DIR}/${DOMAIN}.crt"
else
    echo "错误: ${DOMAIN}.crt 不存在" >&2
    exit 1
fi

if [ -f "${ACME_DIR}/${DOMAIN}.key" ]; then
    ln -sf "${ACME_DIR}/${DOMAIN}.key" "${SSL_DIR}/${DOMAIN}.key"
    echo "已链接: ${SSL_DIR}/${DOMAIN}.key"
else
    echo "错误: ${DOMAIN}.key 不存在" >&2
    exit 1
fi

# ============================================================
# 更新数据库（关键步骤！）
# ============================================================
# fnOS 的证书状态由 DB 中 cert 表的三者联合决定：
#   status='suc'     — 必须为 suc，否则系统判定证书无效
#   valid_from        — 证书生效时间 (notBefore)，必须与实际证书一致
#   valid_to          — 证书过期时间 (notAfter)，必须与实际证书一致
#
# 只更新 valid_to 会导致：UI 保存后自动回退默认证书！
# ============================================================

if [ -f "${SSL_DIR}/${DOMAIN}.crt" ]; then
    NEW_EXPIRY_DATE=$(openssl x509 -enddate -noout -in "${SSL_DIR}/${DOMAIN}.crt" | sed "s/^.*=\(.*\)$/\1/")
    NEW_EXPIRY_TIMESTAMP=$(date -d "$NEW_EXPIRY_DATE" +%s%3N)

    NEW_VALID_DATE=$(openssl x509 -startdate -noout -in "${SSL_DIR}/${DOMAIN}.crt" | sed "s/^.*=\(.*\)$/\1/")
    NEW_VALID_TIMESTAMP=$(date -d "$NEW_VALID_DATE" +%s%3N)

    echo "=== 更新数据库 ==="
    echo "  valid_from: ${NEW_VALID_TIMESTAMP} ($(date -d @$((NEW_VALID_TIMESTAMP/1000))))"
    echo "  valid_to:   ${NEW_EXPIRY_TIMESTAMP} ($(date -d @$((NEW_EXPIRY_TIMESTAMP/1000))))"
    echo "  status:     suc"

    psql -U postgres -d trim_connect -c \
        "UPDATE cert SET valid_from = '$NEW_VALID_TIMESTAMP', valid_to = '$NEW_EXPIRY_TIMESTAMP', status = 'suc' WHERE domain = '${DOMAIN}'"

    if [ $? -eq 0 ]; then
        echo "数据库更新成功"
    else
        echo "数据库更新失败" >&2
        exit 1
    fi
else
    echo "错误: 证书文件 ${SSL_DIR}/${DOMAIN}.crt 不存在" >&2
    exit 1
fi

# 清理
echo "=== 停止 Docker 容器 ==="
docker stop acme.sh

# 重启相关服务
echo "=== 重启服务 ==="
sudo systemctl restart webdav.service
sudo systemctl restart smbftpd.service
sudo systemctl restart trim_nginx.service

echo ""
echo "========================================"
echo "  证书替换完成！"
echo "========================================"
echo ""
echo "后续步骤："
echo "  访问 fnOS 网页 → 系统设置 → 安全性 → 证书 → 服务配置"
echo "  进入页面后系统会自动刷新证书配置"
echo ""
echo "设置定时任务的例子 (每月执行一次)："
echo "  0 3 1 * * /bin/bash $(realpath "$0") >> /var/log/fnos_cert_update.log 2>&1"
