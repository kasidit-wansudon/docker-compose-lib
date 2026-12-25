#!/usr/bin/env bash
# Runs what is inside the containers directly on this machine, for places
# without a docker daemon: the sample services, the health checks as they are
# in the compose files, and nginx.conf with php-fpm. The database servers are
# whatever version is installed here. Uses ports from PORT_BASE (10530) on.
#
#     tests/native.sh [laravel] [go] [node]
cd "$(dirname "$0")" && . ./lib.sh
base=${PORT_BASE:-10530}
only=${*:-laravel go node}

status() { curl -s -o "$tmp/body" -w '%{http_code}' "$@"; }
open() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

start_redis() { # STACK PORT   with the command of the compose file
	mkdir -p "$tmp/bin"
	for p in redis-server redis-cli; do
		real=$(PATH=${PATH#"$tmp/bin:"} command -v $p)
		opt="-p $2"
		[ $p = redis-server ] && opt="--port $2 --bind 127.0.0.1 --dir $tmp"
		# shellcheck disable=SC2016
		if [ $p = redis-server ]; then printf '#!/bin/sh\nexec %s "$@" %s\n' "$real" "$opt"; else printf '#!/bin/sh\nexec %s %s "$@"\n' "$real" "$opt"; fi >"$tmp/bin/$p"
		chmod +x "$tmp/bin/$p"
	done
	PATH=$tmp/bin:$PATH REDISCLI_AUTH=redis-pw start redis sh -c "$(shell_of "$1" redis .command)"
	redis=$pid
	wait_for open "$2"
}

redis_healthy() { PATH=$tmp/bin:$PATH REDISCLI_AUTH=$2 sh -c "$(shell_of "$1" redis .healthcheck.test)"; }

test=laravel
if [[ $only == *laravel* ]] && have nginx php php-fpm curl; then
	app=$tmp/laravel
	mkdir -p "$app/public/build" "$app/storage/app/public" "$app/public/.git" "$tmp/ini"
	echo '<?php echo "index ", $_SERVER["REQUEST_URI"], " proxy=", $_SERVER["HTTP_PROXY"] ?? "", " ", ini_get("post_max_size");' >"$app/public/index.php"
	echo '<?php echo "ran ", 6 * 7;' | tee "$app/public/other.php" >"$app/storage/app/public/upload.php"
	echo '<svg/>' >"$app/storage/app/public/a.svg"
	echo secret | tee "$app/public/.env" >"$app/public/.git/config"
	echo js >"$app/public/build/app-1a2b.js"
	ln -s ../storage/app/public "$app/public/storage"
	cp "$root/laravel/php.ini" "$tmp/ini/zz-app.ini"
	printf '[global]\nerror_log=%s/fpm.log\n[www]\nlisten=127.0.0.1:%s\npm=static\npm.max_children=2\n' "$tmp" $((base + 1)) >"$tmp/fpm.conf"
	health=$(shell_of laravel app .healthcheck.test | sed "s/9000/$((base + 1))/")
	fails "laravel: app is unhealthy before php-fpm listens" sh -c "$health"
	PHP_INI_SCAN_DIR=:$tmp/ini start php php-fpm -F -y "$tmp/fpm.conf"
	wait_for open $((base + 1))
	succeeds "laravel: app is healthy" sh -c "$health"

	sed -e "s#listen 80;#listen 127.0.0.1:$base;#" -e "s#app:9000#127.0.0.1:$((base + 1))#" -e "s#/var/www/html#$app#" "$root/laravel/nginx.conf" >"$tmp/site.conf"
	params=$(dirname "$(nginx -V 2>&1 | tr ' ' '\n' | sed -n 's/--conf-path=//p')")
	mkdir "$tmp/nginx"
	# Homebrew adds a line for HTTP_PROXY that the nginx image does not have.
	grep -v HTTP_PROXY "$params/fastcgi_params" >"$tmp/fastcgi_params"
	cat >"$tmp/nginx.conf" <<-CONF
		daemon off; pid $tmp/nginx.pid; error_log $tmp/nginx.log;
		events {}
		http {
			types { image/svg+xml svg; text/javascript js; }
			access_log off;
			client_body_temp_path $tmp/nginx/a; proxy_temp_path $tmp/nginx/b; fastcgi_temp_path $tmp/nginx/c;
			uwsgi_temp_path $tmp/nginx/d; scgi_temp_path $tmp/nginx/e;
			include $tmp/site.conf;
		}
	CONF
	start nginx-out nginx -e "$tmp/nginx.log" -c "$tmp/nginx.conf"
	wait_for open "$base"
	site=http://127.0.0.1:$base
	get() { curl -s "$@"; }
	is "laravel: any path goes to index.php" "index /shop/1?x=2 proxy= 25M" "$(get -H 'Proxy: evil' "$site/shop/1?x=2")"
	is "laravel: other PHP files do not run" 404 "$(status "$site/other.php")"
	is "laravel: nor below index.php" 404 "$(status "$site/index.php/x.php")"
	is "laravel: .env is hidden" 404 "$(status "$site/.env")"
	is "laravel: .git is hidden" 404 "$(status "$site/.git/config")"
	get "$site/storage/upload.php" >"$tmp/body"
	is "laravel: an uploaded PHP file does not run" 0 "$(grep -c 'ran 42' "$tmp/body")"
	is "laravel: an uploaded SVG cannot run scripts" 1 "$(get -i "$site/storage/a.svg" | grep -ci '^content-security-policy: sandbox')"
	is "laravel: build files are cached for ever" 1 "$(get -i "$site/build/app-1a2b.js" | grep -ci '^cache-control:.*immutable')"
	is "laravel: a missing build file is 404" 404 "$(status "$site/build/old.js")"
	head -c 27000000 /dev/zero >"$tmp/big"
	is "laravel: 27 MB are too much" 413 "$(status --data-binary "@$tmp/big" "$site/")"
	head -c 24000000 /dev/zero >"$tmp/big"
	is "laravel: 24 MB are not" 200 "$(status --data-binary "@$tmp/big" "$site/")"
fi

test=go
if [[ $only == *go* ]] && have go mysqld mysqladmin mysql redis-server curl; then
	my=$((base + 2)) red=$((base + 3)) web=$((base + 4))
	mysqld --no-defaults --initialize-insecure --datadir="$tmp/mysql" >"$tmp/init.log" 2>&1
	run_mysql() { start mysql mysqld --no-defaults --datadir="$tmp/mysql" --socket="$tmp/my.sock" --pid-file="$tmp/my.pid" --mysqlx=OFF --port=$my --bind-address=127.0.0.1 "$@"; mysql=$pid; wait_for mysqladmin --no-defaults ping -S "$tmp/my.sock"; }
	mysql_healthy() { MYSQL_TCP_PORT=$my sh -c "$(shell_of go-service mysql .healthcheck.test)"; }
	run_mysql --skip-networking
	fails "go: MySQL is unhealthy while the image sets itself up" mysql_healthy
	mysql --no-defaults -uroot -S "$tmp/my.sock" -e "CREATE DATABASE app; CREATE USER app@'%' IDENTIFIED BY 'app-pw'; GRANT ALL ON app.* TO app@'%'"
	stop "$mysql"
	run_mysql
	wait_for open $my
	succeeds "go: MySQL is healthy" mysql_healthy
	start_redis go-service $red
	succeeds "go: Redis is healthy" redis_healthy go-service redis-pw
	fails "go: Redis with another password is not" redis_healthy go-service wrong

	(cd "$root/go-service" && go vet . && CGO_ENABLED=0 go build -o "$tmp/app" .) || failed=$((failed + 1))
	export DB_ADDR=127.0.0.1:$my DB_DATABASE=app DB_USERNAME=app DB_PASSWORD=app-pw REDIS_ADDR=127.0.0.1:$red REDIS_PASSWORD=redis-pw LISTEN_ADDR=:$web
	start app "$tmp/app"
	app=$pid
	wait_for open $web
	url=http://127.0.0.1:$web
	succeeds "go: app is healthy" "$tmp/app" healthcheck
	is "go: add a note" 201 "$(status -d '{"text":"first"}' $url/notes)"
	is "go: too long" 400 "$(status -d "{\"text\":\"$(printf '%0501d' 0)\"}" $url/notes)"
	is "go: list" '["first"]' "$(curl -s $url/notes)"
	is "go: list again, from the cache" 1 "$(curl -si $url/notes | grep -ci '^x-cache: hit')"
	status -d '{"text":"second"}' $url/notes >/dev/null
	is "go: a new note is seen at once" '["second","first"]' "$(curl -s $url/notes)"
	kill -STOP "$redis"
	is "go: Redis that hangs costs little time" '["second","first"]' "$(curl -s -m 3 $url/notes)"
	kill -CONT "$redis"
	stop "$redis"
	is "go: works without Redis" '["second","first"]' "$(curl -s $url/notes)"
	is "go: is healthy without Redis" '200 {"mysql":"ok","redis":"down"}' "$(status $url/healthz) $(cat "$tmp/body")"
	stop "$mysql"
	is "go: is unhealthy without MySQL" 503 "$(status $url/healthz)"
	fails "go: and Docker is told" "$tmp/app" healthcheck
	stop "$app"
	is "go: ends cleanly" 0 $?
fi

test=node
if [[ $only == *node* ]] && have node npm mongod mongosh redis-server curl; then
	mon=$((base + 5)) red=$((base + 6)) web=$((base + 7))
	mkdir "$tmp/mongo"
	[ -d "$root/nodejs/node_modules" ] || (cd "$root/nodejs" && npm ci --silent)
	run_mongo() { start mongo mongod --dbpath "$tmp/mongo" --port $mon --bind_ip 127.0.0.1 --unixSocketPrefix "$tmp" "$@"; mongo=$pid; wait_for open $mon; }
	# The steps of the image on its first start.
	run_mongo
	mongosh --quiet --port $mon admin --eval 'db.createUser({ user: "root", pwd: "root-pw", roles: ["root"] })' >"$tmp/init.log"
	MONGO_INITDB_DATABASE=app APP_USERNAME=app APP_PASSWORD=app-pw mongosh --quiet --port $mon "$root/nodejs/mongo-init/user.js" >>"$tmp/init.log" 2>&1
	stop "$mongo"
	run_mongo --auth
	health=$(shell_of nodejs mongo .healthcheck.test | sed "s/27017/$mon/")
	succeeds "node: MongoDB is healthy" env HOSTNAME=127.0.0.1 sh -c "$health"
	fails "node: MongoDB is unhealthy where only the temporary server listens" env HOSTNAME=127.0.0.2 sh -c "${health/\/\" --eval/\/?serverSelectionTimeoutMS=1000\" --eval}"
	start_redis nodejs $red
	succeeds "node: Redis is healthy" redis_healthy nodejs redis-pw

	export DB_HOST=127.0.0.1:$mon DB_DATABASE=app DB_USERNAME=app DB_PASSWORD=app-pw REDIS_HOST=127.0.0.1:$red REDIS_PASSWORD=redis-pw PORT=$web
	start app node "$root/nodejs/server.js"
	app=$pid
	wait_for open $web
	url=http://127.0.0.1:$web
	health=$(shell_of nodejs app .healthcheck.test | sed "s/3000/$web/")
	succeeds "node: app is healthy" sh -c "$health"
	is "node: add a note" 201 "$(status -d '{"text":"first"}' $url/notes)"
	is "node: list" '["first"]' "$(curl -s $url/notes)"
	is "node: not a text" 400 "$(status -d '{"text":{"$ne":1}}' $url/notes)"
	is "node: broken JSON" 400 "$(status -d '{' $url/notes)"
	head -c 200000 /dev/zero | tr '\0' x >"$tmp/big"
	is "node: far too much" 400 "$(status --data-binary "@$tmp/big" $url/notes)"
	is "node: 500 characters of three bytes" 201 "$(status -d "{\"text\":\"$(printf 'ก%.0s' $(seq 500))\"}" $url/notes)"
	# The limit counts per minute of the clock: do not start at the end of one.
	while [ "$(date +%S)" -gt 40 ]; do sleep 1; done
	for _ in $(seq 31); do last=$(status -d '{"text":"x"}' $url/notes); done
	is "node: more than 30 in a minute" 429 "$last"
	stop "$redis"
	is "node: works without Redis" 201 "$(status -d '{"text":"last"}' $url/notes)"
	is "node: is healthy without Redis" '200 {"mongo":"ok","redis":"down"}' "$(status $url/healthz) $(cat "$tmp/body")"
	stop "$mongo"
	is "node: is unhealthy without MongoDB" 503 "$(status $url/healthz)"
	fails "node: and Docker is told" sh -c "$health"
	stop "$app"
	is "node: ends cleanly" 0 $?
fi
