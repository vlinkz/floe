# Push closures to the R2 binary cache, skipping paths cache.nixos.org already has.

if [[ $# -eq 0 ]]; then
  echo "usage: floe-push-cache <store path>..." >&2
  exit 2
fi

: "${CACHE_S3_ENDPOINT:?}" "${CACHE_BUCKET:?}" "${CACHE_SIGNING_KEY:?}"
upstream="${UPSTREAM_CACHE:-https://cache.nixos.org}"
dest="s3://$CACHE_BUCKET/${CACHE_PREFIX:-floe}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
stage="$work/stage"
mkdir -p "$stage/nar"

(umask 077 && printf '%s\n' "$CACHE_SIGNING_KEY" > "$work/key")
unset CACHE_SIGNING_KEY

s3() {
  s5cmd --log error --endpoint-url "$CACHE_S3_ENDPOINT" "$@"
}

nix path-info --recursive "$@" | sort -u > "$work/closure"
sed -E 's|^/nix/store/([a-z0-9]{32})-.*|\1|' "$work/closure" > "$work/hashes"

# `nix copy` skips any path that already has a narinfo in $stage.
while read -r hash; do
  printf 'url = "%s/%s.narinfo"\noutput = "%s/%s.narinfo"\n' \
    "$upstream" "$hash" "$stage" "$hash"
done < "$work/hashes" > "$work/curl.conf"

# Parallel curl ignores its retry limits on a dead host, so check it first.
curl --silent --show-error --fail --location --output /dev/null \
  --retry 5 --retry-connrefused --max-time 30 "$upstream/nix-cache-info"
timeout 300 curl --silent --show-error --location --parallel --parallel-max 32 \
  --retry 3 --max-time 60 \
  --write-out '%{http_code} %{filename_effective}\n' \
  --config "$work/curl.conf" > "$work/upstream" || true

while read -r code file; do
  case "$code" in
    200) ;;
    404) rm -f "$file" ;;
    *)
      echo "error: $upstream answered $code for $(basename "$file")" >&2
      exit 1
      ;;
  esac
done < "$work/upstream"
if [[ "$(wc -l < "$work/upstream")" -ne "$(wc -l < "$work/hashes")" ]]; then
  echo "error: incomplete answer from $upstream" >&2
  exit 1
fi
upstream_count="$(grep -c '^200 ' "$work/upstream" || true)"

# s5cmd ls fails on an empty prefix.
if ! s5cmd --endpoint-url "$CACHE_S3_ENDPOINT" ls "$dest/" > "$work/ls" 2> "$work/ls.err"; then
  if ! grep -q 'no object found' "$work/ls.err"; then
    cat "$work/ls.err" >&2
    exit 1
  fi
fi
awk '$NF ~ /\.narinfo$/ { sub(/\.narinfo$/, "", $NF); print $NF }' "$work/ls" \
  | sort -u > "$work/ours"
comm -12 <(sort -u "$work/hashes") "$work/ours" \
  | while read -r hash; do
      [[ -e "$stage/$hash.narinfo" ]] || echo "cp $dest/$hash.narinfo $stage/"
    done > "$work/fetch"
if [[ -s "$work/fetch" ]]; then
  s3 run "$work/fetch"
fi

find "$stage" -maxdepth 1 -name '*.narinfo' > "$work/stubs"
nix copy --to "file://$stage?compression=zstd&secret-key=$work/key" "$@"
xargs -r rm -f < "$work/stubs"

pushed="$(find "$stage" -maxdepth 1 -name '*.narinfo' | wc -l)"
printf 'closure: %d paths, %d upstream, %d already cached, %d to push (%s)\n' \
  "$(wc -l < "$work/hashes")" "$upstream_count" "$(wc -l < "$work/fetch")" \
  "$pushed" "$(du -sh "$stage/nar" | cut -f1)"
if [[ "$pushed" -eq 0 ]]; then
  exit 0
fi

# Upload NARs first so a narinfo never points at a missing file.
printf 'StoreDir: /nix/store\nWantMassQuery: 1\nPriority: 41\n' > "$stage/nix-cache-info"
s3 cp "$stage/nar/" "$dest/nar/"
s3 cp --content-type text/x-nix-cache-info "$stage/nix-cache-info" "$dest/nix-cache-info"
s3 cp --content-type text/x-nix-narinfo "$stage/*.narinfo" "$dest/"
