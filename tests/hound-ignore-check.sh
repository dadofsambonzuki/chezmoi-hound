#!/bin/sh
# chezmoi-hound-act ignore: appends patterns only to the source repo's own
# .chezmoiignore. Checks:
#
#   1. a normal ignore appends the pattern (and heading) to the source repo's
#      .chezmoiignore.
#   2. a symlinked .chezmoiignore is refused: the symlink target outside the
#      repo is untouched, and the action exits non-zero.
set -u

ACT=${ACT:-/home/nathan-day/Projects/chezmoi-hound/bin/chezmoi-hound-act}
W=$(mktemp -d "${TMPDIR:-/tmp}/hound-ignore-test.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT INT TERM

pass=0; fail=0
ok() { printf 'ok   %s\n' "$1"; pass=$((pass + 1)); }
no() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }

export HOME="$W/home"
export XDG_CONFIG_HOME="$W/home/.config"
export XDG_RUNTIME_DIR="$W/runtime"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
unset GIT_CONFIG GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR \
      GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS 2>/dev/null || true

mkdir -p "$W/bin" "$W/home" "$W/runtime" "$W/no-template"
chmod 700 "$W/runtime"
cat > "$W/bin/chezmoi" <<'EOF'
#!/bin/sh
case "$*" in
  *source-path*) printf '%s\n' "${SRC_TEST:-$HOME/.local/share/chezmoi}" ;;
esac
exit 0
EOF
chmod +x "$W/bin/chezmoi"
export PATH="$W/bin:$PATH"

mk_repo() {
  rm -rf "$W/src" && mkdir -p "$W/src" &&
    git -C "$W/src" init -q --template="$W/no-template" &&
    git -C "$W/src" config --file "$W/src/.git/config" user.name t &&
    git -C "$W/src" config --file "$W/src/.git/config" user.email t@example.com &&
    git -C "$W/src" config --file "$W/src/.git/config" commit.gpgsign false
}

echo "chezmoi-hound-act ignore, against a fake chezmoi:"
echo

echo "== normal .chezmoiignore =="
mk_repo
out=$(HOME="$W/home" sh "$ACT" ignore --source "$W/src" --path .bashrc 2>&1)
rc=$?
echo "$out" | sed 's/^/     /'
if [ "$rc" -eq 0 ]; then ok "ignore exits 0 for a normal source repo"; else no "ignore exits 0 for a normal source repo (rc=$rc)"; fi
if [ -f "$W/src/.chezmoiignore" ] && grep -Fxq '.bashrc' "$W/src/.chezmoiignore"; then
  ok "pattern is appended to the source repo's .chezmoiignore"
else
  no "pattern is appended to the source repo's .chezmoiignore"
fi

echo "== symlinked .chezmoiignore is refused =="
mk_repo
printf 'sentinel\n' > "$W/outside.txt"
ln -s "$W/outside.txt" "$W/src/.chezmoiignore"
out=$(HOME="$W/home" sh "$ACT" ignore --source "$W/src" --path .bashrc 2>&1)
rc=$?
echo "$out" | sed 's/^/     /'
if [ "$rc" -ne 0 ]; then ok "ignore exits non-zero for a symlinked .chezmoiignore"; else no "ignore exits non-zero for a symlinked .chezmoiignore (rc=$rc)"; fi
if [ "$(cat "$W/outside.txt")" = sentinel ]; then ok "symlink target is unchanged"; else no "symlink target is unchanged"; fi
if [ -L "$W/src/.chezmoiignore" ]; then ok "the symlink is left in place"; else no "the symlink is left in place"; fi
case "$out" in *symlink*) ok "the refusal names the symlink" ;; *) no "the refusal names the symlink" ;; esac

echo
printf '%s ok, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
