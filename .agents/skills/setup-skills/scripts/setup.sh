#!/usr/bin/env bash
# The mechanical half of /setup-skills: render upstream skills with a
# project's facts, write the lock, and plan and apply an update. The skill
# itself works out the facts, writes the profile, asks the questions and
# decides conflicts; this script only does what has one right answer.
#
# Run from the project's top level. <profile> is .agents/skills-profile.md, or
# for a detached copy a temporary profile in the same format. <clone> is an
# upstream checkout; <skills> is its .agents/skills folder at the wanted commit.
#
# Usage: setup.sh [--wrap '<prefix>'] <command> ...
#   render <profile> <skills> <skill>
#       write .agents/skills/<skill>/ from <skills>/<skill>/, deleting the old
#       folder first: the connected assets only, with each if-none span
#       resolved against the facts, the facts block rendered, the
#       description's generic sentence removed, allowed-tools adapted.
#       Also writes .agents/skills/_shared/ (the files every skill reads)
#       when it is missing; update keeps it current after that
#   render-file <profile> <skill> <upstream-file> <rel-path>
#       print one upstream file as render would write it (rel-path is its
#       path inside the skill, e.g. SKILL.md or assets/index.md)
#   rerender <profile> <skills> [<skill>...]
#       rewrite only the facts block, description and allowed-tools of each
#       installed SKILL.md (all installed skills when none is named), keeping
#       every other line, so profile edits and add/remove reach them; a
#       skill <skills> no longer has is skipped
#   lock <profile> <skills> <commit>
#       write .agents/skills-lock.json: source, ref and commit from the
#       profile and <commit>, and for every file render would write from
#       <skills> (the upstream tree at <commit>) the git hash of that render,
#       never of the file on disk, so an edit stays an edit and a file the
#       project added stays unrecorded. A pending ask-retire (a profile
#       skill, not kept, that <skills> no longer has) keeps its existing
#       entries until retire settles it
#   plan <profile> <clone> <old> <new>
#       print one "<action> <path>" line per file an update touches, where
#       action is new, write, rerender, keep, merge, delete, ask-delete,
#       ask-new (a new upstream file whose path the project already uses)
#       or gone (installed once, deleted by the project since). First, one
#       line per retired skill: a skill the lock records (so /setup-skills
#       installed it) or the profile lists, that <new> no longer has, and
#       that is not kept. "ask-retire .agents/skills/<skill>" when files of
#       its folder are still here; "retire .agents/skills/<skill>" when none
#       are. A retired skill's files get no line of their own.
#   update <profile> <clone> <old> <new>
#       apply the plan: a skill on a retire line is taken out of the
#       profile's skills first, so no skill names it; new, write, rerender, delete and clean
#       merges are written; merge conflicts, ask-delete, ask-new and
#       ask-retire (with the files the project edited or added there) are
#       left untouched and listed. An ask-retire skill stays in the
#       profile's skills until retire settles it, so a lock run before that
#       leaves the question for the next update. Writes the lock only when
#       nothing is left to decide; otherwise settle each ask-retire, then
#       run lock. Ends with an unread-fact line per profile fact that a
#       facts block named before the update and none names after it.
#       Like lock, it first renders every connected asset of <new> to
#       nowhere and stops, changing nothing, if a span in one cannot be
#       resolved.
#   retire <profile> <skills> <skill> delete|keep
#       settle an ask-retire: delete removes .agents/skills/<skill>/ and a
#       .claude/skills/<skill> link of the form install writes; keep moves
#       the skill to the profile's kept, as the project's own skill. Either
#       way it leaves the profile's skills, and the other installed skills
#       are rerendered from <skills> (the upstream tree at <new>). Run lock
#       afterwards; the lock then no longer records the skill. Ends with an
#       unread-fact line per profile fact only the deleted skill named.
#   unread-facts <profile> <skill>
#       before removing <skill>: print "unread-fact <key>: ..." for each
#       fact under the profile's facts: that <skill>'s facts block names and
#       no other installed skill's does (wrapper excepted: it wraps
#       allowed-tools). Changes nothing.
#   assets <profile> <skills>
#       after the profile's assets changed: render in connected asset
#       files that are missing (each if-none span resolved), remove
#       unconnected ones (an edited one is listed, not removed), rewrite
#       each assets/index.md and rerender
#
# Profile: YAML frontmatter, a small subset. Top-level keys kind (managed or
# detached), source, ref, skills, kept, assets, wrapped-tools; facts nested
# under facts: by row name (lower case, spaces as dashes, <repo> as repo).
# A value is one line, an inline list [a, b], a block list of "- item"
# lines, or a "|" block of indented lines; a one-line value or list item may
# be in single or double quotes.
set -euo pipefail

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
WRAP=()
if [ "${1:-}" = "--wrap" ]; then
  [ $# -ge 2 ] || usage
  read -r -a WRAP <<<"$2"; shift 2
fi
run() { ${WRAP[@]+"${WRAP[@]}"} "$@"; }
die() { echo "setup.sh: $*" >&2; exit 1; }

DEST=.agents/skills
LOCK=.agents/skills-lock.json
SHARED=_shared   # not a skill: the files skills share, installed with any of them
KINDS="stack field code-comments"   # assets/<kind>/<id>.md, connected per id

# skills_of <profile>: the profile's skills (_shared is never one).
skills_of() { pget "$1" skills | grep -vx "$SHARED" || true; }

# is_asset <rel>: whether a path inside a skill is a connected-per-id asset,
# assets/<kind>/<id>.md for a kind in KINDS.
is_asset() {
  local k
  for k in $KINDS; do case "$1" in assets/"$k"/*) return 0 ;; esac; done
  return 1
}

# installed_dirs <profile> <skills>: the folders a managed copy tracks, the
# skills not kept plus _shared.
installed_dirs() {
  local kept s
  kept=$(pget "$1" kept)
  for s in $(skills_of "$1") "$SHARED"; do
    if ! has_line "$kept" "$s" && [ -d "$2/$s" ]; then echo "$s"; fi
  done
}

# --- profile -----------------------------------------------------------------

# pget <profile> <key> [facts]: the value, one item per line ("" if absent).
pget() {
  awk -v want="$2" -v nested="${3:-}" '
    function emit(v) { sub(/[ \t]+$/, "", v); if (v != "") print v }
    function trim(v) { sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v); return v }
    function unquote(v) { if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2); return v }
    NR == 1 && $0 == "---" { inside = 1; next }
    inside && $0 == "---" { exit }
    !inside { next }
    {
      line = $0
      match(line, /^ */); ind = RLENGTH
      # A blank line has no indent of its own, so it never ends a block, a
      # list or the facts section: a block keeps it (unless trailing), the
      # rest skip it.
      if (mode == "block") {
        if (trim(line) == "") { blanks++; next }
        if (ind > keyind) { for (; blanks > 0; blanks--) print ""; emit(substr(line, keyind + 3)); next }
        exit
      }
      if (trim(line) == "") next
      if (mode == "list") {
        if (ind > keyind && trim(line) ~ /^- /) { v = trim(line); emit(unquote(trim(substr(v, 3)))); next }
        exit
      }
      if (ind == 0) section = (line ~ /^facts:[ \t]*$/) ? "facts" : ""
      wantind = nested ? 2 : 0
      if (nested && section != "facts") next
      if (ind != wantind) next
      k = trim(line); i = index(k, ":"); if (i == 0) next
      key = substr(k, 1, i - 1); val = trim(substr(k, i + 1))
      if (key != want) next
      keyind = ind
      if (val == "|" || val == "|-") { mode = "block"; next }
      if (val == "") { mode = "list"; next }
      if (val ~ /^\[.*\]$/) {
        val = substr(val, 2, length(val) - 2)
        n = split(val, a, ","); for (j = 1; j <= n; j++) emit(unquote(trim(a[j])))
        exit
      }
      emit(unquote(val)); exit
    }' "$1"
}

# profile_list <profile> <key> add|drop <name>: add <name> to, or drop it
# from, a top-level list of the profile (inline [a, b] or block "- item"
# form; add writes "<key>: [<name>]" when the key is missing), and leave the
# rest of the file as it is.
profile_list() {
  local out
  out=$(mktemp)
  awk -v key="$2" -v op="$3" -v name="$4" '
    function trim(v) { sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v); return v }
    function unquote(v) { if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2); return v }
    function endlist() { if (op == "add" && !found) print ind "- " name; inlist = 0 }
    NR == 1 && $0 == "---" { fm = 1; print; next }
    fm && inlist && /^[ \t]+- / {
      match($0, /^[ \t]+/); ind = substr($0, 1, RLENGTH)
      if (unquote(trim(substr(trim($0), 3))) == name) { found = 1; if (op == "drop") next }
      print; next
    }
    fm && inlist && trim($0) != "" { endlist() }
    fm && $0 == "---" { if (op == "add" && !seen) print key ": [" name "]"; fm = 0; print; next }
    fm && index($0, key ":") == 1 && trim(substr($0, length(key) + 2)) == "" { seen = 1; inlist = 1; ind = "  "; print; next }
    fm && index($0, key ":") == 1 && trim(substr($0, length(key) + 2)) ~ /^\[.*\]$/ {
      seen = 1; v = trim(substr($0, length(key) + 2)); v = substr(v, 2, length(v) - 2)
      n = split(v, a, ","); out = ""
      for (i = 1; i <= n; i++) {
        item = trim(a[i]); if (item == "") continue
        if (unquote(item) == name) { found = 1; if (op == "drop") continue }
        out = out (out == "" ? "" : ", ") item
      }
      if (op == "add" && !found) out = out (out == "" ? "" : ", ") name
      print key ": [" out "]"; next
    }
    { print }' "$1" > "$out"
  cat "$out" > "$1"; rm -f "$out"
}

has_line() { case $'\n'"$1"$'\n' in *$'\n'"$2"$'\n'*) return 0 ;; esac; return 1; }

# --- rendering -----------------------------------------------------------------

# facts_block <profile> <skill> <generic SKILL.md>: the project form of the
# block, from the generic block's rows.
facts_block() {
  local profile=$1 skill=$2 generic=$3
  local kind installed assets wrapper
  kind=$(pget "$profile" kind); kind=${kind:-managed}
  installed=$(skills_of "$profile"; pget "$profile" kept)
  assets=$(present_assets "$profile" "$(dirname "$generic")")
  wrapper=$(pget "$profile" wrapper facts)

  if [ "$kind" = detached ]; then
    echo "Written by /setup-skills when this copy was made. This is the project's"
    echo "own copy: edit these values here."
  else
    echo "Written by /setup-skills from \`.agents/skills-profile.md\` (managed copy:"
    echo "edit the profile and run \`/setup-skills update\`, not this block)."
  fi
  echo

  # rows: "<fact name><TAB><rule>" between the markers; a *shared* row takes
  # its rule from _shared/facts.md
  shared="$(dirname "$generic")/../$SHARED/facts.md"; [ -f "$shared" ] || shared=/dev/null
  awk 'function row(line,  n, c, i) {
         gsub(/\\\|/, "\001", line)
         n = split(line, c, "|"); name = c[2]; rule = c[3]
         for (i = 4; i < n; i++) rule = rule "|" c[i]
         gsub(/^ +| +$/, "", name); gsub(/^ +| +$/, "", rule); gsub("\001", "\\|", rule) }
       /^\| Fact \|/ || /^\|---/ { next }
       FILENAME == ARGV[1] { if (/^\| /) { row($0); rules[name] = rule } next }
       /^<!-- facts:begin -->$/ { on = 1; next } /^<!-- facts:end -->$/ { on = 0 }
       on && /^\| / { row($0); if (rule == "*shared*") rule = rules[name]; print name "\t" rule }' "$shared" "$generic" |
  while IFS="$(printf '\t')" read -r name rule; do
    key=$(printf '%s' "$name" | tr -d '`<>' | tr 'A-Z ' 'a-z-')
    case "$key" in
      skill-names)
        list=$(printf '%s\n' "$installed" | sed 's|^|`/|; s|$|`|' | paste -sd, - | sed 's/,/, /g')
        echo "- **$name**: ${list:-none} run from this project's copy; any other skill as \`/aoi-skills:<name>\` from the plugin. Other skills are named in this file in their short form (\`/<name>\`); write each in the form this gives"
        continue ;;
      assets)
        if [ -n "$assets" ]; then
          echo "- **$name**: every file under \`assets/stack/\` and \`assets/field/\` applies ($(printf '%s\n' "$assets" | paste -sd, - | sed 's/,/, /g'))"
        else
          echo "- **$name**: none connected"
        fi
        continue ;;
    esac
    if [ "${rule#*read at run time}" != "$rule" ]; then
      echo "- **$name**: $rule"; continue
    fi
    value=$(pget "$profile" "$key" facts)
    apply=$(printf '%s' "$rule" | sed -n 's/.*, or none\. \(.*\)$/\1/p')
    if [ -z "$value" ] || [ "$value" = none ]; then
      tail=$(printf '%s' "$rule" | sed -n 's/.*or none (\(.*\)).*/ (\1)/p')
      [ -n "$tail" ] || tail=$(printf '%s' "$rule" | sed -n 's/.*without that section, \(.*\)$/; \1/p')
      [ "$key" = wrapper ] && apply=
      echo "- **$name**: none$tail${apply:+. $apply}"
      continue
    fi
    case "$key" in repo|base|wrapper|gates|format-fix|setup) code=1 ;; *) code= ;; esac
    [ "${value#none }" = "$value" ] || code=
    if [ "$(printf '%s\n' "$value" | wc -l)" -gt 1 ]; then
      if [ -n "$code" ]; then
        echo "- **$name**:${apply:+ $apply}"
        printf '%s\n' "$value" | awk '{ printf "  %d. `%s`\n", NR, $0 }'
      else
        echo "- **$name**:${apply:+ $apply}"
        printf '%s\n' "$value" | sed 's/^/  > /; s/ $//'
      fi
    else
      [ -n "$code" ] && value="\`$value\`"
      echo "- **$name**: $value${apply:+. $apply}"
    fi
  done
}

# present_assets <profile> <upstream skill dir>: connected ids this skill has.
present_assets() {
  local id
  for id in $(pget "$1" assets); do
    for k in $KINDS; do
      if [ -f "$2/assets/$k/$id.md" ]; then echo "$id"; break; fi
    done
  done
}

# allowed_entry <command> <wrapper> <wrapped tools>: the allowed-tools line
# for a gate, format-fix or setup command, written as the agent will run it.
# A trailing "# ..." note is dropped. The wrapper goes in front only when the
# command's first word is a tool the wrapper provides; anything else (a make
# target whose recipe calls the wrapper itself, the wrapper's own tool, a
# command that already carries the wrapper) runs as written.
allowed_entry() {
  local cmd=$1 wrapper=$2 tools=$3 first
  cmd=$(printf '%s' "$cmd" | sed 's/[[:space:]][[:space:]]*#.*$//; s/[[:space:]]*$//')
  [ -n "$cmd" ] || return 0
  first=${cmd%% *}
  if [ -n "$wrapper" ] && has_line "$(printf '%s\n' $tools)" "$first"; then
    echo "  - Bash($wrapper $cmd)"
  else
    echo "  - Bash($cmd)"
  fi
}

# render_skill_md <profile> <skill> <generic SKILL.md> <current SKILL.md>:
# the current file with its block, description and allowed-tools re-rendered.
render_skill_md() {
  local profile=$1 skill=$2 generic=$3 current=$4 block wrapper tools adds
  block=$(facts_block "$profile" "$skill" "$generic")
  wrapper=$(pget "$profile" wrapper facts); [ "$wrapper" = none ] && wrapper=
  tools=$(pget "$profile" wrapped-tools)
  adds=$(
    rows=$(awk '/^<!-- facts:begin -->$/{on=1} /^<!-- facts:end -->$/{on=0} on' "$generic")
    for key in gates format-fix setup; do
      label=$(printf '%s' "$key" | tr '-' ' ')
      [ "${rows#*"| $label |"}" != "$rows" ] || continue
      pget "$profile" "$key" facts | while IFS= read -r cmd; do
        [ -n "$cmd" ] && [ "$cmd" != none ] || continue
        [ "${cmd#none }" = "$cmd" ] || continue
        allowed_entry "$cmd" "$wrapper" "$tools"
      done
    done
    if [ -n "$wrapper" ]; then
      w=$(printf '%s' "$wrapper" | sed 's/[\/&]/\\&/g')   # a path's / would end the s command
      for t in $tools; do
        sed -n '/^allowed-tools:/,/^[^ ]/p' "$current" | sed -n "s/^  - Bash($t \(.*\))\$/  - Bash($w $t \1)/p"
      done
    fi
  )
  BLOCK=$block ADDS=$adds awk '
    BEGIN { block = ENVIRON["BLOCK"]; n = split(ENVIRON["ADDS"], add, "\n") }
    NR == 1 && $0 == "---" { fm = 1; print; next }
    fm && /^description:/ { sub(/ Generic copy: if a project skill named [^"]* instead\./, "") }
    fm && /^allowed-tools:/ { inat = 1; print; next }
    fm && inat && /^  - / { seen[$0] = 1; print; next }
    fm && inat { flush(); inat = 0; done = 1 }
    fm && $0 == "---" { if (!done && n > 0 && add[1] != "") { print "allowed-tools:"; flush() } fm = 0; print; next }
    /^<!-- facts:begin -->$/ { print; print block; skip = 1; next }
    /^<!-- facts:end -->$/ { skip = 0 }
    !skip { print }
    function flush(  i) { for (i = 1; i <= n; i++) if (add[i] != "" && !seen[add[i]]) { print add[i]; seen[add[i]] = 1 } }
  ' "$current"
}

# render_index <profile> <upstream skill dir> <index.md>: rows of unconnected
# ids removed.
render_index() {
  local keep
  keep=$(present_assets "$1" "$2" | paste -sd'|' -)
  awk -v keep="^(${keep})\$" -v none="${keep:+0}" '
    /^\| (stack|field) \| \[?`/ { id = $0; sub(/^\| (stack|field) \| \[?`/, "", id); sub(/`.*/, "", id); if (none != "0" || id !~ keep) next }
    /^\| `(stack|field)\/[^`]*\.md`/ { id = $0; sub(/^\| `(stack|field)\//, "", id); sub(/\.md`.*/, "", id); if (none != "0" || id !~ keep) next }
    { print }' "$3"
}

# wanted <profile> <upstream skill dir>: the files render would write, as
# paths inside the skill.
wanted() {
  local profile=$1 dir=$2 present f id
  present=$(present_assets "$profile" "$dir")
  (cd "$dir" && find . -type f | sed 's|^\./||' | sort) | while IFS= read -r f; do
    if is_asset "$f"; then
      if has_line "$present" "$(basename "$f" .md)"; then echo "$f"; fi
    elif [ "$f" = assets/index.md ]; then
      if [ -n "$present" ]; then echo "$f"; fi
    else
      echo "$f"
    fi
  done
}

# render_asset <profile> <asset file>: the asset with each
# "<!-- if-none <key> -->text<!-- /if-none -->" span (on one line) resolved:
# text kept when the profile's <key> fact is none or left out, dropped when
# the fact is set, the markers removed either way. A line a dropped span
# leaves blank, or a bare "- ", is removed, so a fallback for a set fact
# never reaches the copy. A span it cannot resolve (no key, a key outside
# [a-z-], no closer on the line) fails the render, naming file and line.
render_asset() {
  local profile=$1 file=$2 keys key value set=
  keys=$(grep -o '<!-- if-none [a-z-]* -->' "$file" | sed 's/^<!-- if-none //; s/ -->$//' | sort -u || true)
  for key in $keys; do
    value=$(pget "$profile" "$key" facts)
    if [ -n "$value" ] && [ "$value" != none ] && [ "${value#none }" = "$value" ]; then set="$set $key"; fi
  done
  awk -v set="$set " '
    {
      line = $0; out = ""; changed = 0
      while ((i = index(line, "<!-- if-none ")) > 0) {
        rest = substr(line, i + 13); j = index(rest, " -->"); key = substr(rest, 1, j - 1)
        body = substr(rest, j + 4); k = index(body, "<!-- /if-none -->")
        if (j == 0 || key !~ /^[a-z-]+$/) bad("an if-none opener needs a key of lower-case letters and dashes, then \" -->\"")
        if (k == 0) bad("an if-none span needs \"<!-- /if-none -->\" on the same line")
        out = out substr(line, 1, i - 1)
        if (index(" " set, " " key " ") == 0) out = out substr(body, 1, k - 1); else changed = 1
        line = substr(body, k + 17)
      }
      out = out line
      if (changed && out ~ /^[ \t]*(- )?[ \t]*$/) next
      print out
    }
    function bad(why) { print "setup.sh: " FILENAME ":" FNR ": " why > "/dev/stderr"; exit 2 }' "$file"
}

# check_assets <profile> <skills>: render every connected asset of the
# installed skills in <skills> to nowhere, so a span render_asset cannot
# resolve stops a command before it writes anything. Returns 1 on the first
# failure, after render_asset has named the file and line.
check_assets() {
  local profile=$1 skills=$2 s rel
  for s in $(installed_dirs "$profile" "$skills"); do
    for rel in $(wanted "$profile" "$skills/$s"); do
      is_asset "$rel" || continue
      render_asset "$profile" "$skills/$s/$rel" >/dev/null || return 1
    done
  done
}

# render_file <profile> <skill> <upstream file> <rel> [<upstream skill dir>]
render_file() {
  local profile=$1 skill=$2 file=$3 rel=$4 dir=${5:-${3%/"$4"}}
  if is_asset "$rel"; then render_asset "$profile" "$file"; return; fi
  case "$rel" in
    SKILL.md) render_skill_md "$profile" "$skill" "$file" "$file" ;;
    assets/index.md) render_index "$profile" "$dir" "$file" ;;
    *) cat "$file" ;;
  esac
}

# emit <profile> <skill> <upstream skill dir> <rel> <dest>: render one file
# into <dest> through a temporary file, so a failed render leaves <dest> as
# it was; keeps the upstream file's executable bit.
emit() {
  local profile=$1 skill=$2 dir=$3 rel=$4 dest=$5
  mkdir -p "$(dirname "$dest")"
  render_file "$profile" "$skill" "$dir/$rel" "$rel" "$dir" > "$dest.setup-tmp" ||
    { rm -f "$dest.setup-tmp"; die "could not render $dir/$rel"; }
  [ ! -x "$dir/$rel" ] || chmod +x "$dest.setup-tmp"
  mv "$dest.setup-tmp" "$dest"
}

render_skill() {
  local profile=$1 skills=$2 skill=$3 src="$2/$3"
  [ -f "$src/SKILL.md" ] || die "no upstream skill $skill in $skills"
  [ "$skill" != setup-skills ] || die "setup-skills is never copied into a project"
  write_dir "$profile" "$src" "$skill"
  [ -d "$DEST/$SHARED" ] || [ ! -d "$skills/$SHARED" ] || write_dir "$profile" "$skills/$SHARED" "$SHARED"
}

write_dir() {
  local profile=$1 src=$2 name=$3 rel
  rm -rf "${DEST:?}/$name"
  wanted "$profile" "$src" | while IFS= read -r rel; do
    emit "$profile" "$name" "$src" "$rel" "$DEST/$name/$rel"
  done
  echo "rendered $DEST/$name"
}

# rerender_one: re-render an installed SKILL.md in place. The installed block
# holds values, not rules, so the rows come from the generic upstream file.
rerender_one() {
  local profile=$1 skill=$2 generic=$3 out
  out=$(mktemp)
  render_skill_md "$profile" "$skill" "$generic" "$DEST/$skill/SKILL.md" > "$out"
  cat "$out" > "$DEST/$skill/SKILL.md"; rm -f "$out"
}

# --- lock ----------------------------------------------------------------------

lock_files() { [ -f "$LOCK" ] && sed -n 's/^    "\(.*\)": "\([0-9a-f]*\)",\{0,1\}$/\1 \2/p' "$LOCK" || true; }
lock_hash() { lock_files | awk -v p="$1" '$1 == p { print $2 }'; }

write_lock() {
  local profile=$1 skills=$2 commit=$3 source ref first=1 s rel h kept pending=
  source=$(pget "$profile" source); ref=$(pget "$profile" ref)
  [ -d "$skills" ] || die "no upstream skills folder $skills"
  check_assets "$profile" "$skills" || exit 1
  # A pending ask-retire (a profile skill, not kept, that <skills> no longer
  # has) keeps its entries until retire settles it, so its edited and added
  # files can still be told apart. Read them before the lock is rewritten.
  kept=$(pget "$profile" kept)
  for s in $(skills_of "$profile"); do
    if ! has_line "$kept" "$s" && [ ! -f "$skills/$s/SKILL.md" ]; then
      pending="$pending$(lock_files | awk -v d="$DEST/$s/" 'index($1, d) == 1 { printf "%s\t%s\n", $1, $2 }')"$'\n'
    fi
  done
  {
    echo "{"
    echo "  \"source\": \"${source:-anrusina/aoi-skills}\","
    echo "  \"ref\": \"${ref}\","
    echo "  \"commit\": \"$commit\","
    echo "  \"files\": {"
    {
      for s in $(installed_dirs "$profile" "$skills"); do
        wanted "$profile" "$skills/$s" | while IFS= read -r rel; do
          h=$(render_file "$profile" "$s" "$skills/$s/$rel" "$rel" "$skills/$s" | run git hash-object --stdin)
          printf '%s\t%s\n' "$DEST/$s/$rel" "$h"
        done
      done
      printf '%s' "$pending" | grep -v '^$' || true
    } | sort | while IFS="$(printf '\t')" read -r rel h; do
      [ $first -eq 1 ] || printf ',\n'
      printf '    "%s": "%s"' "$rel" "$h"
      first=0
    done
    printf '\n  }\n}\n'
  } > "$LOCK"
  echo "wrote $LOCK at $commit"
}

# --- update --------------------------------------------------------------------

plan() {
  local profile=$1 clone=$2 old=$3 new=$4 kept retired tmp s rel p h ours_h
  kept=$(pget "$profile" kept)
  tmp=$(mktemp -d)
  run git -C "$clone" worktree add -q --detach "$tmp/new" "$new" >/dev/null
  retired=$(retired_skills "$profile" "$tmp/new/.agents/skills")
  for s in $retired; do
    if [ -d "$DEST/$s" ] && [ -n "$(find "$DEST/$s" -type f -print -quit)" ]; then
      echo "ask-retire $DEST/$s"
    else
      echo "retire $DEST/$s"
    fi
  done
  {
    lock_files | awk '{ print $1 }'
    for s in $(installed_dirs "$profile" "$tmp/new/.agents/skills"); do
      wanted "$profile" "$tmp/new/.agents/skills/$s" | sed "s|^|$DEST/$s/|"
    done
  } | sort -u | while IFS= read -r p; do
    s=$(printf '%s' "$p" | cut -d/ -f3)
    has_line "$kept" "$s" && continue
    has_line "$retired" "$s" && continue
    rel=${p#"$DEST/$s/"}
    h=$(lock_hash "$p")
    in_new=; [ -f "$tmp/new/$p" ] && has_line "$(wanted "$profile" "$tmp/new/.agents/skills/$s")" "$rel" && in_new=1
    if [ -z "$h" ]; then
      if [ -e "$p" ]; then echo "ask-new $p"; else echo "new $p"; fi
      continue
    fi
    [ -e "$p" ] || { echo "gone $p"; continue; }
    ours_h=$(run git hash-object "$p")
    if [ -z "$in_new" ]; then
      if [ "$ours_h" = "$h" ]; then echo "delete $p"; else echo "ask-delete $p"; fi
      continue
    fi
    if [ "$ours_h" = "$h" ]; then echo "write $p"; continue; fi
    if run git -C "$clone" diff --quiet "$old" "$new" -- "$p"; then
      if [ "$rel" = SKILL.md ]; then echo "rerender $p"; else echo "keep $p"; fi
    else
      echo "merge $p"
    fi
  done
  run git -C "$clone" worktree remove --force "$tmp/new"
  rm -rf "$tmp"
}

# retired_skills <profile> <skills>: the skills /setup-skills installed (the
# lock records files of them) or the profile lists, that <skills> (the new
# upstream tree) no longer has; never _shared or a kept skill. A folder the
# project added has no lock entry and is never one.
retired_skills() {
  local kept s
  kept=$(pget "$1" kept)
  { lock_files | awk '{ print $1 }' | cut -d/ -f3; skills_of "$1"; } | sort -u | while IFS= read -r s; do
    if [ -n "$s" ] && [ "$s" != "$SHARED" ] && ! has_line "$kept" "$s" && [ ! -f "$2/$s/SKILL.md" ]; then
      echo "$s"
    fi
  done
}

# retire_files <skill>: the files of a retired skill's folder that the
# project edited (hash differs from the lock) or added (not in the lock).
retire_files() {
  local f h
  [ -d "$DEST/$1" ] || return 0
  find "$DEST/$1" -type f | sort | while IFS= read -r f; do
    h=$(lock_hash "$f")
    if [ -z "$h" ]; then echo "  added $f"
    elif [ "$(run git hash-object "$f")" != "$h" ]; then echo "  edited $f"; fi
  done
}

# blocks [<skill>]: the SKILL.md of every installed skill but <skill>.
blocks() {
  local f
  for f in "$DEST"/*/SKILL.md; do
    [ -f "$f" ] && [ "$f" != "$DEST/${1:-}/SKILL.md" ] && echo "$f"
  done
  return 0
}

# named_facts: the fact keys named by the facts blocks of the SKILL.md files
# listed on stdin, rendered (- **<name>**:) or generic (| <name> | ... |).
named_facts() {
  local f files=()
  while IFS= read -r f; do files+=("$f"); done
  [ ${#files[@]} -gt 0 ] || return 0
  awk '/^<!-- facts:begin -->$/ { on = 1; next } /^<!-- facts:end -->$/ { on = 0; next }
       !on { next }
       /^- \*\*/ { v = $0; sub(/^- \*\*/, "", v); i = index(v, "**:"); if (i) print substr(v, 1, i - 1); next }
       /^\| Fact \|/ || /^\|---/ { next }
       /^\| / { split($0, c, "|"); v = c[2]; gsub(/^ +| +$/, "", v); print v }' "${files[@]}" |
  tr -d '`<>' | tr 'A-Z ' 'a-z-' | sort -u
}

# unread_facts <profile> <before> <after>: one line per fact under the
# profile's facts: that <before> names and <after> does not (each a
# named_facts set), so only the facts this command stopped reading: one a
# retired or removed skill alone read, or a row upstream dropped. A fact no
# skill read before (install writes them all) is never named. wrapper is
# always read: it wraps allowed-tools. The profile is left as it is.
unread_facts() {
  local before=$2 after=$3 key
  awk 'NR == 1 && $0 == "---" { inside = 1; next }
       inside && $0 == "---" { exit }
       !inside { next }
       /^[^ \t]/ { facts = ($0 ~ /^facts:[ \t]*$/); next }
       facts && /^  [^ \t-][^:]*:/ { k = $0; sub(/^  /, "", k); sub(/:.*/, "", k); print k }' "$1" |
  while IFS= read -r key; do
    [ "$key" != wrapper ] || continue
    if has_line "$before" "$key" && ! has_line "$after" "$key"; then
      echo "unread-fact $key: no installed skill reads it any more; ask whether to delete it from the profile's facts"
    fi
  done
}

# unlink_skill <skill>: remove .claude/skills/<skill> only when it is a link
# of the form install writes, ../../.agents/skills/<skill>, and no longer
# resolves; a link the project made is never touched.
unlink_skill() {
  local l=".claude/skills/$1"
  if [ -L "$l" ] && [ ! -e "$l" ] && [ "$(readlink "$l")" = "../../$DEST/$1" ]; then
    rm -f "$l"; echo "unlink $l"
  fi
}

# retire_skill <profile> <skills> <skill> delete|keep: settle an ask-retire.
retire_skill() {
  local profile=$1 skills=$2 skill=$3 choice=$4 s before
  [ ! -f "$skills/$skill/SKILL.md" ] || die "$skill is still upstream in $skills: use remove, not retire"
  before=$(blocks | named_facts)
  case "$choice" in
    delete)
      rm -rf "${DEST:?}/$skill"
      unlink_skill "$skill"
      profile_list "$profile" skills drop "$skill"
      echo "removed $DEST/$skill/" ;;
    keep)
      profile_list "$profile" skills drop "$skill"
      profile_list "$profile" kept add "$skill"
      echo "kept $skill: the project's own skill from now on (the profile's kept)" ;;
    *) usage ;;
  esac
  for s in $(skills_of "$profile"); do
    if [ -d "$DEST/$s" ] && [ -f "$skills/$s/SKILL.md" ]; then
      rerender_one "$profile" "$s" "$skills/$s/SKILL.md"; echo "rerender $DEST/$s/SKILL.md"
    fi
  done
  unread_facts "$profile" "$before" "$(blocks | named_facts)"
}

update() {
  local profile=$1 clone=$2 old=$3 new=$4 tmp action p s rel left=0 conflicts before
  tmp=$(mktemp -d); conflicts=$(mktemp -d "${TMPDIR:-/tmp}/setup-skills-conflicts-XXXXXX")
  run git -C "$clone" worktree add -q --detach "$tmp/old" "$old" >/dev/null
  run git -C "$clone" worktree add -q --detach "$tmp/new" "$new" >/dev/null
  drop_trees() {
    run git -C "$clone" worktree remove --force "$tmp/old"
    run git -C "$clone" worktree remove --force "$tmp/new"
    rm -rf "$tmp" "$conflicts"
  }
  check_assets "$profile" "$tmp/new/.agents/skills" || { drop_trees; die "nothing was changed"; }
  plan "$profile" "$clone" "$old" "$new" > "$tmp/plan"
  # the facts read before: the installed blocks, plus the old upstream rows
  # of a retired skill whose folder is already gone
  before=$( { blocks; sed -n "s|^retire $DEST/||p" "$tmp/plan" | while IFS= read -r s; do
      [ ! -f "$tmp/old/$DEST/$s/SKILL.md" ] || echo "$tmp/old/$DEST/$s/SKILL.md"
    done; } | named_facts)
  while read -r action p; do
    s=$(printf '%s' "$p" | cut -d/ -f3); rel=${p#"$DEST/$s/"}
    case "$action" in
      retire)
        profile_list "$profile" skills drop "$s"
        [ ! -d "$DEST/$s" ] || find "$DEST/$s" -depth -type d -empty -delete
        unlink_skill "$s"
        echo "retire $s: no longer upstream and none of its files are left here; taken out of the profile, and the lock drops it" ;;
      ask-retire)
        echo "ask-retire $s: no longer upstream; it stays in the profile's skills until settled. Delete (the default) or keep it: setup.sh retire $profile $tmp/new/.agents/skills $s delete|keep"
        retire_files "$s"
        left=1 ;;
      new|write)
        emit "$profile" "$s" "$tmp/new/.agents/skills/$s" "$rel" "$p"
        echo "$action $p" ;;
      rerender)
        rerender_one "$profile" "$s" "$tmp/new/$p"; echo "rerender $p" ;;
      keep|gone) echo "$action $p" ;;
      delete) rm -f "$p"; echo "delete $p" ;;
      merge)
        base="$conflicts/$s-$(basename "$rel").base"; theirs="$conflicts/$s-$(basename "$rel").theirs"
        if [ -f "$tmp/old/$p" ]; then
          render_file "$profile" "$s" "$tmp/old/$p" "$rel" "$tmp/old/.agents/skills/$s" > "$base"
        else : > "$base"; fi
        render_file "$profile" "$s" "$tmp/new/$p" "$rel" "$tmp/new/.agents/skills/$s" > "$theirs"
        out=$(mktemp)
        if run git merge-file -p "$p" "$base" "$theirs" > "$out"; then
          cat "$out" > "$p"; rm -f "$out"
          [ "$rel" != SKILL.md ] || rerender_one "$profile" "$s" "$tmp/new/$p"
          rm -f "$base" "$theirs"
          echo "merged $p"
        else
          mv "$out" "$conflicts/$s-$(basename "$rel").merged"
          echo "conflict $p base=$base theirs=$theirs merged=$conflicts/$s-$(basename "$rel").merged"
          left=1
        fi ;;
      ask-delete|ask-new)
        echo "$action $p upstream=$tmp/new/$p"; left=1 ;;
    esac
  done < "$tmp/plan"
  unread_facts "$profile" "$before" "$(blocks | named_facts)"
  if [ $left -eq 0 ]; then
    write_lock "$profile" "$tmp/new/.agents/skills" "$new"
    drop_trees
  else
    if grep -q '^ask-retire ' "$tmp/plan"; then
      echo "decisions left: settle each ask-retire with setup.sh retire $profile $tmp/new/.agents/skills <skill> delete|keep, write each chosen file, then run: setup.sh lock $profile $tmp/new/.agents/skills $new"
    else
      echo "decisions left: write each chosen file, then run: setup.sh lock $profile $tmp/new/.agents/skills $new"
    fi
    echo "upstream trees kept for comparing: old=$tmp/old new=$tmp/new"
  fi
}

assets() {
  local profile=$1 skills=$2 s f id present
  for s in $(installed_dirs "$profile" "$skills"); do
    [ -d "$DEST/$s" ] || continue
    present=$(present_assets "$profile" "$skills/$s")
    for f in $(for k in $KINDS; do echo "$skills/$s/assets/$k/"*.md; done); do
      [ -f "$f" ] || continue
      id=$(basename "$f" .md); rel=${f#"$skills/$s/"}
      if has_line "$present" "$id"; then
        [ -e "$DEST/$s/$rel" ] || { emit "$profile" "$s" "$skills/$s" "$rel" "$DEST/$s/$rel"; echo "connect $DEST/$s/$rel"; }
      elif [ -e "$DEST/$s/$rel" ]; then
        h=$(lock_hash "$DEST/$s/$rel")
        if [ -n "$h" ] && [ "$(run git hash-object "$DEST/$s/$rel")" != "$h" ]; then
          echo "edited, not removed: $DEST/$s/$rel"
        else
          rm -f "$DEST/$s/$rel"; echo "disconnect $DEST/$s/$rel"
        fi
      fi
    done
    if [ -n "$present" ] && [ -f "$skills/$s/assets/index.md" ]; then
      render_index "$profile" "$skills/$s" "$skills/$s/assets/index.md" > "$DEST/$s/assets/index.md"
    else
      rm -f "$DEST/$s/assets/index.md"
    fi
    for k in $KINDS; do rmdir "$DEST/$s/assets/$k" 2>/dev/null || true; done
    rmdir "$DEST/$s/assets" 2>/dev/null || true
    [ "$s" = "$SHARED" ] || rerender_one "$profile" "$s" "$skills/$s/SKILL.md"
  done
}

cmd=${1:-}; [ $# -gt 0 ] && shift
case "$cmd" in
  render) [ $# -eq 3 ] || usage; render_skill "$@" ;;
  render-file) [ $# -eq 4 ] || usage; render_file "$1" "$2" "$3" "$4" ;;
  rerender)
    [ $# -ge 2 ] || usage
    profile=$1 skills=$2; shift 2
    [ $# -gt 0 ] || set -- $(skills_of "$profile")
    for s in "$@"; do
      # a skill upstream no longer has (an ask-retire not yet settled) has
      # nothing to render from
      [ -d "$DEST/$s" ] && [ -f "$skills/$s/SKILL.md" ] || continue
      rerender_one "$profile" "$s" "$skills/$s/SKILL.md"; echo "rerender $DEST/$s/SKILL.md"
    done ;;
  lock) [ $# -eq 3 ] || usage; write_lock "$@" ;;
  retire) [ $# -eq 4 ] || usage; retire_skill "$@" ;;
  unread-facts)
    [ $# -eq 2 ] || usage
    [ -f "$DEST/$2/SKILL.md" ] || die "$2 is not installed in $DEST"
    unread_facts "$1" "$(blocks | named_facts)" "$(blocks "$2" | named_facts)" ;;
  plan) [ $# -eq 4 ] || usage; plan "$@" ;;
  update) [ $# -eq 4 ] || usage; update "$@" ;;
  assets) [ $# -eq 2 ] || usage; assets "$@" ;;
  *) usage ;;
esac
