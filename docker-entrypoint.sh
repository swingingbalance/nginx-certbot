#!/bin/sh
set -eu

# 中文注释：入口脚本整体流程说明。
# 容器启动流程：
# 1. 根据环境变量渲染 nginx 配置。
# 2. 先用 HTTP-only 配置启动 nginx，让 certbot 能完成 HTTP-01 校验。
# 3. 首次证书申请成功后切换到 HTTPS 配置并 reload nginx。
# 4. 后台定时执行 certbot renew，续期成功后自动 reload nginx。

# 统一日志格式，方便在 docker logs 中查看启动、申请、续期状态。
log() {
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*"
}

# 把 true/false 类环境变量解析成布尔值，兼容 true、yes、1、on 等写法。
is_true() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
        1|true|yes|y|on) return 0 ;;
        *) return 1 ;;
    esac
}

# CERTBOT_DOMAINS 支持逗号或空格分隔，这里统一转成空格分隔。
normalize_domains() {
    printf '%s' "${CERTBOT_DOMAINS:-}" | tr ',' ' ' | xargs
}

# 把域名列表转换成 certbot 需要的多个 -d 参数。
build_domain_args() {
    domain_args=""
    for domain in $DOMAIN_LIST; do
        domain_args="$domain_args -d $domain"
    done
    printf '%s' "$domain_args"
}

# 
# 使用 envsubst 渲染 nginx 模板。
# 这里只替换我们明确列出的变量，避免误替换 nginx 自带变量，例如 $host、$request_uri。
render_nginx_config() {
    template="$1"
    export CERTBOT_SERVER_NAMES PRIMARY_DOMAIN UPSTREAM NGINX_CLIENT_MAX_BODY_SIZE
    export NGINX_PROXY_CONNECT_TIMEOUT NGINX_PROXY_SEND_TIMEOUT NGINX_PROXY_READ_TIMEOUT
    envsubst '${CERTBOT_SERVER_NAMES} ${PRIMARY_DOMAIN} ${UPSTREAM} ${NGINX_CLIENT_MAX_BODY_SIZE} ${NGINX_PROXY_CONNECT_TIMEOUT} ${NGINX_PROXY_SEND_TIMEOUT} ${NGINX_PROXY_READ_TIMEOUT}' \
        < "/etc/nginx/templates/${template}" \
        > /etc/nginx/conf.d/default.conf
}

# 申请证书前检查必填项，避免 certbot 交互式卡住容器。
require_certbot_settings() {
    if [ -z "$DOMAIN_LIST" ]; then
        return 0
    fi

    if [ -z "${CERTBOT_EMAIL:-}" ]; then
        log "CERTBOT_EMAIL is required when CERTBOT_DOMAINS is set"
        exit 1
    fi

    if ! is_true "${CERTBOT_AGREE_TOS:-false}"; then
        log "Set CERTBOT_AGREE_TOS=true to accept the Let's Encrypt subscriber agreement"
        exit 1
    fi
}

# 判断主域名证书是否已经存在；存在则容器重启时直接复用，不重复申请。
certificate_exists() {
    [ -s "/etc/letsencrypt/live/${PRIMARY_DOMAIN}/fullchain.pem" ] \
        && [ -s "/etc/letsencrypt/live/${PRIMARY_DOMAIN}/privkey.pem" ]
}

# 
# 首次启动时申请证书。
# nginx 必须先运行 HTTP-only 配置，否则 Let's Encrypt 无法访问 challenge 文件。
obtain_initial_certificate() {
    if [ -z "$DOMAIN_LIST" ]; then
        log "CERTBOT_DOMAINS is empty; starting nginx without certificate automation"
        return 0
    fi

    if certificate_exists; then
        log "Existing certificate found for ${PRIMARY_DOMAIN}"
        return 0
    fi

    staging_arg=""
    if is_true "${CERTBOT_STAGING:-false}"; then
        staging_arg="--staging"
        log "Using Let's Encrypt staging environment"
    fi

    domain_args="$(build_domain_args)"
    log "Requesting certificate for:${DOMAIN_LIST}"
    # shellcheck disable=SC2086
    certbot certonly \
        --webroot \
        --webroot-path /var/www/certbot \
        --non-interactive \
        --agree-tos \
        --email "${CERTBOT_EMAIL}" \
        --rsa-key-size "${CERTBOT_RSA_KEY_SIZE:-4096}" \
        --cert-name "${PRIMARY_DOMAIN}" \
        $staging_arg \
        $domain_args \
        ${CERTBOT_EXTRA_ARGS:-}
}

# 
# 后台续期循环。
# certbot renew 只会在证书接近到期时真正续期；这里定时执行是 certbot 官方推荐的运行方式。
renew_loop() {
    if [ -z "$DOMAIN_LIST" ]; then
        return 0
    fi

    interval="${CERTBOT_RENEW_INTERVAL_SECONDS:-43200}"
    while :; do
        sleep "$interval" &
        wait "$!" || return 0

        log "Running certbot renew"
        # shellcheck disable=SC2086
        if certbot renew \
            --webroot \
            --webroot-path /var/www/certbot \
            --quiet \
            --deploy-hook "nginx -s reload" \
            ${CERTBOT_EXTRA_ARGS:-}; then
            log "Renewal check finished"
        else
            log "Renewal check failed; nginx continues with the current certificate"
        fi
    done
}

# 如果用户传入的不是 nginx 命令，则直接执行用户命令，方便调试容器。
if [ "${1:-}" != "nginx" ]; then
    exec "$@"
fi

# 设置默认环境变量，未在 docker-compose.yml 中声明时使用这些默认值。
: "${CERTBOT_DOMAINS:=}"
: "${UPSTREAM:=http://app:8080}"
: "${NGINX_CLIENT_MAX_BODY_SIZE:=64m}"
: "${NGINX_PROXY_CONNECT_TIMEOUT:=60s}"
: "${NGINX_PROXY_SEND_TIMEOUT:=3600s}"
: "${NGINX_PROXY_READ_TIMEOUT:=3600s}"

# 
# 第一个域名作为证书名称和 /etc/letsencrypt/live/<域名>/ 目录名。
# 注意不要使用 set -- 解析域名，避免覆盖 Docker 传进来的 nginx 启动参数。
DOMAIN_LIST="$(normalize_domains)"
if [ -n "$DOMAIN_LIST" ]; then
    PRIMARY_DOMAIN=""
    for domain in $DOMAIN_LIST; do
        PRIMARY_DOMAIN="$domain"
        break
    done
    CERTBOT_SERVER_NAMES="$DOMAIN_LIST"
else
    PRIMARY_DOMAIN="localhost"
    CERTBOT_SERVER_NAMES="_"
fi

require_certbot_settings
render_nginx_config "http-only.conf.template"
nginx -t

# 先启动 nginx，certbot 随后通过 webroot 写入并校验 challenge 文件。
"$@" &
NGINX_PID="$!"
RENEW_PID=""

# 容器收到停止信号时，同时停止续期循环和 nginx，避免残留子进程。
shutdown() {
    log "Stopping nginx-certbot container"
    if [ -n "$RENEW_PID" ]; then
        kill "$RENEW_PID" 2>/dev/null || true
    fi
    kill "$NGINX_PID" 2>/dev/null || true
    wait "$NGINX_PID" 2>/dev/null || true
}

trap shutdown INT TERM

# 给 nginx 留一点启动时间，然后执行首次证书申请。
sleep 2
obtain_initial_certificate

# 有域名时切换到 HTTPS 配置；没有域名时保持 HTTP-only 便于本地调试。
if [ -n "$DOMAIN_LIST" ]; then
    render_nginx_config "https.conf.template"
    nginx -t
    nginx -s reload
    renew_loop &
    RENEW_PID="$!"
fi

# 等待 nginx 主进程，保持容器前台运行。
wait "$NGINX_PID"
