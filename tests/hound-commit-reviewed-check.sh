#!/bin/sh
# chezmoi-hound-act commit: with the panel's reviewed list (--path / --repo-line),
# only the entries that were shown are captured and staged; bare CLI keeps the
# whole-tree behaviour.
#
# A fake `chezmoi` on PATH stands in for the real one; a throwaway git repo is
# the source. Checks:
#
#   1. a reviewed drift target is captured; an unreviewed one is reported
#      "left alone, not shown before confirming" and never passed to `chezmoi add`.
#   2. a reviewed untracked repo path and a reviewed tracked edit are committed.
#   3. an unreviewed untracked path (e.g. a private file that appeared after the
#      panel was drawn) and an unreviewed tracked edit are NOT committed, and
#      remain in the repo's status for the next press.
#   4. an untracked directory is listed file by file (not as one `?? dir/`
#      line), and a file added inside it after the reading is left out while the
#      reviewed file in that directory is committed.
#   5. a reviewed filename that looks like a pathspec (`*`) is staged literally:
#      only that file is committed, never an unreviewed file it would match.
#   6. a file already staged in the index before the panel opened does not ride
#      along in the reviewed commit; it stays staged for its own commit.
#   7. with no --path / --repo-line (a bare CLI `commit`), everything is committed
#      as before.
set -u

ACT=${ACT:-/home/nathan-day/Projects/chezmoi-hound/bin/chezmoi-hound-act}
CHECK=${CHECK:-/home/nathan-day/Projects/chezmoi-hound/bin/chezmoi-hound-check}
W=$(mktemp -d "${TMPDIR:-/tmp}/hound-commit-test.XXXXXX") || exit 1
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
printf '%s\n' "$*" >> "$CALLS"
cmd=""
for a in "$@"; do
  case "$a" in
    status) cmd=status ;;
    add) cmd=add ;;
  esac
done
case "$cmd" in
  status)
    printf ' M .bashrc\n'
    printf ' M .late\n'
    ;;
  add)
    printf 'added %s\n' "$*" >> "$ADDS"
    ;;
esac
exit 0
EOF
chmod +x "$W/bin/chezmoi"

mk_repo() {
  rm -rf "$W/src" "$W/home" && mkdir -p "$W/home" && git -C "$W" init -q --template="$W/no-template" src && (
    cd "$W/src" || exit 1
    git config --file "$W/src/.git/config" user.name t
    git config --file "$W/src/.git/config" user.email t@example.com
    git config --file "$W/src/.git/config" commit.gpgsign false
    printf 'one\n' > dot_tracked
    printf 'one\n' > dot_other
    git add -A && git commit --no-verify -qm base
    printf 'two\n' >> dot_tracked
    printf 'two\n' >> dot_other
    printf '{\n}\n' > shown.json
    printf 'secret\n' > unseen.json
  )
}

export PATH="$W/bin:$PATH" CALLS="$W/calls" ADDS="$W/adds"

echo "chezmoi-hound-act commit, against a fake chezmoi:"
echo

echo "== reviewed list (the panel's args) =="
mk_repo
: > "$CALLS"; : > "$ADDS"
out=$(HOME="$W/home" sh "$ACT" commit --source "$W/src" \
  --path .bashrc \
  --repo-line '?? shown.json' --repo-line ' M dot_tracked' \
  --message 'reviewed commit' 2>&1)
echo "$out" | sed 's/^/     /'
staged=$(git -C "$W/src" show --name-only --format= HEAD | sort | tr '\n' ' ')
echo "     staged: $staged"
case "$staged" in *shown.json*) ok "reviewed untracked path is committed" ;; *) no "reviewed untracked path is committed ($staged)" ;; esac
case "$staged" in *dot_tracked*) ok "reviewed tracked edit is committed" ;; *) no "reviewed tracked edit is committed ($staged)" ;; esac
case "$staged" in *unseen.json*) no "unreviewed untracked path is NOT committed" ;; *) ok "unreviewed untracked path is NOT committed" ;; esac
case "$staged" in *dot_other*) no "unreviewed tracked edit is NOT committed" ;; *) ok "unreviewed tracked edit is NOT committed" ;; esac
case "$out" in *'left alone, not shown before confirming: .late'*) ok "unreviewed drift target is left alone and reported" ;; *) no "unreviewed drift target is left alone and reported" ;; esac
case "$out" in *'left alone, not shown before confirming: unseen.json'*) ok "unreviewed untracked path is reported left alone" ;; *) no "unreviewed untracked path is reported left alone" ;; esac
case "$(cat "$ADDS")" in *'.bashrc'*) ok "reviewed drift target is captured" ;; *) no "reviewed drift target is captured ($(cat "$ADDS"))" ;; esac
case "$(cat "$ADDS")" in *'.late'*) no "unreviewed drift target is not captured" ;; *) ok "unreviewed drift target is not captured" ;; esac

rest=$(git -C "$W/src" status --porcelain | sort | tr '\n' '|')
case "$rest" in *' M dot_other'*'?? unseen.json'*) ok "unreviewed entries remain for the next press" ;; *) no "unreviewed entries remain for the next press ($rest)" ;; esac

echo "== untracked directory: listed and staged file by file =="
mk_repo
mkdir -p "$W/src/notes"
printf 'visible\n' > "$W/src/notes/visible.txt"
: > "$CALLS"; : > "$ADDS"
check_out=$(HOME="$W/home" "$CHECK" --source "$W/src" 2>&1)
if printf '%s\n' "$check_out" | grep -qE '^repofile[[:space:]]+\?\? notes/visible\.txt$'; then
  ok "check lists the file inside an untracked directory"
else
  no "check lists the file inside an untracked directory"
fi
if printf '%s\n' "$check_out" | grep -qE '^repofile[[:space:]]+\?\? notes/$'; then
  no "check does not collapse the untracked directory"
else
  ok "check does not collapse the untracked directory"
fi
# A private file lands in the displayed directory after the panel/list was read.
printf 'private\n' > "$W/src/notes/private.txt"
out=$(HOME="$W/home" sh "$ACT" commit --source "$W/src" \
  --path .bashrc \
  --repo-line '?? notes/visible.txt' --repo-line '?? shown.json' --repo-line ' M dot_tracked' \
  --message 'reviewed directory commit' 2>&1)
echo "$out" | sed 's/^/     /'
staged=$(git -C "$W/src" show --name-only --format= HEAD | sort | tr '\n' ' ')
echo "     staged: $staged"
case "$staged" in *notes/visible.txt*) ok "reviewed file inside an untracked directory is committed" ;; *) no "reviewed file inside an untracked directory is committed ($staged)" ;; esac
case "$staged" in *notes/private.txt*) no "late file inside a reviewed directory is NOT committed" ;; *) ok "late file inside a reviewed directory is NOT committed" ;; esac
case "$out" in *'left alone, not shown before confirming: notes/private.txt'*) ok "late file inside a reviewed directory is reported left alone" ;; *) no "late file inside a reviewed directory is reported left alone" ;; esac
rest=$(git -C "$W/src" status --porcelain | sort | tr '\n' '|')
case "$rest" in *'?? notes/private.txt'*) ok "late file inside a reviewed directory remains for the next press" ;; *) no "late file inside a reviewed directory remains for the next press ($rest)" ;; esac

echo "== reviewed filename with pathspec characters is staged literally =="
mk_repo
printf 'star\n' > "$W/src/*"
: > "$CALLS"; : > "$ADDS"
out=$(HOME="$W/home" sh "$ACT" commit --source "$W/src" \
  --path .bashrc \
  --repo-line '?? *' \
  --message 'star commit' 2>&1)
echo "$out" | sed 's/^/     /'
committed=$(git -C "$W/src" diff-tree --no-commit-id --name-only -r HEAD | sort | tr '\n' ' ')
echo "     committed: $committed"
if git -C "$W/src" diff-tree --no-commit-id --name-only -r HEAD | grep -Fxq '*'; then
  ok "reviewed star-named untracked file is committed"
else
  no "reviewed star-named untracked file is committed"
fi
if git -C "$W/src" diff-tree --no-commit-id --name-only -r HEAD | grep -Fxq 'unseen.json'; then
  no "unreviewed file is NOT swept in by a star pathspec"
else
  ok "unreviewed file is NOT swept in by a star pathspec"
fi
case "$out" in *'left alone, not shown before confirming: unseen.json'*) ok "unreviewed file beside a star-named file is reported left alone" ;; *) no "unreviewed file beside a star-named file is reported left alone" ;; esac

echo "== an already-staged file outside the reviewed list stays out of the commit =="
mk_repo
printf 'preexisting\n' > "$W/src/already-staged.txt"
git -C "$W/src" add already-staged.txt
: > "$CALLS"; : > "$ADDS"
out=$(HOME="$W/home" sh "$ACT" commit --source "$W/src" \
  --path .bashrc \
  --repo-line '?? shown.json' --repo-line ' M dot_tracked' \
  --message 'reviewed only' 2>&1)
echo "$out" | sed 's/^/     /'
committed=$(git -C "$W/src" diff-tree --no-commit-id --name-only -r HEAD | sort | tr '\n' ' ')
echo "     committed: $committed"
if git -C "$W/src" diff-tree --no-commit-id --name-only -r HEAD | grep -Fxq 'shown.json'; then
  ok "reviewed file is committed while other index entries exist"
else
  no "reviewed file is committed while other index entries exist"
fi
if git -C "$W/src" diff-tree --no-commit-id --name-only -r HEAD | grep -Fxq 'already-staged.txt'; then
  no "already-staged unreviewed file is NOT committed"
else
  ok "already-staged unreviewed file is NOT committed"
fi
status=$(git -C "$W/src" status --porcelain)
echo "     status: $(printf '%s' "$status" | tr '\n' '|')"
case "$status" in *'A  already-staged.txt'*) ok "already-staged file remains staged for its own commit" ;; *) no "already-staged file remains staged for its own commit ($status)" ;; esac

echo "== bare CLI (no reviewed list: whole-tree, as before) =="
mk_repo
: > "$CALLS"; : > "$ADDS"
out=$(HOME="$W/home" sh "$ACT" commit --source "$W/src" --message 'cli commit' 2>&1)
echo "$out" | sed 's/^/     /'
staged=$(git -C "$W/src" show --name-only --format= HEAD | sort | tr '\n' ' ')
echo "     staged: $staged"
case "$staged" in *shown.json*unseen.json*|*unseen.json*shown.json*) ok "bare CLI commits untracked entries too" ;; *) no "bare CLI commits untracked entries too ($staged)" ;; esac
case "$staged" in *dot_tracked*dot_other*|*dot_other*dot_tracked*) ok "bare CLI commits tracked edits too" ;; *) no "bare CLI commits tracked edits too ($staged)" ;; esac
case "$out" in *'captured: .bashrc'*) ok "bare CLI captured drift targets" ;; *) no "bare CLI captured drift targets" ;; esac

echo
printf '%s ok, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
