#!/usr/bin/env bash
# Asks the registries whether every image exists for Intel and ARM. Needs the
# network and docker buildx, but no daemon.
cd "$(dirname "$0")" && . ./lib.sh
{
	for f in "$root"/*/docker-compose.yml "$root"/databases/*/docker-compose.yml; do
		config "$(dirname "${f#"$root/"}")" | jq -r '.services[] | select(.build | not) | .image'
	done
	sed -nE 's/^(FROM |COPY --from=)([^ ]+[:][^ ]+).*/\2/p' "$root"/*/Dockerfile
} | sort -u >"$tmp/images"
while read -r image; do
	found=$(docker buildx imagetools inspect --raw "$image" 2>"$tmp/out" </dev/null | jq -r '[.manifests[]?.platform | select(.os == "linux") | .architecture | select(IN("amd64", "arm64"))] | unique | join(" ")')
	is "$image" "amd64 arm64" "$found"
done <"$tmp/images"
