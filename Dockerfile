FROM nginx:alpine

# 设置容器默认语言环境为 UTF-8，避免脚本日志或 nginx 错误页中出现中文乱码。
ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8

# 
# - certbot 用于向 Let's Encrypt 申请和续期证书。
# - gettext 提供 envsubst，用来把模板里的环境变量渲染成 nginx 配置。
# - tzdata 让容器日志时间可按挂载/环境变量调整。
RUN apk add --no-cache \
        bash \
        certbot \
        curl \
        gettext \
        openssl \
        tzdata \
    && mkdir -p /var/www/certbot /etc/letsencrypt /var/log/letsencrypt

# 模板会在容器启动时由 docker-entrypoint.sh 渲染到 /etc/nginx/conf.d/default.conf。
COPY templates/ /etc/nginx/templates/
COPY docker-entrypoint.sh /docker-entrypoint.sh

RUN chmod +x /docker-entrypoint.sh

EXPOSE 80 443

# 证书目录必须持久化，否则容器重建后会重新申请证书，容易触发 Let's Encrypt 频率限制。
VOLUME ["/etc/letsencrypt", "/var/www/certbot"]

ENTRYPOINT ["/docker-entrypoint.sh"]
CMD ["nginx", "-g", "daemon off;"]
