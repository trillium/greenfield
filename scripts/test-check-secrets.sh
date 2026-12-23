#!/usr/bin/env bash
# Regression tests for check-secrets.sh, one per way a credential passed as "secrets: ok", staged and tracked:
# - On the first lines of a large file. Under pipefail, a `writer | grep -q` that matches early can count as a miss,
#   because the writer dies of SIGPIPE.
# - In a file with a non-ASCII name. Without -z, git prints such a name quoted with octal escapes ("\316\262.p8"),
#   which names no file and matches no filename rule.
# The credentials are made here at run time, so no tracked file ever holds one. Run by `make check`.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
# A hook run from a worktree exports GIT_DIR, which would send the `git add` below to the real repo's index.
while IFS= read -r var; do unset "$var"; done < <(git rev-parse --local-env-vars)
fails=0

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
openssl genrsa -out "$tmp/key" 2048 2>/dev/null
printf '%s.%s.%s\n' "$(printf '{"alg":"HS256","typ":"JWT"}' | b64url)" \
  "$(printf '{"sub":"1234567890","name":"Ada Lovelace"}' | b64url)" "$(openssl rand 32 | b64url)" >"$tmp/jwt"
# Several MB, so the writer is still writing when grep matches; a file that fits in the pipe buffer cannot lose the match.
for _ in $(seq 500); do cat "$here/../README.md"; done >"$tmp/filler"
cat "$tmp/key" "$tmp/filler" >"$tmp/large-key"
cat "$tmp/jwt" "$tmp/filler" >"$tmp/large-jwt"

# check REPO NAME RULE LABEL: both modes exit 1 and report NAME, and only NAME, under RULE.
check() {
  local mode out code
  for mode in --staged --tracked; do
    out="$(cd "$1" && "$here/check-secrets.sh" "$mode" 2>/dev/null)" && code=0 || code=$?
    if [ "$code" = 1 ] && [ "$out" = "BLOCKED ($3): $2" ]; then echo "ok   $4 $mode"
    else echo "FAIL $4 $mode: exit $code, '$out'"; fails=$((fails + 1)); fi
  done
}
# expect_blocked CONTENT NAME RULE: a fresh repository with $tmp/CONTENT staged as NAME is blocked under RULE.
expect_blocked() {
  local repo; repo="$(mktemp -d "$tmp/repo.XXXXXX")"
  git init -q "$repo"
  cp "$tmp/$1" "$repo/$2"
  git -C "$repo" add -- "$2"
  check "$repo" "$2" "$3" "$1 as '$2'"
}
expect_blocked large-key notes.txt "private key block"
expect_blocked large-jwt notes.txt "JWT-shaped token"
expect_blocked key "notes β.txt" "private key block"
expect_blocked jwt "notes β.txt" "JWT-shaped token"
expect_blocked key "β.p8" filename

# A PKCS#12 bundle is binary, so only the filename rule can catch it. Its name here is Latin-1, not UTF-8, as a commit
# made on Linux can carry; in a UTF-8 locale macOS tr stops at the first such byte. APFS refuses the name, so it lives
# only in the index, which is all the filename rule reads in either mode.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/bundle-key" -out "$tmp/bundle-cert" -days 1 \
  -subj "/CN=check-secrets test" 2>/dev/null
openssl pkcs12 -export -inkey "$tmp/bundle-key" -in "$tmp/bundle-cert" -passout pass:test -out "$tmp/bundle" 2>/dev/null
latin1="$(printf 'cl\351.p12')"
repo="$tmp/repo-latin1"; git init -q "$repo"
git -C "$repo" update-index --add --cacheinfo "100644,$(git -C "$repo" hash-object -w "$tmp/bundle"),$latin1"
LC_ALL=en_US.UTF-8 check "$repo" "$latin1" filename "bundle as Latin-1 'cl?.p12'"

[ "$fails" = 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "check-secrets tests ok"
