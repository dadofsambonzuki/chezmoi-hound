#!/bin/sh
# Credential minimisation check, per harness/provider.
#
# Runs only against a throwaway HOME carrying synthetic credentials in its
# .hermes/.env; the real $HOME and ~/.hermes/.env are never read or written.
# Everything lives under one private mktemp directory, removed by the exit trap.
#
# For each agent: plant a fake key for EVERY provider in the parent environment
# (and synthetic key-shaped lines in the throwaway ~/.hermes/.env), run a
# `suggest` leg through the shipped script with a fake agent on PATH, and report
# which planted names reach the process - its environment, and the .env file
# the sandbox hands it. Names only - never a value. It also fails if any planted
# key, the diff canary, or the private changed-path name appears in any process's
# /proc/<pid>/cmdline.
set -u
umask 077

A=${A:-$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/../bin/chezmoi-hound-act}
[ -x "$A" ] || { echo "chezmoi-hound-act not executable: $A" >&2; exit 1; }
W=$(mktemp -d "${TMPDIR:-/tmp}/hound-credcheck.XXXXXX") || exit 1
chmod 700 "$W"
trap 'rm -rf "$W"' EXIT INT TERM

H=$W/home
SRC=$W/src
FAKE=$W/bin
TEMPLATE=$W/no-template
export HOME=$H
export XDG_CONFIG_HOME="$H/.config"
export PATH="$FAKE:/usr/share/omarchy/bin:/usr/bin:/bin"
# Git fixture isolation: no real user/system config, no inherited repo env, no
# hook templates. This must be in place before `git init`, not just before commit.
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
unset GIT_CONFIG GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR \
      GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS 2>/dev/null || true
mkdir -p "$H/.hermes" "$FAKE" "$SRC" "$TEMPLATE"
git -C "$SRC" init -q --template="$TEMPLATE"
git -C "$SRC" config --file "$SRC/.git/config" user.name t
git -C "$SRC" config --file "$SRC/.git/config" user.email t@example.com
git -C "$SRC" config --file "$SRC/.git/config" commit.gpgsign false
printf 'base\n' > "$SRC/PRIVATE-PATH-CANARY-9c2e"
git -C "$SRC" add PRIVATE-PATH-CANARY-9c2e
git -C "$SRC" commit --no-verify -qm base
printf 'DIFF-CANARY-7f3a\n' >> "$SRC/PRIVATE-PATH-CANARY-9c2e"

# The shipped script's only chezmoi call here is an empty drift preview.
cat > "$FAKE/chezmoi" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$FAKE/chezmoi"

# Synthetic throwaway env. Nothing from the real ~/.hermes/.env is copied in.
cat > "$H/.hermes/.env" <<'EOF'
ANTHROPIC_API_KEY=PLANT-ANTHROPIC-7f3a
OPENAI_API_KEY=PLANT-OPENAI-7f3a
GEMINI_API_KEY=PLANT-GEMINI-7f3a
GOOGLE_API_KEY=PLANT-GOOGLE-7f3a
OPENROUTER_API_KEY=PLANT-OPENROUTER-7f3a
GITHUB_TOKEN=PLANT-GITHUB-7f3a
SLACK_BOT_TOKEN=PLANT-SLACK-7f3a
EOF
cat > "$H/.hermes/config.yaml" <<'EOF'
model:
  provider: openrouter
EOF

# Stand-in for bubblewrap so the probe runs inside a plain mktemp directory
# without depending on the host's /lib64 layout. It honours the only parts the
# check reads: --clearenv/--setenv/--unsetenv, and the HOME-side binds that hand
# the agent its state files and its trimmed .env. It never touches the real HOME.
cat > "$FAKE/bwrap" <<'EOF'
#!/usr/bin/python3
import os, shutil, sys, tempfile

args = sys.argv[1:]
env = dict(os.environ)
cmd = []
home_binds = []
i = 0
while i < len(args):
    a = args[i]
    if a == "--":
        cmd = args[i + 1:]
        break
    if a == "--clearenv":
        env = {}
        i += 1
    elif a == "--setenv":
        env[args[i + 1]] = args[i + 2]
        i += 3
    elif a == "--unsetenv":
        env.pop(args[i + 1], None)
        i += 2
    elif a == "--tmpfs":
        i += 2
    elif a in ("--ro-bind", "--bind", "--ro-bind-try"):
        home_binds.append((args[i + 1], args[i + 2]))
        i += 3
    elif a in ("--proc", "--dev", "--chdir", "--symlink", "--dir",
               "--overlay-src", "--tmp-overlay"):
        i += 2
    else:
        i += 1
if not cmd:
    sys.stderr.write("fake bwrap: no command\n")
    sys.exit(2)
home = env.get("HOME", "")
root = os.environ.get("FAKE_BWRAP_ROOT", "")
if home and root:
    os.makedirs(root, exist_ok=True)
    sbhome = tempfile.mkdtemp(prefix="home-", dir=root)
    def mapped(dst):
        if dst == home:
            return sbhome
        if dst.startswith(home + "/"):
            return sbhome + dst[len(home):]
        return None
    for src, dst in home_binds:
        d = mapped(dst)
        if d is None or not os.path.exists(src):
            continue
        os.makedirs(os.path.dirname(d), exist_ok=True)
        if os.path.isdir(src):
            shutil.copytree(src, d, dirs_exist_ok=True)
        else:
            shutil.copyfile(src, d)
    env["HOME"] = sbhome
try:
    os.chdir("/tmp")
except OSError:
    pass
try:
    os.execvpe(cmd[0], cmd, env)
except Exception as exc:
    sys.stderr.write("fake bwrap exec failed: %s\n" % exc)
    sys.exit(127)
EOF
chmod +x "$FAKE/bwrap"

# The fake agent reports, on one stderr line: which planted variables are in this
# process's environment, every variable name it was given, and the names in the
# .env the sandbox handed it. Names only - never a value.
# NB /proc/self/environ must be piped, not redirected: on this kernel a shell
# redirect into tr reads 0 bytes, which would make every assertion vacuously pass.
for a in claude codex gemini opencode hermes; do
    cat > "$FAKE/$a" <<'EOFA'
#!/bin/sh
hits=$(cat /proc/self/environ | tr '\0' '\n' | awk -F= '/PLANT-/{printf "%s,", $1}')
all=$(cat /proc/self/environ | tr '\0' '\n' | awk -F= '{printf "%s,", $1}')
henv="none"
[ -f "$HOME/.hermes/.env" ] && henv=$(awk -F= '{printf "%s,", $1}' "$HOME/.hermes/.env")
argvleak=""
for f in /proc/[0-9]*/cmdline; do
    [ -r "$f" ] || continue
    if cat "$f" 2>/dev/null | tr '\0' ' ' | grep -qE 'PLANT-|DIFF-CANARY|PRIVATE-PATH-CANARY'; then
        argvleak="${argvleak}$(basename "$(dirname "$f")"),"
    fi
done
printf 'PROBE plant_hits=[%s] env=[%s] hermes_env=[%s] argv_leak=[%s]\n' "$hits" "$all" "$henv" "$argvleak" 1>&2
exit 1
EOFA
    chmod +x "$FAKE/$a"
done

for v in ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY GOOGLE_API_KEY \
         OPENROUTER_API_KEY GITHUB_TOKEN SLACK_BOT_TOKEN; do
    eval "export $v=PLANT-$v-7f3a"
done
FAKE_BWRAP_ROOT=$W/sandbox
export FAKE_BWRAP_ROOT
echo "isolated home: $H"
echo "planted provider keys in parent environment: $(env | grep -c 'PLANT-')"

fail=0
echo
echo "=== what each agent's process can see (all provider keys planted)"
echo "    expected: claude only ANTHROPIC_API_KEY, codex only OPENAI_API_KEY,"
echo "              gemini only GEMINI_API_KEY, opencode none, hermes only"
echo "              OPENROUTER_API_KEY in env and in its .env"
echo "              and argv_leak=[] for every agent (key, brief/path and diff never in argv)"
for a in claude codex gemini opencode hermes; do
    out=$("$A" suggest --source "$SRC" --ai "$a" 2>&1 | grep 'err=' | head -1)
    line=$(printf '%s' "$out" | sed 's/^HOUND-SUGGEST err=//')
    printf '%-9s %s\n' "$a" "$line"
    case "$line" in
        *'argv_leak=[]'*) ;;
        *) echo "FAIL: $a leaked a planted/canary value in process arguments or produced no probe" >&2; fail=1 ;;
    esac
done

echo
echo "=== throwaway fixture is discarded on exit (nothing was written to the real HOME)"
[ "$fail" -eq 0 ]
