#!/usr/bin/env bash
# Rules for all compose files. Needs docker compose and jq, but no daemon.
cd "$(dirname "$0")" && . ./lib.sh

stacks="laravel go-service nodejs monitoring databases/mysql databases/redis"
apps="laravel go-service nodejs"

# rule NAME JQ   JQ prints the services that break the rule
rule() { is "$stack: $1" "" "$(jq -r "$2" "$tmp/config.json" | tr '\n' ' ')"; }
each='.services | to_entries[] | select('
name=') | .key'

for stack in $stacks; do
	config "$stack" >"$tmp/config.json" || { failed=1; continue; }

	rule "images have a version" "$each"'(.value.build | not) and (.value.image | test(":v?[0-9]+\\.[0-9]+") | not)'"$name"
	rule "there is a health check" "$each"'(.value.healthcheck | not) and (.key | IN("migrate", "queue", "scheduler", "phpmyadmin", "redisinsight") | not)'"$name"
	# The image gives up root only when the command is redis-server itself.
	rule "Redis does not run as root" "$each"'.key == "redis" and .value.command[0] != "redis-server"'"$name"
	rule "restart after a crash" "$each"'.key != "migrate" and .value.restart != "unless-stopped"'"$name"
	rule "memory is limited" "$each"'.value.mem_limit | not'"$name"
	rule "nobody waits for a container that is only started" \
		'.services | to_entries[] | .key as $k | .value.depends_on // {} | to_entries[] | select(.value.condition == "service_started") | $k'
	rule "who is waited for can become healthy" \
		'.services as $s | .services[].depends_on // {} | to_entries[] | select(.value.condition == "service_healthy" and ($s[.key].healthcheck | not)) | .key'
	rule "databases are not open to others" \
		'.services | to_entries[] | select(.key | test("^(mysql|mongo|redis|redisinsight|phpmyadmin|prometheus|grafana)$")) | select(any(.value.ports[]?; .host_ip != "127.0.0.1")) | .key'

	# Without secrets nothing starts, instead of starting with empty ones.
	for secret in $(sed -nE 's/^(APP_KEY|[A-Z_]+_PASSWORD)=$/\1/p' "$root/$stack/.env.example"); do
		fails "$stack: an empty $secret is refused" config "$stack" "$secret="
	done
	missing=$(jq -r '.services[].volumes[]? | select(.type == "bind" and .source != "/") | .source' "$tmp/config.json" | while read -r f; do [ -e "$f" ] || echo "$f"; done)
	is "$stack: mounted files exist" "" "$missing"
done

for stack in $apps; do
	config "$stack" >"$tmp/config.json"
	rule "database has no port and no way out" "$each"'(.key | test("^(mysql|mongo|redis)$")) and ((.value.ports // []) != [] or (.value.networks | keys) != ["backend"])'"$name"
	is "$stack: backend is internal" true "$(jq .networks.backend.internal "$tmp/config.json")"
	rule "logs cannot fill the disk" "$each"'.value.logging.options["max-size"] | not'"$name"
	rule "no new privileges" "$each"'.value.security_opt != ["no-new-privileges:true"]'"$name"
	rule "root password stays in the database" "$each"'(.key | test("^(mysql|mongo)$") | not) and (.value | tostring | contains("root-pw"))'"$name"
done

test="new-env"
cp -R "$root/laravel" "$tmp/laravel"
rm -f "$tmp/laravel/.env"
succeeds "new-env writes a file" "$root/new-env" "$tmp/laravel"
env=$tmp/laravel/.env
is "new-env: only the owner can read it" "-rw-------" "$(ls -l "$env" | cut -c1-10)"
is "new-env: three different passwords" 3 "$(grep -oE '_PASSWORD=[0-9a-f]{48}$' "$env" | sort -u | wc -l | tr -d ' ')"
is "new-env: APP_KEY has 32 bytes" 32 "$(sed -n 's/^APP_KEY=base64://p' "$env" | openssl base64 -d -A | wc -c | tr -d ' ')"
is "new-env: other lines stay" "$(grep -vE '^(APP_KEY|.*_PASSWORD)=' "$root/laravel/.env.example")" "$(grep -vE '^(APP_KEY|.*_PASSWORD)=' "$env")"
succeeds "new-env: compose accepts it" docker compose -f "$tmp/laravel/docker-compose.yml" config -q
before=$(cat "$env")
fails "new-env does not overwrite" "$root/new-env" "$tmp/laravel"
is "new-env: the old file is the same" "$before" "$(cat "$env")"
