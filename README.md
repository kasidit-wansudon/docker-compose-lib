# docker-compose-lib

Compose files for one server, with the details that usually go wrong already done: secrets that must be set, health checks that tell the truth, databases that nobody outside can reach, logs that do not fill the disk.

Each folder works alone. Copy the one you need.

| Folder | What runs | Open port |
|---|---|---|
| [`laravel/`](laravel) | nginx, PHP 8.5-FPM, queue worker, scheduler, migrations, MySQL 8.4, Redis | 80 |
| [`go-service/`](go-service) | a small Go service, MySQL 8.4, Redis as cache | 8080 |
| [`nodejs/`](nodejs) | a small Node.js 24 service, MongoDB 8, Redis for a rate limit | 3000 |
| [`monitoring/`](monitoring) | Prometheus, Grafana with a dashboard, node-exporter, alert rules | 9090, 3000 (this machine only) |
| [`databases/mysql/`](databases/mysql) | MySQL 8.4, phpMyAdmin | 3306, 8080 (this machine only) |
| [`databases/redis/`](databases/redis) | Redis 8, RedisInsight | 6379, 8001 (this machine only) |

## Quick start

`new-env` writes `.env` from `.env.example` and fills in random passwords. It never touches an `.env` that is there.

```bash
git clone https://github.com/kasidit-wansudon/docker-compose-lib
cd docker-compose-lib

./new-env go-service
docker compose -f go-service/docker-compose.yml up -d --build --wait
curl -d '{"text":"hello"}' localhost:8080/notes
curl localhost:8080/notes
```

The Go and Node.js folders contain a service of less than 200 lines to replace with yours: it shows a health route that knows what is essential (the database) and what is not (the cache), and an end that lets running requests finish.

### Laravel

The folder becomes `docker/` in your project:

```bash
cp -R laravel ~/my-app/docker
./new-env ~/my-app/docker
cd ~/my-app
docker compose -f docker/docker-compose.yml up -d --build
```

- Set `COMPOSE_PROJECT_NAME`, `APP_URL` and `HTTP_PORT` in `docker/.env`. Volumes are named after the project name, so two projects need two names.
- Settings that only your application knows (mail, S3, API keys) go into `docker/app.env`.
- The code is inside the images. Run the same command again to deploy a change: it builds, migrates, and then replaces the containers. That takes some seconds in which requests fail.
- Uploads (`storage/app`) are in a volume that nginx may only read.
- It needs the health route `/up` (Laravel 11 or newer) and a `build` script in `package.json`.

## Details

- **A missing secret stops everything.** `${DB_PASSWORD:?}` gives an error instead of a database with an empty password.
- **Health checks do not believe the first start.** The MySQL and MongoDB images start a temporary server, create users and stop it again. The checks ask in a way that only the final server answers, so nothing connects too early. `redis-cli ping` reports success even with a wrong password, therefore the answer is compared.
- **The database network is `internal`.** MySQL, MongoDB and Redis in the three application stacks have no port on the host and no way to the internet.
- **Redis for jobs is not Redis for a cache.** In Laravel it writes to disk and refuses new data when memory is short, otherwise jobs would be lost. In the other two it drops what was not used for the longest time.
- **nginx asks for the address of PHP again.** Otherwise it answers 502 after only the PHP container was replaced.
- **Files uploaded by users** are never run as PHP and are sent with a policy that stops scripts in SVG and HTML.
- **Disk alerts look at the trend**, not only at the percentage.

## Limits

- For one machine. There is no TLS: put a proxy with a certificate in front, and set `HTTP_PORT=127.0.0.1:8080` so that only the proxy reaches the stack. Your code then has to be told to trust that proxy: `trustProxies` in Laravel, and in the Node.js service the address that the limit counts. Docker opens published ports past `ufw`.
- No backups. Volumes survive `docker compose down` but not `down -v` or a broken disk.
- Alerts are shown in Prometheus and Grafana. Nobody gets a message until you connect Alertmanager or a Grafana contact point.
- node-exporter runs in a container and does not report network traffic. It needs Linux.
- `databases/` is for development. RedisInsight has no login.
- Versions are fixed to the minor release. Moving to a newer one is your decision; read the upgrade notes of MySQL and MongoDB first.

## Tests

```bash
tests/config.sh       # rules for all files: docker compose, jq
tests/monitoring.sh   # configuration, alerts, dashboard queries: promtool, jq
tests/native.sh       # the parts without Docker, see below
tests/images.sh       # does every image exist for amd64 and arm64: network
```

`native.sh` runs on the machine itself what would run in the containers: both services against real MySQL, MongoDB and Redis, `nginx.conf` with a real php-fpm, and every health check exactly as it is written in the compose file, also in the moments when it has to fail. It skips what is not installed.

**Not tested:** the stacks as a whole. They were written on a machine without a Docker daemon, so no image was built and no `docker compose up` was run there. The build commands of the Laravel image were run by hand with a new Laravel 13 project and PHP 8.5, except for installing the PHP extensions. If something does not start for you, please open an issue.

## License

MIT
