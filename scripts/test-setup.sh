#!/usr/bin/env bash
# Checks for .agents/skills/setup-skills/scripts/setup.sh: renders a few
# skills from this checkout with a sample profile into a temporary project
# and checks the facts blocks and allowed-tools and that stack assets drop
# their fallback format command when the format-fix fact is set, then runs
# updates against a throwaway upstream that removed a skill a managed copy installed, and
# against this checkout's own skills from the last commit that still had
# doc-audit-full, the skill merged into doc-audit, checking the facts no
# skill reads any more are named. Prints
# one line per failed check and exits non-zero when any fails.
#
# Usage: scripts/test-setup.sh   (from the repository's top level)
set -euo pipefail

root=$(pwd)
setup="$root/.agents/skills/setup-skills/scripts/setup.sh"
skills="$root/.agents/skills"
[ -x "$setup" ] || { echo "run from the repository's top level" >&2; exit 2; }

proj=$(mktemp -d)
trap 'rm -rf "$proj"' EXIT
mkdir -p "$proj/.agents"

# The profile exercises: a blank line inside a | block followed by more
# facts; a gate run bare (a make target); a wrapped tool written bare; the
# wrapper's own tool; a step with a trailing comment.
cat > "$proj/.agents/skills-profile.md" <<'EOF'
---
kind: managed
source: anrusina/aoi-skills
ref: main
skills: [commit, start-task, pre-merge]
assets: [flutter]
wrapped-tools: [flutter, dart]
facts:
  repo: acme/widgets
  base: main
  wrapper: mise exec --
  gates: [make check]
  format-fix: dart format lib test
  setup:
    - mise install
    - flutter pub get  # once pubspec.yaml exists

  dependency-policy: |
    First paragraph of the policy.

    Second paragraph of the policy.

  milestones: |
    Active: v1. Backlog: Later.
  pre-merge-checks: none
---
EOF

fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }
has() { grep -qF -- "$2" "$1" || fail "$3"; }
hasnt() { if grep -qF -- "$2" "$1"; then fail "$3"; fi; }
tgit() { git -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false "$@"; }

cd "$proj"
for s in commit start-task pre-merge; do
  "$setup" render .agents/skills-profile.md "$skills" "$s" >/dev/null
done
commit=.agents/skills/commit/SKILL.md
start=.agents/skills/start-task/SKILL.md
pre=.agents/skills/pre-merge/SKILL.md

# A blank line inside a block keeps the block whole and ends nothing.
has "$commit" "First paragraph of the policy." "commit: dependency policy, first paragraph"
has "$commit" "Second paragraph of the policy." "commit: dependency policy lost the paragraph after a blank line"
has "$start" "Active: v1. Backlog: Later." "start-task: milestones read as none after a blank line in an earlier block"

# allowed-tools: written as the agent runs each command.
has "$commit" "  - Bash(make check)" "commit: a make gate must stay bare"
hasnt "$commit" "Bash(mise exec -- make check)" "commit: a make gate was wrapped"
has "$commit" "  - Bash(mise exec -- dart format lib test)" "commit: a wrapped-tool format fix must be wrapped"
has "$start" "  - Bash(mise install)" "start-task: the wrapper's own tool must stay bare"
hasnt "$start" "Bash(mise exec -- mise install)" "start-task: the wrapper's own tool was wrapped"
has "$start" "  - Bash(mise exec -- flutter pub get)" "start-task: a setup step lost its wrapper or kept its comment"
hasnt "$start" "# once pubspec.yaml exists)" "start-task: a trailing comment reached allowed-tools"
has "$pre" "  - Bash(make check)" "pre-merge: a make gate must stay bare"

# No generic placeholder survives in the rendered blocks.
for f in "$commit" "$start" "$pre"; do
  hasnt "$f" "*shared*" "$f: a shared row was left unrendered"
done

# Stack assets: a fallback format command (an if-none format-fix span) is
# dropped from a copy whose format-fix fact is set, and kept, markers
# removed, in one whose fact is none or left out.
fallbacks=(-e 'dart format .' -e 'usually `.`' -e 'prettier --write .' -e 'prettier --check .' -e 'black' -e 'ruff format' -e 'ruff check --fix')
for c in set none none-note absent; do
  d="$proj/format-$c"
  mkdir -p "$d/.agents"
  case "$c" in
    set) fact='  format-fix: dart format lib test' ;;
    none) fact='  format-fix: none' ;;
    none-note) fact='  format-fix: none (the format gate writes)' ;;
    absent) fact='  base: main' ;;
  esac
  printf -- '---\nkind: managed\nskills: [commit, review-pr]\nassets: [flutter, node, python]\nfacts:\n%s\n---\n' "$fact" > "$d/.agents/skills-profile.md"
  (cd "$d" && for s in commit review-pr; do "$setup" render .agents/skills-profile.md "$skills" "$s" >/dev/null; done)
  for s in commit review-pr; do
    for id in flutter node python; do
      f="$d/.agents/skills/$s/assets/stack/$id.md"
      hasnt "$f" "if-none" "format-$c: $s/$id: an if-none marker reached the copy"
      if [ "$c" = set ]; then
        if grep -nF "${fallbacks[@]}" "$f"; then fail "format-$c: $s/$id names a fallback format command"; fi
        if grep -qxE -- '- ?' "$f"; then fail "format-$c: $s/$id kept an empty list item"; fi
      else
        want=$(sed 's/<!-- if-none format-fix -->//g; s/<!-- \/if-none -->//g' "$skills/$s/assets/stack/$id.md")
        [ "$(cat "$f")" = "$want" ] || fail "format-$c: $s/$id differs from the upstream wording"
        # pinned here, not read from upstream: an upstream edit that drops
        # the fallback must fail too
        case "$s/$id" in
          commit/flutter) usual='usually `dart format .`' ;;
          commit/node) usual='usually `prettier --write .`' ;;
          commit/python) usual='(`ruff format`, `black .`, `ruff check --fix`)' ;;
          review-pr/flutter) usual='(usually `.`)' ;;
          review-pr/node) usual='`prettier --check .` (never `--write`), or the check target' ;;
          review-pr/python) usual='(`black --check`, `ruff format --check`)' ;;
        esac
        has "$f" "$usual" "format-$c: $s/$id lost its usual format command"
      fi
    done
  done
done
has "$proj/format-set/.agents/skills/review-pr/assets/stack/flutter.md" 'fact names.' "format-set: review-pr/flutter lost the rest of its gate line"
# the assets command connects an asset the same way
d="$proj/format-set"; a=.agents/skills/commit/assets/stack/flutter.md
(cd "$d" && rm .agents/skills/commit/assets/stack/node.md && "$setup" assets .agents/skills-profile.md "$skills" >/dev/null)
if grep -nF "${fallbacks[@]}" "$d/.agents/skills/commit/assets/stack/node.md"; then fail "format-set: assets connected node with its fallback format command"; fi

# lock and plan see the rendered asset, not the upstream file: its lock hash
# is the file on disk, and an unedited copy plans it as write, never keep or
# merge, so upstream changes still reach it.
up3="$proj/upstream-format"
mkdir -p "$up3/.agents"
cp -R "$skills" "$up3/.agents/skills"
git -C "$up3" init -q; git -C "$up3" add -A
tgit -C "$up3" commit -q -m up
c3=$(git -C "$up3" rev-parse HEAD)
(cd "$d" && "$setup" lock .agents/skills-profile.md "$up3/.agents/skills" "$c3" >/dev/null)
locked=$(sed -n "s|^    \"$a\": \"\([0-9a-f]*\)\",\{0,1\}\$|\1|p" "$d/.agents/skills-lock.json")
[ -n "$locked" ] && [ "$locked" = "$(git hash-object "$d/$a")" ] || fail "format-set: the lock hash of $a is not the rendered file's"
out=$(cd "$d" && "$setup" plan .agents/skills-profile.md "$up3" "$c3" "$c3") || fail "format-set: plan failed: $out"
printf '%s\n' "$out" | grep -qxF "write $a" || fail "format-set: plan does not write the unedited $a: $(printf '%s\n' "$out" | grep -F "$a")"

# An if-none span the renderer cannot resolve fails the render, naming the
# file and line, instead of leaving the marker in the copy.
bad="$proj/bad-span"
mkdir -p "$bad/up/commit/assets/stack" "$bad/proj/.agents"
cp "$skills/commit/SKILL.md" "$bad/up/commit/SKILL.md"
cp "$proj/format-set/.agents/skills-profile.md" "$bad/proj/.agents/skills-profile.md"
for span in '- <!-- if-none format-fix -->unclosed' '- <!-- if-none format_fix -->bad key<!-- /if-none -->' '- <!-- if-none format-fix no closer'; do
  printf '# Flutter\n\n## Quality gates\n\n%s\n' "$span" > "$bad/up/commit/assets/stack/flutter.md"
  if out=$(cd "$bad/proj" && "$setup" render .agents/skills-profile.md "$bad/up" commit 2>&1); then
    fail "bad-span: render accepted '$span'"
  else
    printf '%s\n' "$out" | grep -qF "flutter.md:5:" || fail "bad-span: the error for '$span' does not name the file and line: $out"
  fi
  [ ! -e "$bad/proj/.agents/skills/commit/assets/stack/flutter.md" ] || fail "bad-span: a half-rendered asset was left for '$span'"
done

# update and lock to an upstream whose stack asset has a span the renderer
# cannot resolve stop before writing: the installed asset, the lock and the
# clone's worktrees are as they were.
cp -R "$up3" "$proj/upstream-bad"
printf -- '- <!-- if-none format-fix -->unclosed\n' >> "$proj/upstream-bad/.agents/skills/commit/assets/stack/flutter.md"
tgit -C "$proj/upstream-bad" commit -qam bad
cbad=$(git -C "$proj/upstream-bad" rev-parse HEAD)
before_asset=$(git hash-object "$d/$a"); before_lock=$(git hash-object "$d/.agents/skills-lock.json")
if out=$(cd "$d" && "$setup" update .agents/skills-profile.md "$proj/upstream-bad" "$c3" "$cbad" 2>&1); then
  fail "format-set: update accepted an unresolvable span"
else
  printf '%s\n' "$out" | grep -qF "commit/assets/stack/flutter.md" || fail "format-set: update's error does not name the asset: $out"
fi
if out=$(cd "$d" && "$setup" lock .agents/skills-profile.md "$proj/upstream-bad/.agents/skills" "$cbad" 2>&1); then
  fail "format-set: lock accepted an unresolvable span"
fi
[ "$(git hash-object "$d/$a")" = "$before_asset" ] || fail "format-set: a failed update changed the installed asset"
[ "$(git hash-object "$d/.agents/skills-lock.json")" = "$before_lock" ] || fail "format-set: a failed update or lock changed the lock"
[ "$(git -C "$proj/upstream-bad" worktree list | wc -l)" -eq 1 ] || fail "format-set: a failed update left upstream worktrees"

# update retires a skill that /setup-skills installed and upstream removed.
# A throwaway upstream: <old> has commit and old-skill, <new> drops old-skill.
up="$proj/upstream"
mkdir -p "$up/.agents/skills"
cp -R "$skills/_shared" "$skills/commit" "$up/.agents/skills/"
cp -R "$skills/commit" "$up/.agents/skills/old-skill"
mkdir -p "$up/.agents/skills/old-skill/scripts"
printf '#!/bin/sh\n' > "$up/.agents/skills/old-skill/scripts/old.sh"
chmod +x "$up/.agents/skills/old-skill/scripts/old.sh"
# a fact only old-skill reads: once old-skill is gone, no block names it
awk '/^<!-- facts:end -->$/ { print "| old fact | the fact only old-skill reads |" } { print }' \
  "$up/.agents/skills/old-skill/SKILL.md" > "$up/old-skill.md"
mv "$up/old-skill.md" "$up/.agents/skills/old-skill/SKILL.md"
ug() { tgit -C "$up" "$@"; }
ug init -q; ug add -A; ug commit -q -m old; old=$(ug rev-parse HEAD)
ug rm -rq .agents/skills/old-skill; ug commit -q -m new; new=$(ug rev-parse HEAD)
ug checkout -q "$old"
ug worktree add -q --detach "$proj/upstream-new" "$new"
newskills="$proj/upstream-new/.agents/skills"

# install_case <name> <skills line(s) of the profile>: a managed copy of
# commit and old-skill at <old>, with a link install writes, a profile fact
# only old-skill reads (old-fact) and one no installed skill reads
# (milestones, as install writes every fact), plus things the
# project made itself: a link to a target not built yet, an empty
# work-in-progress folder and a skill of its own, none in the lock.
install_case() {
  local dir="$proj/$1"
  mkdir -p "$dir/.agents" "$dir/.claude/skills"
  printf -- '---\nkind: managed\n%s\nfacts:\n  base: main\n  gates: [make check]\n  old-fact: legacy\n  milestones: none\n---\n' "$2" > "$dir/.agents/skills-profile.md"
  (
    cd "$dir"
    for s in commit old-skill; do "$setup" render .agents/skills-profile.md "$up/.agents/skills" "$s" >/dev/null; done
    ln -s ../../.agents/skills/old-skill .claude/skills/old-skill
    "$setup" lock .agents/skills-profile.md "$up/.agents/skills" "$old" >/dev/null
    ln -s ../../tools/own-link .claude/skills/own-link
    mkdir -p .agents/skills/draft-skill/assets .agents/skills/own-skill
    echo "own" > .agents/skills/own-skill/SKILL.md
  )
}

# own_intact <name> <output>: the project's own link, folder and skill are
# untouched, and the output never names them.
own_intact() {
  local dir="$proj/$1"
  [ -L "$dir/.claude/skills/own-link" ] || fail "$1: a link the project made was removed"
  [ -d "$dir/.agents/skills/draft-skill/assets" ] || fail "$1: an empty folder the project made was removed"
  [ -f "$dir/.agents/skills/own-skill/SKILL.md" ] || fail "$1: a skill the project added was touched"
  if printf '%s\n' "$2" | grep -qE 'own-link|draft-skill|own-skill'; then fail "$1: the output names something the project made: $2"; fi
}

in_dir() { local d="$proj/$1"; shift; (cd "$d" && "$@" 2>&1); }

# 1. Unedited, inline list: update asks; delete removes the folder and link.
install_case delete 'skills: [commit, old-skill]'
d="$proj/delete"
out=$(in_dir delete "$setup" update .agents/skills-profile.md "$up" "$old" "$new") || fail "delete: update failed: $out"
printf '%s\n' "$out" | grep -qF "ask-retire old-skill: no longer upstream" || fail "delete: update did not ask about old-skill"
if printf '%s\n' "$out" | grep -qE '^  (edited|added) '; then fail "delete: an unedited skill listed edited or added files"; fi
printf '%s\n' "$out" | grep -qF "decisions left: settle each ask-retire with setup.sh retire" || fail "delete: the closing line does not say to settle the ask-retire first"
grep -qF "old-skill" "$d/.agents/skills-profile.md" || fail "delete: update dropped old-skill from the profile before it was settled"
[ -f "$d/.agents/skills/old-skill/SKILL.md" ] || fail "delete: update deleted old-skill before the developer chose"
if printf '%s\n' "$out" | grep -qF "unread-fact"; then fail "delete: update named a fact the pending old-skill still reads, or one no skill read before: $out"; fi
out=$(in_dir delete "$setup" unread-facts .agents/skills-profile.md old-skill) || fail "delete: unread-facts failed: $out"
[ "$out" = "unread-fact old-fact: no installed skill reads it any more; ask whether to delete it from the profile's facts" ] || fail "delete: unread-facts old-skill did not name old-fact alone: $out"
out=$(in_dir delete "$setup" rerender .agents/skills-profile.md "$newskills") || fail "delete: rerender failed on a pending ask-retire: $out"
out=$(in_dir delete "$setup" retire .agents/skills-profile.md "$newskills" old-skill delete) || fail "delete: retire failed: $out"
if grep -qF "old-skill" "$d/.agents/skills-profile.md"; then fail "delete: old-skill is still in the profile"; fi
if grep -qF "/old-skill" "$d/.agents/skills/commit/SKILL.md"; then fail "delete: commit's skill-names row still names /old-skill"; fi
[ ! -e "$d/.agents/skills/old-skill" ] || fail "delete: the old-skill folder was left"
[ ! -L "$d/.claude/skills/old-skill" ] || fail "delete: the link install wrote was left"
printf '%s\n' "$out" | grep -qF "removed .agents/skills/old-skill/" || fail "delete: retire did not say it removed the folder"
printf '%s\n' "$out" | grep -qF "unread-fact old-fact: no installed skill" || fail "delete: retire did not name the fact only old-skill read: $out"
if printf '%s\n' "$out" | grep -E '^unread-fact ' | grep -vqF "unread-fact old-fact:"; then fail "delete: retire named a fact commit still reads, or one no skill read before: $out"; fi
grep -qF "old-fact: legacy" "$d/.agents/skills-profile.md" || fail "delete: retire deleted the unread fact instead of naming it"
grep -qF "commit" "$d/.agents/skills-profile.md" || fail "delete: commit was dropped from the profile"
in_dir delete "$setup" lock .agents/skills-profile.md "$newskills" "$new" >/dev/null
if grep -qF "old-skill" "$d/.agents/skills-lock.json"; then fail "delete: the lock still lists old-skill"; fi
out=$(in_dir delete "$setup" update .agents/skills-profile.md "$up" "$new" "$new") || fail "delete: the next update failed: $out"
if printf '%s\n' "$out" | grep -qF "retire"; then fail "delete: the next update retired something again"; fi
own_intact delete "$out"

# 2. Edited and added files, quoted block list: keep makes it the project's.
install_case keep "$(printf 'skills:\n  - commit\n  - "old-skill"')"
d="$proj/keep"
echo "project edit" >> "$d/.agents/skills/old-skill/SKILL.md"
echo "notes" > "$d/.agents/skills/old-skill/notes.md"
out=$(in_dir keep "$setup" update .agents/skills-profile.md "$up" "$old" "$new") || fail "keep: update failed: $out"
printf '%s\n' "$out" | grep -qF "  edited .agents/skills/old-skill/SKILL.md" || fail "keep: the edited file was not listed"
printf '%s\n' "$out" | grep -qF "  added .agents/skills/old-skill/notes.md" || fail "keep: the added file was not listed"
[ -f "$d/.agents/skills/old-skill/scripts/old.sh" ] || fail "keep: update deleted a file before the developer chose"
out=$(in_dir keep "$setup" retire .agents/skills-profile.md "$newskills" old-skill keep) || fail "keep: retire failed: $out"
grep -qF 'kept: [old-skill]' "$d/.agents/skills-profile.md" || fail "keep: old-skill is not in the profile's kept"
if printf '%s\n' "$out" | grep -qF "unread-fact"; then fail "keep: retire named a fact the kept old-skill still reads: $out"; fi
if grep -qF -- '- "old-skill"' "$d/.agents/skills-profile.md"; then fail "keep: old-skill is still in the profile's skills"; fi
grep -qF "/old-skill" "$d/.agents/skills/commit/SKILL.md" || fail "keep: commit's skill-names row does not name the kept /old-skill"
[ -f "$d/.agents/skills/old-skill/notes.md" ] && [ -L "$d/.claude/skills/old-skill" ] || fail "keep: the kept skill or its link was touched"
in_dir keep "$setup" lock .agents/skills-profile.md "$newskills" "$new" >/dev/null
if grep -qF "old-skill" "$d/.agents/skills-lock.json"; then fail "keep: the lock still lists old-skill"; fi
out=$(in_dir keep "$setup" update .agents/skills-profile.md "$up" "$new" "$new") || fail "keep: the next update failed: $out"
if printf '%s\n' "$out" | grep -qF "old-skill"; then fail "keep: the next update touched the kept skill: $out"; fi
[ -f "$d/.agents/skills/old-skill/SKILL.md" ] || fail "keep: the kept skill was removed"
own_intact keep "$out"

# 3. lock runs before retire: the question stays open for the next update.
install_case early 'skills: [commit, old-skill]'
d="$proj/early"
out=$(in_dir early "$setup" update .agents/skills-profile.md "$up" "$old" "$new") || fail "early: update failed: $out"
in_dir early "$setup" lock .agents/skills-profile.md "$newskills" "$new" >/dev/null
grep -qF ".agents/skills/old-skill/SKILL.md" "$d/.agents/skills-lock.json" || fail "early: the early lock dropped the pending skill's entries"
out=$(in_dir early "$setup" update .agents/skills-profile.md "$up" "$new" "$new") || fail "early: the next update failed: $out"
printf '%s\n' "$out" | grep -qF "ask-retire old-skill" || fail "early: after an early lock, the next update did not ask about old-skill again"
if printf '%s\n' "$out" | grep -qE '^  (edited|added) '; then fail "early: an unedited skill listed edited or added files after an early lock: $out"; fi
out=$(in_dir early "$setup" retire .agents/skills-profile.md "$newskills" old-skill delete) || fail "early: retire failed: $out"
in_dir early "$setup" lock .agents/skills-profile.md "$newskills" "$new" >/dev/null
if grep -qF "old-skill" "$d/.agents/skills-lock.json"; then fail "early: the lock still lists old-skill after it was settled"; fi
own_intact early "$out"

# 4. The project already deleted the skill: nothing to ask, the lock drops it.
install_case gone 'skills: [commit, old-skill]'
d="$proj/gone"
rm -rf "$d/.agents/skills/old-skill" "$d/.claude/skills/old-skill"
out=$(in_dir gone "$setup" update .agents/skills-profile.md "$up" "$old" "$new") || fail "gone: update failed: $out"
printf '%s\n' "$out" | grep -qF "retire old-skill: no longer upstream and none of its files" || fail "gone: update did not say it retired old-skill"
if printf '%s\n' "$out" | grep -qF "ask-retire"; then fail "gone: update asked about a skill already deleted"; fi
printf '%s\n' "$out" | grep -qF "unread-fact old-fact: no installed skill" || fail "gone: update did not name the fact only old-skill read: $out"
if printf '%s\n' "$out" | grep -qF "unread-fact milestones"; then fail "gone: update named a fact no skill read before: $out"; fi
if grep -qF "old-skill" "$d/.agents/skills-profile.md" "$d/.agents/skills-lock.json"; then fail "gone: old-skill is still in the profile or the lock"; fi
own_intact gone "$out"

# 5. doc-audit-full, merged into doc-audit: a copy rendered from the last
# upstream that had it, updated to this checkout's skills, retires it, keeps
# doc-audit with the fixes, leaves no file naming it and no fact unread. Needs that commit
# in this clone's history; a shallow clone without it skips the case.
last=$(git -C "$root" rev-list -1 HEAD -- .agents/skills/doc-audit-full/SKILL.md 2>/dev/null || true)
if [ -n "$last" ] && ! git -C "$root" cat-file -e "$last:.agents/skills/doc-audit-full/SKILL.md" 2>/dev/null; then
  last=$(git -C "$root" rev-parse -q --verify "$last^" || true)
fi
if [ -z "$last" ]; then
  echo "skip: merged: no commit with doc-audit-full in this clone's history"
else
  up2="$proj/upstream-merged"
  mkdir -p "$up2"
  git -C "$root" archive "$last" .agents/skills | tar -x -C "$up2"
  ug2() { tgit -C "$up2" "$@"; }
  ug2 init -q; ug2 add -A; ug2 commit -q -m old; old2=$(ug2 rev-parse HEAD)
  rm -rf "$up2/.agents/skills"; cp -R "$skills" "$up2/.agents/skills"
  ug2 add -A; ug2 commit -q -m new; new2=$(ug2 rev-parse HEAD)
  ug2 checkout -q "$old2"
  ug2 worktree add -q --detach "$proj/upstream-merged-new" "$new2"
  merged="$proj/upstream-merged-new/.agents/skills"
  d="$proj/merged"
  mkdir -p "$d/.agents" "$d/.claude/skills"
  printf -- '---\nkind: managed\nskills: [arrow-check, doc-audit, doc-audit-full, review-pr]\nassets: [node, generated-artifacts, frontend-ui]\nfacts:\n  repo: acme/widgets\n  base: main\n  wrapper: mise exec --\n  gates: [make check]\n  format-fix: make format\n---\n' > "$d/.agents/skills-profile.md"
  (
    cd "$d"
    for s in arrow-check doc-audit doc-audit-full review-pr; do
      "$setup" render .agents/skills-profile.md "$up2/.agents/skills" "$s" >/dev/null
      ln -s "../../.agents/skills/$s" ".claude/skills/$s"
    done
    "$setup" lock .agents/skills-profile.md "$up2/.agents/skills" "$old2" >/dev/null
  )
  grep -rqF "doc-audit-full" "$d/.agents/skills/review-pr/SKILL.md" || fail "merged: the old copy's skill-names row does not name doc-audit-full, so the case tests nothing"
  out=$(in_dir merged "$setup" update .agents/skills-profile.md "$up2" "$old2" "$new2") || fail "merged: update failed: $out"
  printf '%s\n' "$out" | grep -qF "ask-retire doc-audit-full: no longer upstream" || fail "merged: update did not ask about doc-audit-full: $out"
  if printf '%s\n' "$out" | grep -qE '^(conflict|ask-delete|ask-new) |^  (edited|added) '; then fail "merged: an unedited copy left something to decide besides the retire: $out"; fi
  out=$(in_dir merged "$setup" retire .agents/skills-profile.md "$merged" doc-audit-full delete) || fail "merged: retire failed: $out"
  if printf '%s\n' "$out" | grep -qF "unread-fact"; then fail "merged: a fact doc-audit-full read is read by no skill now: $out"; fi
  in_dir merged "$setup" lock .agents/skills-profile.md "$merged" "$new2" >/dev/null || fail "merged: lock failed"
  if grep -rlF "doc-audit-full" "$d/.agents" "$d/.claude"; then fail "merged: files above still name doc-audit-full"; fi
  [ ! -e "$d/.agents/skills/doc-audit-full" ] && [ ! -L "$d/.claude/skills/doc-audit-full" ] || fail "merged: the doc-audit-full folder or its link was left"
  grep -qF "doc-audit" "$d/.agents/skills-profile.md" || fail "merged: doc-audit was dropped from the profile"
  has "$d/.agents/skills/doc-audit/SKILL.md" "## --fix" "merged: doc-audit lacks the --fix steps"
  has "$d/.agents/skills/doc-audit/assets/field/generated-artifacts.md" "## Fix comments" "merged: doc-audit's generated-artifacts asset lacks the fix section"
  has "$d/.agents/skills/review-pr/SKILL.md" "/doc-audit --in" "merged: review-pr does not run the documentation audit"
  out=$(in_dir merged "$setup" update .agents/skills-profile.md "$up2" "$new2" "$new2") || fail "merged: the next update failed: $out"
  if printf '%s\n' "$out" | grep -qF "retire"; then fail "merged: the next update retired something again: $out"; fi
fi

if [ "$fails" -gt 0 ]; then echo "$fails check(s) failed"; exit 1; fi
echo "test-setup: all checks passed"
