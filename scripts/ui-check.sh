#!/bin/bash
# MIT License - Copyright (c) fintonlabs.com
# Drives the real app against a throwaway folder and checks the result on disk.
# Usage: scripts/ui-check.sh [folder for screenshots]
set -euo pipefail
cd "$(dirname "$0")/.."
SHOTS="${1:-}"
T="$(cd "$(mktemp -d)" && pwd -P)"
SUITE="strata.uicheck.$$"
trap 'command rm -rf "$T"; defaults delete "$SUITE" >/dev/null 2>&1 || true' EXIT

A="$T/Projects"; B="$T/Archive"
mkdir -p "$A"/{Website/img,Website/src,Holiday,Music,Empty} "$B/Website"
big() { mkdir -p "$(dirname "$1")"; head -c "$2" /dev/urandom > "$1"; }
n=0
while IFS= read -r p && [ $n -lt 8 ]; do n=$((n+1)); sips -Z 900 -s format jpeg "$p" --out "$A/Holiday/Beach $n.jpg" >/dev/null 2>&1 || true
done < <(find "/System/Library/Desktop Pictures" -maxdepth 2 \( -name '*.heic' -o -name '*.jpg' \) -size +100k 2>/dev/null)
for i in 1 2 3; do cp "$A/Holiday/Beach $i.jpg" "$A/Photo $i.jpg" 2>/dev/null || big "$A/Photo $i.jpg" 90000; done
big "$A/Holiday/clip.mov" 2600000; big "$A/Website/img/hero.png" 900000; big "$A/Website/img/logo.svg" 60000
for f in index.html app.ts style.css; do big "$A/Website/src/$f" 240000; done
big "$A/Music/demo.wav" 1900000; big "$A/Music/take 2.mp3" 700000; big "$A/Music/notes.txt" 40000
big "$A/backup.zip" 1300000; big "$A/Interview.mov" 2100000; big "$A/Voice memo.m4a" 480000
printf '# Notes\n\nCall the printer on Friday.\n' > "$A/Notes.md"; printf 'name,amount\nrent,1200\n' > "$A/Budget.csv"
printf 'let x = 1\n' > "$A/script.swift"; touch "$A/.hidden"
printf old > "$B/Website/old.txt"
if command -v git >/dev/null; then (cd "$A" && git init -q -b main && git add Notes.md Budget.csv && git -c user.name=t -c user.email=t@t commit -qm x && echo more >> Notes.md); fi

mkdir -p "$T/Outer/Big"; (cd "$T/Outer/Big" && for i in $(seq 1 3000); do : > "file $i.txt"; done)
S="$T/script"; shot() { [ -n "$SHOTS" ] && echo "shot $SHOTS/$1.png" || true; }
{
echo "size 1360x840"; echo "go $A"; echo "other $B"; echo "wait 1.5"; shot 01-list
echo "# two panes, real key presses"
echo "active 0"; echo "key tab"; echo "active 1"; echo "key tab"; echo "active 0"; echo "focus Outline"
echo "select Notes.md,Budget.csv,Photo 1.jpg"; echo "selected Budget.csv,Notes.md,Photo 1.jpg"
echo "key F5"; echo "idle"; echo "exists $B/Notes.md"; echo "exists $B/Photo 1.jpg"; echo "exists $A/Notes.md"; shot 02-copied
echo "key cmd+z"; echo "wait 1"; echo "missing $B/Notes.md"; echo "missing $B/Photo 1.jpg"
echo "key shift+cmd+z"; echo "wait 1"; echo "exists $B/Notes.md"; echo "key cmd+z"; echo "wait 1"; echo "missing $B/Notes.md"; echo "cmd redo"; echo "wait 1"; echo "exists $B/Notes.md"
echo "select backup.zip"; echo "key F6"; echo "idle"; echo "exists $B/backup.zip"; echo "missing $A/backup.zip"
echo "key cmd+z"; echo "wait 1"; echo "exists $A/backup.zip"
echo "# clipboard: cut here, paste there"
echo "select script.swift,Voice memo.m4a"; echo "key cmd+x"; echo "pane 1"; echo "key cmd+v"; echo "idle"
echo "exists $B/script.swift"; echo "missing $A/script.swift"; echo "exists $B/Voice memo.m4a"; echo "key cmd+z"; echo "wait 1"; echo "exists $A/script.swift"; echo "pane 0"
echo "# type to select, navigate"
echo "type int"; echo "selected Interview.mov"; echo "wait 1"
echo "select Holiday"; echo "key cmd+o"; echo "wait 0.6"; echo "at $A/Holiday"; echo "key delete"; echo "wait 0.6"; echo "at $A"; echo "selected Holiday"
echo "key cmd+["; echo "wait 0.5"; echo "at $A/Holiday"; echo "key cmd+["; echo "wait 0.5"; echo "at $A"
echo "# new folder, then trash and undo"
echo "key F7"; echo "wait 1"; echo "exists $A/New Folder"; echo "focus NSTextView"; echo "type Plans"; echo "key return"; echo "wait 0.8"; echo "exists $A/Plans"
echo "select Plans"; echo "key F8"; echo "wait 1"; echo "missing $A/Plans"; echo "key cmd+z"; echo "wait 1"; echo "exists $A/Plans"
echo "# search"
echo "query kind:image"; echo "shown Photo 1.jpg,Photo 2.jpg,Photo 3.jpg"; echo "query beach"; echo "scope Subfolders"; echo "wait 1"; shot 03-search; echo "query "; echo "wait 0.3"
echo "# every kind of question to Spotlight: a wrongly built one ends the app"
for s in "This Mac" "Inside files"; do echo "scope $s"; for q in "safari" "safari app" "kind:image" "ext:pdf" "kind:folder" "beach kind:image" "a\"b'c*%@\\"; do echo "query $q"; echo "searched"; done; done
echo "query "; echo "scope Subfolders"; echo "recents"; echo "searched"; echo "tagged Red"; echo "searched"; echo "go $A"; echo "wait 0.8"
echo "# a filter must never leave something hidden selected"
echo "select Website"; echo "query beach"; echo "wait 1"; echo "selected "; echo "query "; echo "wait 0.3"
echo "query beach"; echo "scope Subfolders"; echo "wait 1"; echo "select Beach 1.jpg"; echo "query "; echo "wait 0.5"; echo "selected "
echo "# a finished operation must not change what was picked in the meantime"
echo "select Plans"; echo "cmd trash"; echo "pane 1"; echo "select Website"; echo "wait 1.5"; echo "selected Website"; echo "key cmd+z"; echo "wait 1"; echo "pane 0"; echo "exists $A/Plans"
echo "# the folder changing must not end a rename"
echo "select Notes.md"; echo "key F2"; echo "wait 0.5"; echo "type Hal"; echo "make $A/arrived.txt"; echo "wait 1.5"; echo "focus NSTextView"; echo "exists $A/Notes.md"; echo "type f"; echo "key return"; echo "wait 1"; echo "exists $A/Half.md"; echo "key cmd+z"; echo "wait 1"; echo "exists $A/Notes.md"
echo "# Return pressed before a typed path has been looked up"
echo "select script.swift"; echo "cmd moveTo"; echo "wait 0.5"; echo "type $T/Outer/Big"; echo "key return"; echo "wait 1.5"; echo "exists $T/Outer/Big/script.swift"; echo "missing $B/script.swift"; echo "key cmd+z"; echo "wait 1"; echo "exists $A/script.swift"
echo "select script.swift"; echo "cmd moveTo"; echo "wait 0.5"; echo "type $T/Nowhere"; echo "key return"; echo "wait 1"; echo "exists $A/script.swift"; echo "closeui"; echo "wait 0.3"
echo "# a big folder"
echo "go $T/Outer"; echo "wait 0.8"; echo "quick Big"; echo "go $A"; echo "wait 0.8"
echo "# drag and drop"
echo "drop Budget.csv,script.swift > Holiday"; echo "idle"; echo "exists $A/Holiday/Budget.csv"; echo "missing $A/Budget.csv"; echo "key cmd+z"; echo "wait 1"; echo "exists $A/Budget.csv"
echo "drop Website > Website"; echo "idle"; echo "exists $A/Website/src"
echo "# name clashes ask first"
echo "select Website"; echo "key F5"; echo "wait 1"; shot 14-conflict; echo "press Merge"; echo "idle"; echo "exists $B/Website/old.txt"; echo "exists $B/Website/src/app.ts"
echo "key cmd+z"; echo "wait 1"; echo "exists $B/Website/old.txt"; echo "missing $B/Website/src"
echo "select Website"; echo "key F5"; echo "wait 1"; echo "press Replace"; echo "idle"; echo "missing $B/Website/old.txt"; echo "key cmd+z"; echo "wait 1"; echo "exists $B/Website/old.txt"
echo "select Website"; echo "key F5"; echo "wait 1"; echo "press Cancel"; echo "wait 0.5"; echo "missing $B/Website/src"
echo "# quick look"
echo "select Photo 1.jpg"; echo "key space"; echo "wait 1"; echo "previewing yes"; echo "cmd quickLook"; echo "wait 0.5"; echo "previewing no"
echo "# tray and AI plan"
echo "select Notes.md"; echo "key cmd+b"; echo "wait 0.4"
echo "cmd ask"; echo 'plan {"reply":"The photos can go in one folder, and the recordings in another. Two names could be clearer.","filter":"","actions":[{"op":"move","source":"Photo 1.jpg","target":"Pictures"},{"op":"move","source":"Photo 2.jpg","target":"Pictures"},{"op":"rename","source":"Voice memo.m4a","target":"Printer call.m4a"},{"op":"trash","source":"backup.zip","target":""},{"op":"move","source":"Notes.md","target":"../../etc"}]}'
echo "wait 0.6"; shot 04-ai; echo "closeui"; echo "cmd tray"
echo "# every view"
echo "cmd inspector"; echo "select Holiday"; echo "wait 1.2"; shot 05-inspector; echo "cmd inspector"
echo "cmd asIcons"; echo "wait 1.5"; echo "focus Grid"; shot 06-icons
echo "cmd asColumns"; echo "select Holiday"; echo "wait 1"; shot 07-columns
echo "cmd split"; echo "cmd asGallery"; echo "select Photo 1.jpg"; echo "wait 1.5"; shot 08-gallery
echo "cmd asMap"; echo "wait 1.5"; shot 09-map
echo "cmd asList"; echo "expand Website"; echo "wait 0.8"; shot 10-expanded
echo "cmd palette"; echo "wait 0.8"; shot 11-palette; echo "closeui"
echo "cmd selectAll"; echo "cmd batchRename"; echo "wait 1"; shot 12-rename; echo "closeui"; echo "wait 0.5"
echo "cmd health"; echo "wait 5"; shot 13-health
} > "$S"
swift build 2>&1 | grep -E "error:" && exit 1
STRATA_DEFAULTS="$SUITE" STRATA_SCRIPT="$S" .build/debug/Strata
