#!/usr/bin/env bash
# Configuration, alerts and dashboard of the monitoring stack. Needs promtool,
# which comes with Prometheus, and jq.
cd "$(dirname "$0")" && . ./lib.sh
test=monitoring
have promtool jq || exit 0
cd "$root/monitoring" || exit 1

succeeds "prometheus.yml and alerts.yml are valid" promtool check config prometheus.yml
succeeds "alerts fire when they should, and only then" promtool test rules alerts_test.yml
is "every alert has a test" "$(sed -n 's/.*- alert: //p' alerts.yml | sort)" "$(grep -oE 'alertname: [A-Za-z]+' alerts_test.yml | sed 's/.*: //' | sort -u)"

# Grafana replaces $__rate_interval, promtool does not know it.
jq -r '.panels[].targets[].expr' grafana/dashboards/machine.json | sed 's/\$__rate_interval/1m/g' >"$tmp/queries"
n=0
{
	echo "groups: [{ name: dashboard, rules: ["
	while IFS= read -r q; do n=$((n + 1)); printf '{ record: "q%s", expr: %s },\n' "$n" "$(jq -Rn --arg q "$q" '$q')"; done <"$tmp/queries"
	echo "]}]"
} >"$tmp/queries.yml"
succeeds "all queries of the dashboard are valid" promtool check rules "$tmp/queries.yml"
is "the dashboard uses the data source that is there" \
	"$(sed -n 's/^ *uid: //p' grafana/provisioning/datasources/prometheus.yml)" "$(jq -r '[.panels[].datasource.uid] | unique | join(" ")' grafana/dashboards/machine.json)"
