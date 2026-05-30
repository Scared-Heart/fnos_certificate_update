# fnOS Certificate Auto-Renewal Script

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Automated SSL/TLS certificate renewal for [fnOS (飞牛OS)](https://www.fnnas.com/) using [acme.sh](https://github.com/acmesh-official/acme.sh) with DNS validation.

## The Problem

fnOS has a known bug (verified on v1.1.20): after renewing a certificate and saving via **Settings → Security → Certificates → Service Config**, the UI appears to save successfully but immediately reverts to the default certificate.

### Root Cause

fnOS validates certificates against **three data points** in the `trim_connect` database. All three must match the actual certificate:

| Field | Description | Common Issue |
|-------|-------------|--------------|
| `status` | Certificate status | Stays as `expired` after renewal → system skips the cert |
| `valid_from` | notBefore timestamp | Not updated → mismatches renewed cert |
| `valid_to` | notAfter timestamp | Only field most scripts update |

Most community scripts only update `valid_to`, leaving `status='expired'` and stale `valid_from`. The system then rejects the certificate and silently falls back to the default.

## What This Script Does

1. Issues/renews certificates via acme.sh with Cloudflare or Alibaba Cloud DNS validation
2. Copies certificates to the fnOS SSL directory
3. Sets correct file permissions (755)
4. **Updates all three database fields** (`status`, `valid_from`, `valid_to`)
5. Restarts webdav, smbftp, and trim_nginx services
6. Reminds you to visit the certificate page in fnOS UI to trigger config refresh

## Quick Start

### Prerequisites

- fnOS NAS with SSH access
- Root or sudo privileges
- Docker installed
- Cloudflare or Alibaba Cloud API credentials for DNS validation

### 1. Initial Setup

First, upload your certificate manually in fnOS:
**Settings → Security → Certificates → Upload**

Then find the certificate paths:

```bash
cat /usr/trim/etc/network_cert_all.conf
```

Note the `certificate` and `privateKey` paths. The directory containing them is your `SSL_DIR`.

### 2. Configure the Script

Edit `update_cert.sh` and set:

```bash
DOMAIN="your-domain.com"
DOMAIN2="*.your-domain.com"
SSL_DIR="/usr/trim/var/trim_connect/ssls/your-domain.com/<timestamp>"
ACME_DIR="/home/<your-user>/acme"

# Cloudflare
CF_Key="your_cloudflare_api_key"
CF_Email="your_email@example.com"
```

### 3. Run

```bash
sudo bash update_cert.sh
```

### 4. Refresh in UI

Visit **Settings → Security → Certificates → Service Config** in the fnOS web interface. The system will detect the updated database record and regenerate the certificate configuration.

### 5. Schedule Auto-Renewal

Add a monthly cron job:

```bash
# Run at 3:00 AM on the 1st of every month
0 3 1 * * /bin/bash /path/to/update_cert.sh >> /var/log/fnos_cert_update.log 2>&1
```

## DNS Provider Configuration

### Cloudflare

```bash
CF_Key="your_cloudflare_api_key"      # Global API Key or API Token
CF_Email="your_email@example.com"

# Uses dns_cf — no extra config needed
```

### Alibaba Cloud (阿里云)

Comment out the `CF_*` lines and uncomment:

```bash
Ali_Key="your_aliyun_api_key"
Ali_Secret="your_aliyun_api_secret"

# Also change: --dns dns_cf → --dns dns_ali in the --issue line
```

## Database Reference

The certificate state lives in PostgreSQL database `trim_connect`, table `cert`:

```sql
-- Check current cert status
SELECT domain, status, valid_from, valid_to FROM cert ORDER BY id;

-- Manually fix a certificate (if needed)
UPDATE cert SET
    valid_from = <new_notbefore_epoch_ms>,
    valid_to   = <new_notafter_epoch_ms>,
    status     = 'suc'
WHERE domain = 'your-domain.com';
```

## Diagnosis Commands

If certificates aren't switching properly, run these to triage:

```bash
# 1. Check if cert appears in config
cat /usr/trim/etc/network_cert_all.conf

# 2. Check database state
psql -U postgres -d trim_connect -c "SELECT domain, status, valid_from, valid_to, source FROM cert;"

# 3. Check actual cert expiry
openssl x509 -in /path/to/your/cert.crt -noout -dates -subject

# 4. Check file permissions (both should be 755)
ls -la /path/to/your/cert.crt /path/to/your/cert.key
```

## Related Resources

- [BUG Report (club.fnnas.com)](https://club.fnnas.com/forum.php?mod=viewthread&tid=57566)
- [Community Guide (club.fnnas.com)](https://club.fnnas.com/forum.php?mod=viewthread&tid=9593)
- [Community Script (lfgyx/fnos_certificate_update)](https://github.com/lfgyx/fnos_certificate_update)

## License

MIT
