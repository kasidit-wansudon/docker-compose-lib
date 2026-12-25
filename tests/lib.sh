# Helpers for the tests: every check prints one line, stop_all ends what a test
# has started.
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/compose-lib.XXXXXX")
failed=0
pids=()

# is NAME WANT GOT
is() {
	if [ "$2" = "$3" ]; then
		echo "ok      $1"
	else
		echo "FAILED  $1: want '$2', got '$3'"
		failed=$((failed + 1))
	fi
}

# succeeds NAME COMMAND...    fails NAME COMMAND...
succeeds() { local n=$1; shift; if "$@" >"$tmp/out" 2>&1; then is "$n" 0 0; else is "$n" 0 "$? $(tail -n 3 "$tmp/out")"; fi; }
fails() { local n=$1; shift; if "$@" >"$tmp/out" 2>&1; then is "$n" "an error" "none"; else is "$n" 0 0; fi; }

# start LOGNAME COMMAND...   runs in the background, the pid is in $pid
start() {
	local log=$tmp/$1.log
	shift
	"$@" >"$log" 2>&1 &
	pid=$!
	pids+=("$pid")
}

stop() { # PID, waits for the end and returns its exit status
	kill "$1" 2>/dev/null
	wait "$1" 2>/dev/null
}

wait_for() {
	for _ in $(seq 150); do
		"$@" >/dev/null 2>&1 && return
		sleep 0.2
	done
	echo "FAILED  waited in vain for: $*"
	failed=$((failed + 1))
	return 1
}

finish() {
	for p in "${pids[@]}"; do stop "$p"; done
	rm -rf "${tmp:?}"
	[ "$failed" = 0 ] || { echo "$failed checks failed"; exit 1; }
}
trap finish EXIT

have() {
	for c in "$@"; do
		command -v "$c" >/dev/null || { echo "skipped $test: needs $c"; return 1; }
	done
}

# config STACK [NAME=VALUE]   the rendered compose file, with test values for
# the secrets, of which one can be replaced
config() {
	env APP_KEY=k DB_PASSWORD=app-pw DB_ROOT_PASSWORD=root-pw REDIS_PASSWORD=redis-pw GRAFANA_PASSWORD=g ${2:-} \
		docker compose --env-file "$root/$1/.env.example" -f "$root/$1/docker-compose.yml" config --format json
}

# shell_of STACK SERVICE FILTER   a command of the compose file as shell code
shell_of() {
	config "$1" | jq -r --arg s "$2" ".services[\$s]$3"' |
		if .[0] == "CMD-SHELL" then .[1] elif .[0] == "CMD" then .[1:] | @sh else @sh end | gsub("\\$\\$"; "$")'
}
