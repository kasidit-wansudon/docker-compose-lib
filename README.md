# docker-compose-lib

Production-ready Docker Compose templates for common stacks. Laravel, Go microservices, Node.js, and monitoring (Prometheus + Grafana). Copy, configure, and run.

[![Docker](https://img.shields.io/badge/Docker-Compose-blue)](https://docs.docker.com/compose/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

## Available Templates

| Template | Services | Port |
|----------|----------|------|
| `laravel/` | PHP 8.3-FPM + Nginx + MySQL 8 + Redis | 80, 443 |
| `go-service/` | Go app + MySQL 8 + Redis | 8080 |
| `nodejs/` | Node.js + MongoDB + Redis | 3000 |
| `monitoring/` | Prometheus + Grafana + node-exporter | 9090, 3000 |
| `databases/mysql/` | MySQL 8 + phpMyAdmin | 3306, 8080 |
| `databases/redis/` | Redis 7 + RedisInsight | 6379, 8001 |

## Quick Start

```bash
# Laravel stack
cp laravel/.env.example laravel/.env
docker compose -f laravel/docker-compose.yml up -d

# Go microservice
cp go-service/.env.example go-service/.env
docker compose -f go-service/docker-compose.yml up -d
```

## Laravel Template

```yaml
# laravel/docker-compose.yml
services:
  app:
    build:
      context: .
      dockerfile: Dockerfile   # PHP 8.3-FPM + extensions
    volumes:
      - .:/var/www/html
      - ./storage:/var/www/html/storage
    environment:
      - APP_ENV=production
    depends_on: [mysql, redis]

  nginx:
    image: nginx:1.25-alpine
    ports: ["80:80", "443:443"]
    volumes:
      - .:/var/www/html
      - ./nginx.conf:/etc/nginx/conf.d/default.conf
    depends_on: [app]

  mysql:
    image: mysql:8.0
    environment:
      MYSQL_ROOT_PASSWORD: ${DB_ROOT_PASSWORD}
      MYSQL_DATABASE: ${DB_DATABASE}
      MYSQL_USER: ${DB_USERNAME}
      MYSQL_PASSWORD: ${DB_PASSWORD}
    volumes:
      - mysql_data:/var/lib/mysql
    ports: ["3306:3306"]

  redis:
    image: redis:7-alpine
    command: redis-server --requirepass ${REDIS_PASSWORD}
    volumes:
      - redis_data:/data

volumes:
  mysql_data:
  redis_data:
```

## Monitoring Template

```yaml
# monitoring/docker-compose.yml
services:
  prometheus:
    image: prom/prometheus:v2.50.0
    volumes:
      - ./prometheus.yml:/etc/prometheus/prometheus.yml
      - prometheus_data:/prometheus
    ports: ["9090:9090"]

  grafana:
    image: grafana/grafana:10.3.0
    environment:
      GF_SECURITY_ADMIN_PASSWORD: ${GRAFANA_PASSWORD}
    volumes:
      - grafana_data:/var/lib/grafana
    ports: ["3000:3000"]
    depends_on: [prometheus]

  node-exporter:
    image: prom/node-exporter:v1.7.0
    pid: host
    volumes:
      - /proc:/host/proc:ro
      - /sys:/host/sys:ro
```

## PHP Dockerfile

```dockerfile
# laravel/Dockerfile
FROM php:8.3-fpm-alpine

RUN docker-php-ext-install pdo pdo_mysql bcmath opcache \
    && pecl install redis \
    && docker-php-ext-enable redis

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

WORKDIR /var/www/html
COPY . .
RUN composer install --no-dev --optimize-autoloader
```

## Related Projects

- [k8s-helm-charts](https://github.com/kasidit-wansudon/k8s-helm-charts)
- [deploy-kit](https://github.com/kasidit-wansudon/deploy-kit)

## License

MIT
