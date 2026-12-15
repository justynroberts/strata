#!/bin/bash
# MIT License - Copyright (c) fintonlabs.com
# Drives the real app against a real ssh server: this Mac's own sshd, run as you, on a spare local port,
# with throwaway keys. Nothing in ~/.ssh is read or changed, and the server stops when the script does.
# Usage: scripts/sftp-check.sh [folder for screenshots]
set -euo pipefail
cd "$(dirname "$0")/.."
SHOTS="${1:-}"
T="$(cd "$(mktemp -d)" && pwd -P)"; SUITE="strata.sftpcheck.$$"; export STRATA_KEYCHAIN="$SUITE"; PORT=$((20000 + RANDOM % 20000)); PID=
trap '[ -n "$PID" ] && kill "$PID" 2>/dev/null; command rm -rf "$T"; defaults delete "$SUITE" >/dev/null 2>&1 || true; while security delete-generic-password -s "$SUITE" >/dev/null 2>&1; do :; done' EXIT
A="$T/Here"; F="$T/Server"; mkdir -p "$A/Site/img" "$F/www/logs" "$T/k"; chmod 700 "$T/k"
printf hello > "$A/Site/index.html"; head -c 3000000 /dev/urandom > "$A/Site/img/hero.png"; printf mine > "$A/notes.txt"
printf theirs > "$F/www/notes.txt"; printf 'log line' > "$F/www/logs/today.log"; printf x > "$F/www/Résumé.txt"; ln -s logs "$F/www/current"
ssh-keygen -q -t ed25519 -N '' -f "$T/k/host"; ssh-keygen -q -t ed25519 -N '' -f "$T/k/me"; cp "$T/k/me.pub" "$T/k/allowed"
cat > "$T/k/sshd" <<C
Port $PORT
ListenAddress 127.0.0.1
HostKey $T/k/host
AuthorizedKeysFile $T/k/allowed
PidFile none
UsePAM no
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
Subsystem sftp /usr/libexec/sftp-server
C
cat > "$T/k/config" <<C
Host testbox
  HostName 127.0.0.1
  Port $PORT
  IdentityFile $T/k/me
  IdentitiesOnly yes
  IdentityAgent none
  UserKnownHostsFile $T/k/known
  StrictHostKeyChecking accept-new
Host keyed
  HostName 127.0.0.1
  Port $PORT
  IdentityAgent none
  UserKnownHostsFile $T/k/known
  StrictHostKeyChecking accept-new
Host nobody
  HostName 127.0.0.1
  Port $PORT
  User $(id -un)
  IdentityFile $T/k/none
  IdentitiesOnly yes
  IdentityAgent none
  UserKnownHostsFile $T/k/known
  StrictHostKeyChecking accept-new
C
/usr/sbin/sshd -D -e -f "$T/k/sshd" 2> "$T/k/log" & PID=$!
sleep 1; kill -0 "$PID" || { cat "$T/k/log"; exit 1; }
W="/sftp:/testbox$F/www"; S="$T/script"; shot() { [ -n "$SHOTS" ] && echo "shot $SHOTS/$1.png" || true; }
{
echo "size 1360x840"; echo "go $A"; echo "server $W"; echo "other $W"; echo "wait 0.5"; echo "pane 1"; echo "loaded"
echo "shown current,logs,notes.txt,Résumé.txt"; shot 20-sftp
echo "# only what makes sense on a server is offered"
echo "select notes.txt"; for c in edit compress quickLook terminal asMap ask link; do echo "off $c"; done
echo "# upload, then download, with the same keys as anywhere else"
echo "pane 0"; echo "select Site"; echo "key F5"; echo "idle"; echo "exists $F/www/Site/img/hero.png"
echo "pane 1"; echo "loaded"; echo "select logs"; echo "key F5"; echo "idle"; echo "exists $A/logs/today.log"; echo "key cmd+z"; echo "wait 1"; echo "missing $A/logs"; echo "exists $F/www/logs/today.log"
echo "# a name that is taken"
echo "pane 0"; echo "select notes.txt"; echo "key F5"; echo "wait 1.5"; shot 21-conflict; echo "press Replace"; echo "idle"; echo "holds mine $F/www/notes.txt"
echo "# drag inside the server moves, drag from here copies"
echo "pane 1"; echo "loaded"; echo "drop notes.txt > logs"; echo "idle"; echo "exists $F/www/logs/notes.txt"; echo "missing $F/www/notes.txt"; echo "key cmd+z"; echo "wait 1.5"; echo "exists $F/www/notes.txt"
echo "drop $A/notes.txt > logs"; echo "idle"; echo "exists $F/www/logs/notes.txt"; echo "exists $A/notes.txt"
echo "# new folder, rename, accents, delete"
echo "key F7"; echo "wait 1.5"; echo "exists $F/www/New Folder"; echo "type Plans"; echo "key return"; echo "wait 1.5"; echo "exists $F/www/Plans"
echo "select Résumé.txt"; echo "key F5"; echo "idle"; echo "exists $A/Résumé.txt"
echo "select Site"; echo "cmd trash"; echo "wait 1"; shot 22-delete; echo "press Delete"; echo "wait 2"; echo "missing $F/www/Site"; echo "exists $A/Site/index.html"
echo "# through a link, and up to the top"
echo "select current"; echo "key cmd+o"; echo "loaded"; echo "shown notes.txt,today.log"; echo "key delete"; echo "loaded"; echo "at $W"
echo "# cut and paste brings a file here and takes it from there"
echo "select Résumé.txt"; echo "key cmd+x"; echo "pane 0"; echo "key cmd+v"; echo "wait 1.5"; echo "press Keep Both"; echo "idle"; echo "missing $F/www/Résumé.txt"; echo "exists $A/Résumé 2.txt"
echo "# no password prompt, no hang, just the reason"
echo "go /sftp:/testbox$F/nothing"; echo "fails"; echo "go $A"; echo "wait 0.5"
echo "# a chosen key, with the passphrase from the Keychain"
echo "serverkey keyed $T/k/locked"; echo "go /sftp:/keyed$F/www"; echo "loaded"; echo "go $A"; echo "wait 0.5"
echo "# saved searches"
echo "query hero"; echo "scope Subfolders"; echo "wait 1.2"; echo "shown hero.png"; echo "keepsearch Heroes"; echo "query "; echo "go $T"; echo "wait 0.8"; echo "runsearch Heroes"; echo "wait 1.5"; echo "at $A"; echo "shown hero.png"; shot 23-saved
echo "query "; echo "cmd connect"; echo "wait 1"; shot 24-connect; echo "closeui"
} > "$S"
swift build 2>&1 | grep -E "error:" && exit 1
# The dialogs ssh opens through Strata: an unknown server, then a key with a passphrase.
ssh-keygen -q -t ed25519 -N 'open sesame' -f "$T/k/locked"; cat "$T/k/locked.pub" >> "$T/k/allowed"
ask() { echo 'ls' | STRATA_ASKPASS=keyed STRATA_ASKPASS_NOTES="$T/notes$RANDOM" STRATA_ASKPASS_ANSWER="$1" SSH_ASKPASS="$PWD/.build/debug/Strata" SSH_ASKPASS_REQUIRE=force \
  sftp -F /dev/null -o IdentitiesOnly=yes -o IdentityAgent=none -o UserKnownHostsFile="$T/k/known2" -o StrictHostKeyChecking=ask -o NumberOfPasswordPrompts=2 -i "$T/k/locked" -P "$PORT" 127.0.0.1 > "$T/ask" 2>&1; }
ask "" && { echo "FAIL cancelling still connected"; exit 1; }
[ ! -s "$T/k/known2" ] || { echo "FAIL cancelling remembered the server"; exit 1; }
ask "open sesame" || { echo "FAIL dialogs"; cat "$T/ask"; exit 1; }
grep -q "connected to keyed before" "$T/ask" && grep -q "Sign in to keyed" "$T/ask" && echo "ok   ssh dialogs" || { cat "$T/ask"; exit 1; }
# Remembered: the second time nothing is asked. After the passphrase changes, the old one is tried once and then asked for.
ask "" || { echo "FAIL the passphrase was not remembered"; cat "$T/ask"; exit 1; }
grep -q "dialog:" "$T/ask" && { echo "FAIL asked again"; exit 1; }
ssh-keygen -q -p -P 'open sesame' -N 'new words' -f "$T/k/locked" > /dev/null
ask "new words" || { echo "FAIL a wrong remembered passphrase was not replaced"; cat "$T/ask"; exit 1; }
ask "" && echo "ok   passphrase remembered, and replaced when wrong" || { echo "FAIL the new passphrase was not remembered"; exit 1; }
STRATA_SSH_CONFIG="$T/k/config" STRATA_DEFAULTS="$SUITE" STRATA_SCRIPT="$S" .build/debug/Strata
