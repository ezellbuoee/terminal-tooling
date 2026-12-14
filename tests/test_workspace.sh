#!/bin/bash
# Tests for zj-workspace: worktree + branch per task, tab handling via a fake zellij.
set -u
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WS="$R/config/zellij/bin/zj-workspace"
fail=0
casefail=0
ok() { (( casefail )) || echo "ok $1"; casefail=0; }
bad() { echo "FAIL $1: $2"; fail=1; casefail=1; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
# a HOME with an origin, a clone in ~/projects/app, and a fake zellij that logs its arguments
newhome() {
  casefail=0
  tmp="$(mktemp -d)"; tmp="$(cd "$tmp" && pwd -P)"
  mkdir -p "$tmp/bin" "$tmp/projects" "$tmp/.config/zellij/bin"
  cp "$R/config/zellij/bin/zj-project" "$tmp/.config/zellij/bin/"
  echo "$tmp/projects" > "$tmp/.config/zellij/project-roots"
  cat > "$tmp/bin/zellij" <<EOF
#!/bin/bash
echo "\$*" >> "$tmp/zj.log"
[[ "\$2" == query-tab-names ]] && cat "$tmp/tabs" 2>/dev/null
exit 0
EOF
  chmod +x "$tmp/bin/zellij"
  git init -q --bare -b main "$tmp/origin.git"
  git clone -q "$tmp/origin.git" "$tmp/projects/app" 2>/dev/null
  git -C "$tmp/projects/app" commit -q --allow-empty -m init
  git -C "$tmp/projects/app" push -q origin main 2>/dev/null
  git -C "$tmp/projects/app" remote set-head origin main >/dev/null
}
run() { HOME="$tmp" TT_ZELLIJ="$tmp/bin/zellij" bash "$WS" "$@" >"$tmp/.out" 2>"$tmp/.err" </dev/null; }

# 1. new: worktree on a new branch from origin/main, tab opened with the dev layout, agent typed in
newhome
mkdir -p "$tmp/.config/terminal-tooling"; printf 'TT_WS_AGENT=true --x\n' > "$tmp/.config/terminal-tooling/workspace.conf"
run new "$tmp/projects/app" feature/ABC-1-login
d="$tmp/workspaces/app/feature-ABC-1-login"
[[ "$(git -C "$d" branch --show-current 2>/dev/null)" == feature/ABC-1-login ]] \
  && grep -qx "action new-tab -l dev-tab -c $d -n feature-ABC-1-login" "$tmp/zj.log" \
  && grep -qx "action write-chars true --x" "$tmp/zj.log" && grep -qx "action write 13" "$tmp/zj.log" \
  && ok 1 || bad 1 "out=$(cat "$tmp/.err") log=$(cat "$tmp/zj.log" 2>/dev/null)"

# 2. new again for the same branch while its tab is open just jumps to it; list shows it
echo feature-ABC-1-login > "$tmp/tabs"; : > "$tmp/zj.log"
run new "$tmp/projects/app" feature/ABC-1-login
grep -qx "action go-to-tab-name feature-ABC-1-login" "$tmp/zj.log" && ! grep -q new-tab "$tmp/zj.log" || bad 2 "log=$(cat "$tmp/zj.log")"
run list
grep -q "^~/workspaces/app/feature-ABC-1-login	feature/ABC-1-login	0 changed" "$tmp/.out" && ok 2 || bad 2 "list=$(cat "$tmp/.out")"

# 3. finish --yes from inside the workspace: worktree removed, tab closed, unmerged branch kept
echo "x" > "$d/f"; git -C "$d" add f; git -C "$d" commit -qm work
: > "$tmp/zj.log"
(cd "$d/" && run finish --yes --delete-branch)
[[ ! -e "$d" ]] && git -C "$tmp/projects/app" show-ref -q refs/heads/feature/ABC-1-login \
  && grep -qx "action close-tab" "$tmp/zj.log" && grep -q "kept branch" "$tmp/.err" \
  && ok 3 || bad 3 "err=$(cat "$tmp/.err") log=$(cat "$tmp/zj.log")"

# 4. finish refuses the main checkout and folders outside the workspace root
run finish --yes "$tmp/projects/app"; rc=$?
[[ $rc != 0 && -d "$tmp/projects/app/.git" ]] && grep -q "not a workspace" "$tmp/.err" && ok 4 || bad 4 "rc=$rc err=$(cat "$tmp/.err")"

# 5. a merged branch is deleted; a dirty workspace is still removed with --yes
newhome
run new "$tmp/projects/app" chore/tidy
d="$tmp/workspaces/app/chore-tidy"; echo dirty > "$d/untracked"
run finish --yes --delete-branch "$d"
[[ ! -e "$d" ]] && ! git -C "$tmp/projects/app" show-ref -q refs/heads/chore/tidy && ok 5 || bad 5 "err=$(cat "$tmp/.err")"

# 6. an existing remote branch is checked out tracking it; .workspace-setup runs inside the workspace
newhome
git -C "$tmp/projects/app" checkout -q -b fix/remote && git -C "$tmp/projects/app" commit -q --allow-empty -m r \
  && git -C "$tmp/projects/app" push -q origin fix/remote 2>/dev/null && git -C "$tmp/projects/app" checkout -q main \
  && git -C "$tmp/projects/app" branch -q -D fix/remote
printf '#!/bin/sh\npwd > marker; echo "$TT_WS_REPO" >> marker\n' > "$tmp/projects/app/.workspace-setup"; chmod +x "$tmp/projects/app/.workspace-setup"
run new "$tmp/projects/app" fix/remote
d="$tmp/workspaces/app/fix-remote"
[[ "$(git -C "$d" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" == origin/fix/remote ]] \
  && [[ "$(cat "$d/marker" 2>/dev/null)" == "$d"$'\n'"$tmp/projects/app" ]] && ok 6 || bad 6 "err=$(cat "$tmp/.err") marker=$(cat "$d/marker" 2>/dev/null)"

# 7. bad branch names are refused; no agent is typed when the agent command is missing
newhome
run new "$tmp/projects/app" 'bad..name'; rc=$?
[[ $rc != 0 ]] && grep -q "not a valid branch name" "$tmp/.err" || bad 7 "bad name accepted"
mkdir -p "$tmp/.config/terminal-tooling"; printf 'TT_WS_AGENT=no-such-agent-xyz\n' > "$tmp/.config/terminal-tooling/workspace.conf"
run new "$tmp/projects/app" ok-name
grep -q "new-tab" "$tmp/zj.log" && ! grep -q "write-chars" "$tmp/zj.log" && ok 7 || bad 7 "log=$(cat "$tmp/zj.log")"

# 8. zj-project --list prints the project folders without opening fzf
newhome
out="$(HOME="$tmp" bash "$tmp/.config/zellij/bin/zj-project" --list)"
[[ "$out" == *"$tmp/projects/app"* ]] && ok 8 || bad 8 "out=$out"

exit $fail
