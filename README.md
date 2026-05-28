# nginx + certbot 自动申请和续期镜像

这个项目提供一个 `nginx + certbot` 单容器镜像，使用 HTTP-01 webroot 方式向 Let's Encrypt 申请 TLS 证书，并在后台自动续期。它适合普通域名、`www` 子域名、SSE、AI token 流、长轮询和 WebSocket 反代场景。

> 这里的“注册”指申请/注册 TLS 证书，不是购买或注册域名。域名需要先解析到运行容器的服务器公网 IP。

## 功能特性

- 自动申请 Let's Encrypt 证书。
- 自动执行 `certbot renew` 并在证书更新后 reload nginx。
- 环境变量统一写在 `.env`，每一项都有中文注释。
- nginx 模板包含详细中文注释，并显式声明 `charset utf-8`。
- 默认关闭代理缓冲，适合流式响应和长连接。
- 证书目录和 ACME challenge 目录通过 volume 持久化。

## 项目结构

```text
.
├── .env                              # 统一环境配置文件，部署时主要修改这里
├── .editorconfig                     # UTF-8 和 LF 行尾约束
├── Dockerfile                        # 构建 nginx + certbot 镜像
├── docker-compose.yml                # 本地或服务器部署示例
├── docker-entrypoint.sh              # 容器启动、申请证书、续期循环逻辑
├── templates/
│   ├── http-only.conf.template       # 首次申请证书前使用的 HTTP 配置
│   └── https.conf.template           # 证书申请成功后使用的 HTTPS 配置
└── tests/
    └── verify.ps1                    # 静态验证脚本
```

## 工作方式

1. 容器启动时读取 `.env` 中的配置。
2. `docker-entrypoint.sh` 先渲染 `http-only.conf.template`，让 nginx 监听 80 端口。
3. certbot 使用 `/var/www/certbot` 完成 HTTP-01 challenge。
4. 证书申请成功后，入口脚本切换到 `https.conf.template` 并 reload nginx。
5. 后台按 `CERTBOT_RENEW_INTERVAL_SECONDS` 定时执行 `certbot renew`。
6. 续期成功后，certbot deploy hook 会自动 reload nginx。

## 部署检查清单

部署前请确认：

- `CERTBOT_DOMAINS` 中所有域名都已经解析到当前服务器公网 IP。
- 服务器安全组、防火墙、云厂商入站规则已开放 80 和 443。
- 80 端口没有被宿主机上的其他 nginx、Apache 或网关占用。
- 如果前面有 CDN 或负载均衡，`/.well-known/acme-challenge/` 必须能转发到本容器。
- 第一次正式申请前建议先把 `CERTBOT_STAGING=true`，验证通过后再改回 `false`。
- `/etc/letsencrypt` 必须持久化，否则重建容器会重复申请证书。

## 快速使用

先编辑 [.env](./.env)：

```dotenv
CERTBOT_DOMAINS=example.com,www.example.com
CERTBOT_EMAIL=admin@example.com
CERTBOT_AGREE_TOS=true
CERTBOT_STAGING=true
UPSTREAM=http://app:80
```

启动：

```bash
docker compose up -d --build
```

观察日志：

```bash
docker compose logs -f nginx-certbot
```

确认 staging 证书申请流程正常后，修改 `.env`：

```dotenv
CERTBOT_STAGING=false
```

重新创建容器申请正式证书：

```bash
docker compose up -d --force-recreate
```

## 环境变量

所有环境变量统一写在 [.env](./.env)，`docker-compose.yml` 通过 `env_file` 注入容器。

| 变量 | 必填 | 示例/默认值 | 说明 |
| --- | --- | --- | --- |
| `CERTBOT_DOMAINS` | 是 | `example.com,www.example.com` | 证书域名列表，逗号或空格分隔。第一个域名作为证书目录名。 |
| `CERTBOT_EMAIL` | 是 | `admin@example.com` | Let's Encrypt 账户邮箱，用于到期提醒和安全通知。 |
| `CERTBOT_AGREE_TOS` | 是 | `true` | 必须为 `true`，表示同意 Let's Encrypt Subscriber Agreement。 |
| `CERTBOT_STAGING` | 否 | `false` | 为 `true` 时使用 Let's Encrypt staging 环境，适合首次测试。 |
| `CERTBOT_RSA_KEY_SIZE` | 否 | `4096` | RSA 私钥长度。 |
| `CERTBOT_RENEW_INTERVAL_SECONDS` | 否 | `43200` | 续期检查间隔，默认 12 小时。 |
| `CERTBOT_EXTRA_ARGS` | 否 | 空 | 透传给 `certbot certonly` 和 `certbot renew` 的额外参数。 |
| `UPSTREAM` | 否 | `http://app:80` | nginx 反代的业务服务地址。 |
| `NGINX_CLIENT_MAX_BODY_SIZE` | 否 | `64m` | nginx 请求体大小限制。 |
| `NGINX_PROXY_CONNECT_TIMEOUT` | 否 | `60s` | nginx 连接后端的超时时间。 |
| `NGINX_PROXY_SEND_TIMEOUT` | 否 | `3600s` | nginx 向后端发送请求的超时时间。 |
| `NGINX_PROXY_READ_TIMEOUT` | 否 | `3600s` | nginx 等待后端响应的超时时间，流式接口通常需要拉长。 |
| `TZ` | 否 | `Asia/Shanghai` | 容器日志时区。 |

## 流式数据代理

模板默认适配 SSE、AI token 流、长轮询和 WebSocket：

```nginx
proxy_buffering off;
proxy_request_buffering off;
gzip off;
add_header X-Accel-Buffering no always;
proxy_read_timeout 3600s;
```

这些配置的作用：

- `proxy_buffering off`：后端每次 flush 的数据尽快转发给客户端。
- `proxy_request_buffering off`：请求体不先落 nginx 缓冲，适合上传流或边传边处理。
- `gzip off`：避免压缩层合并小块响应，影响实时性。
- `X-Accel-Buffering: no`：显式关闭兼容组件的响应缓冲。
- `proxy_read_timeout`：避免长时间流式连接被 nginx 提前断开。

## 目录和持久化

`docker-compose.yml` 已经配置了两个 volume：

```yaml
volumes:
  - letsencrypt:/etc/letsencrypt
  - certbot-webroot:/var/www/certbot
```

目录说明：

- `/etc/letsencrypt`：保存证书、账户、续期配置，必须持久化。
- `/var/www/certbot`：HTTP-01 challenge 文件目录，nginx 和 certbot 共用。

## 运维命令

构建镜像：

```bash
docker compose build
```

启动或更新服务：

```bash
docker compose up -d
```

查看日志：

```bash
docker compose logs -f nginx-certbot
```

测试续期流程：

```bash
docker compose exec nginx-certbot certbot renew --dry-run
```

检查 nginx 配置：

```bash
docker compose exec nginx-certbot nginx -t
```

手动 reload nginx：

```bash
docker compose exec nginx-certbot nginx -s reload
```

查看已申请证书：

```bash
docker compose exec nginx-certbot certbot certificates
```

## 常见问题

### 证书申请失败，提示 unauthorized

通常是域名没有正确解析到当前服务器，或者 80 端口无法从公网访问。检查 DNS、云安全组、防火墙、CDN 回源和负载均衡规则。

### `/.well-known/acme-challenge/` 返回 404

确认请求确实到达了本容器的 80 端口。这个路径必须由 nginx 直接读取 `/var/www/certbot`，不能被转发到业务后端。

### HTTPS 没起来

首次申请证书成功前不会启用 HTTPS 模板。查看日志确认 certbot 是否成功申请证书，并检查 `/etc/letsencrypt/live/<主域名>/fullchain.pem` 是否存在。

### 业务接口返回 502

检查 `.env` 中的 `UPSTREAM` 是否能从 nginx 容器访问。例如 docker compose 服务名是 `api`、端口是 `3000`，应写成 `UPSTREAM=http://api:3000`。

### 流式接口一段时间后断开

调高 `.env` 中的 `NGINX_PROXY_READ_TIMEOUT` 和 `NGINX_PROXY_SEND_TIMEOUT`。如果前面还有 CDN、网关或负载均衡，也要检查它们的长连接超时。

### 中文乱码

项目文件按 UTF-8 保存，nginx 模板设置了 `charset utf-8`，Dockerfile 设置了 `LANG=C.UTF-8`。如果后端响应仍乱码，检查后端响应头是否正确，例如 `Content-Type: text/event-stream; charset=utf-8` 或 `Content-Type: application/json; charset=utf-8`。

## 什么时候不用 HTTP-01

- 需要 `*.example.com` 泛域名证书：使用 DNS-01。
- 不能开放 80 端口：使用 DNS-01 或 TLS-ALPN-01。
- 证书申请必须完全自动化且域名经常变化：优先考虑 DNS-01。
- 有严格容器职责隔离要求：使用 nginx 容器 + certbot sidecar，共享 `/etc/letsencrypt` 和 `/var/www/certbot`。

## 编码约定

- 所有文本文件使用 UTF-8。
- shell 脚本使用 LF 行尾，避免 Linux 容器中出现 `/bin/sh^M`。
- `.editorconfig` 已经声明 `charset = utf-8` 和 `end_of_line = lf`。

## 单独构建镜像

不使用 compose 时可以单独构建：

```bash
docker build -t nginx-certbot-auto:local .
```
