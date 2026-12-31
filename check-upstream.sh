#!/usr/bin/env bash
set -euo pipefail
# Track the pinned GlobalProtect SAML NetworkManager plugin release.
#
# Usage: ./check-upstream.sh [--report|--verify|--apply] [Containerfile]
#   --report  (default) Compare the pinned release with the latest one.
#   --verify  Fail unless the pinned tag still resolves to GPCLIENT_COMMIT and
#             the sdbus/Rust pins match what that release declares.
#   --apply   Rewrite GPCLIENT_REF, GPCLIENT_COMMIT, SDBUS_*, and RUST_IMAGE
#             together for the latest release.
# When GITHUB_OUTPUT is set, current, latest, commit, rust_image, sdbus_version
# and update_available are written to it.

mode=report
case "${1:-}" in
  --report|--verify|--apply) mode="${1#--}"; shift ;;
  -h|--help) sed -n '4,12p' "$0"; exit 0 ;;
esac
file="${1:-Containerfile}"
[[ -f "$file" ]] || { printf 'Missing file: %s\n' "$file" >&2; exit 1; }

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
arg() { sed -n "s/^ARG $1=//p" "$file"; }
set_arg() {
  grep -q "^ARG $1=" "$file" || die "ARG $1 not found in $file"
  sed -i "s|^ARG $1=.*|ARG $1=$2|" "$file"
}

# Resolve annotated tags to commit IDs, not tag-object IDs.
tag_commit() {
  local commit
  commit="$(git ls-remote "$1" "refs/tags/$2^{}" | awk '{print $1}')"
  [[ -n "$commit" ]] || commit="$(git ls-remote "$1" "refs/tags/$2" | awk '{print $1}')"
  printf '%s' "$commit"
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fetch_commit() { # <dir> <repo> <commit>
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 --filter=blob:none "$2" "$3"
}

# Dependencies declared by a release: rpm/sources pins python-sdbus and the
# vendored GlobalProtect-openconnect submodule pins the Rust channel.
release_deps() { # <repo> <commit>
  local src="$work/src" sub="$work/sub" name sub_path sub_url sub_commit sources channel
  fetch_commit "$src" "$1" "$2"
  sources="$(git -C "$src" show FETCH_HEAD:rpm/sources)"
  dep_sdbus_version="$(sed -n 's/^SDBUS_VERSION=//p' <<<"$sources")"
  dep_sdbus_sha256="$(sed -n 's/^SDBUS_SHA256=//p' <<<"$sources")"

  sub_path=external/GlobalProtect-openconnect
  git -C "$src" show FETCH_HEAD:.gitmodules > "$work/gitmodules"
  name="$(git config -f "$work/gitmodules" --get-regexp '^submodule\..*\.path$' |
    awk -v p="$sub_path" '$2 == p {sub(/^submodule\./, "", $1); sub(/\.path$/, "", $1); print $1}')"
  [[ -n "$name" ]] || die "submodule $sub_path not found in .gitmodules"
  sub_url="$(git config -f "$work/gitmodules" "submodule.$name.url")"
  [[ "$sub_url" == https://* ]] || die "unsupported submodule URL: $sub_url"
  sub_commit="$(git -C "$src" ls-tree FETCH_HEAD "$sub_path" | awk '$2 == "commit" {print $3}')"
  [[ -n "$sub_commit" ]] || die "cannot resolve $sub_path submodule commit"

  fetch_commit "$sub" "$sub_url" "$sub_commit"
  channel="$(git -C "$sub" show FETCH_HEAD:rust-toolchain.toml |
    sed -n 's/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p')"
  [[ "$channel" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] ||
    die "Rust channel '$channel' is not a version; update RUST_IMAGE manually"
  [[ "$dep_sdbus_version" =~ ^[0-9][0-9.]*$ && "$dep_sdbus_sha256" =~ ^[0-9a-f]{64}$ ]] ||
    die 'cannot parse SDBUS_VERSION/SDBUS_SHA256 from rpm/sources'
  dep_rust_image="$(arg RUST_IMAGE | sed "s|:[^:]*$|:${channel}-slim|")"
  dep_submodule="$sub_commit"
}

output() {
  [[ -n "${GITHUB_OUTPUT:-}" ]] || return 0
  printf '%s\n' "$@" >> "$GITHUB_OUTPUT"
}

repo="$(arg GPCLIENT_REPO)"
current="$(arg GPCLIENT_REF)"
pinned_commit="$(arg GPCLIENT_COMMIT)"
[[ -n "$current" && -n "$repo" && -n "$pinned_commit" ]] ||
  die 'Missing GPCLIENT_REPO, GPCLIENT_REF or GPCLIENT_COMMIT'

if [[ "$mode" == verify ]]; then
  commit="$(tag_commit "$repo" "$current")"
  [[ "$commit" == "$pinned_commit" ]] ||
    die "$current resolves to ${commit:-nothing}, but GPCLIENT_COMMIT is $pinned_commit"
  release_deps "$repo" "$commit"
  status=0
  for pair in "SDBUS_VERSION:$dep_sdbus_version" "SDBUS_SHA256:$dep_sdbus_sha256" \
              "RUST_IMAGE:$dep_rust_image"; do
    name="${pair%%:*}" want="${pair#*:}" have="$(arg "${pair%%:*}")"
    if [[ "$have" == "$want" ]]; then
      printf 'OK       %s=%s\n' "$name" "$have"
    else
      printf 'MISMATCH %s=%s (release %s declares %s)\n' "$name" "$have" "$current" "$want" >&2
      status=1
    fi
  done
  printf 'Release %s (%s), GlobalProtect-openconnect %s\n' "$current" "$commit" "$dep_submodule"
  exit "$status"
fi

latest="$(git ls-remote --tags --refs "$repo" 'v*' | awk '{print $2}' | sed 's@refs/tags/@@' |
  grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1 || true)"
[[ -n "$latest" ]] || die 'No semver release tags found'
commit="$(tag_commit "$repo" "$latest")"
[[ -n "$commit" ]] || die "Cannot resolve $latest"

update=false
if [[ "$latest" != "$current" ]] &&
   [[ "$(printf '%s\n%s\n' "$current" "$latest" | sort -V | tail -n 1)" == "$latest" ]]; then
  update=true
fi
printf 'Pinned plugin: %s\nLatest plugin: %s\nLatest commit: %s\n' "$current" "$latest" "$commit"
output "current=$current" "latest=$latest" "commit=$commit" "update_available=$update"

if [[ "$mode" == report ]]; then
  printf '\nReview upstream changelog, submodule revisions, Rust requirements and SDK ABI before updating.\n'
  printf 'Run "%s --apply" to update every pin together, then rebuild.\n' "$0"
  printf 'Do not independently bump the vendored GlobalProtect-openconnect submodule.\n'
  exit 0
fi

[[ "$update" == true ]] || { echo 'Already at the latest release.'; exit 0; }
release_deps "$repo" "$commit"
set_arg GPCLIENT_REF "$latest"
set_arg GPCLIENT_COMMIT "$commit"
set_arg SDBUS_VERSION "$dep_sdbus_version"
set_arg SDBUS_SHA256 "$dep_sdbus_sha256"
set_arg RUST_IMAGE "$dep_rust_image"
output "rust_image=$dep_rust_image" "sdbus_version=$dep_sdbus_version" "submodule=$dep_submodule"
printf 'Updated %s: %s -> %s (Rust %s, sdbus %s, GlobalProtect-openconnect %s)\n' \
  "$file" "$current" "$latest" "$dep_rust_image" "$dep_sdbus_version" "$dep_submodule"
