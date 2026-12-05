#!/usr/bin/env bash
# shellcheck disable=SC2329

# tt-ui checks on a private tmux server (-S socket): part A with a stub tt, part B with a local sshd and tt.sh.
set -uo pipefail
UI="$(cd "$(dirname "$0")/.." && pwd)/bin/tt-ui"
T="$(mktemp -d)"
export TT_TMUX_SOCKET="$T/tmux.sock"
unset TMUX TMUX_PANE
TM=(tmux -S "$TT_TMUX_SOCKET")
trap '"${TM[@]}" kill-server 2>/dev/null; kill $(jobs -p) 2>/dev/null; wait 2>/dev/null; rm -rf "$T"' EXIT
fails=0

# --- helpers ---------------------------------------------------------------
check() {
  local name="$1"
  shift
  if "$@"; then
    echo "PASS $name"
    return 0
  fi
  echo "FAIL $name"
  fails=$((fails + 1))
}
wait_until() { for _ in $(seq 50); do "$@" && return 0; sleep 0.2; done; return 1; }
port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }
ports_closed() { local p; for p in "$@"; do ! port_open "$p" || return 1; done; }
state_is() { [[ "$("$UI" -d "$D" status | awk -v n="$1" '$2 == n { print $1 }')" == "$2" ]]; }
states_are() { local want="$1" n; shift; for n in "$@"; do state_is "$n" "$want" || return 1; done; }
preview_has() { [[ "$("$UI" -d "$D" _preview "$1")" == *"$2"* ]]; }
up_says() { [[ "$("$UI" -d "$D" up "$1")" == *"$2"* ]]; }
stop_fails() { ! "$UI" -d "$D" stop "$1" 2>/dev/null; }
window_count() { [[ "$("${TM[@]}" list-windows -t =tunnels -F '#{window_name}' | grep -c "$1")" == "$2" ]]; }
screen_has() { [[ "$("${TM[@]}" capture-pane -p -t =tunnels:=dashboard 2>/dev/null)" == *"$1"* ]]; }
keys() { "${TM[@]}" send-keys -t =tunnels:=dashboard "$@"; }
http_is() { [[ "$(curl -s --max-time 5 "http://127.0.0.1:$1/")" == "$2" ]]; }
no_ssh_for() { ! pgrep -f "[s]sh -F .* -L 127.0.0.1:$1" >/dev/null; }
listen_on() { python3 -c "import socket,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('127.0.0.1', $1)); s.listen(); time.sleep(60)" & }

echo "################ Part A: stub tt"
D="$T/confs"
mkdir -p "$D"
cat > "$T/stub-tt" <<'EOF'
#!/usr/bin/env bash
FORWARDS=() LOCAL_PORT="" FAIL=""
source "$1"
echo "stub tt $1"
if [[ "$FAIL" == 1 ]]; then echo "simulated failure"; exit 255; fi
ports=("${FORWARDS[@]%%:*}")
if [[ -n "$LOCAL_PORT" ]]; then ports+=("$LOCAL_PORT"); fi
exec python3 -c 'import socket, sys, time
socks = []
for p in sys.argv[1:]:
    s = socket.socket(); s.bind(("127.0.0.1", int(p))); s.listen(); socks.append(s)
time.sleep(3600)' "${ports[@]}"
EOF
chmod +x "$T/stub-tt"
export TT_BIN="$T/stub-tt"
P=$((30000 + RANDOM % 20000))
printf 'FORWARDS=("%s:127.0.0.1:3389" "%s:127.0.0.1:22")\n' "$P" "$((P + 1))" > "$D/fx-a.conf"
printf 'LOCAL_PORT=%s\nREMOTE_HOST=10.0.0.1\nREMOTE_PORT=22\n' "$((P + 2))" > "$D/fx-b.conf"
printf 'LOCAL_PORT=%s\nREMOTE_HOST=10.0.0.1\nREMOTE_PORT=22\nFAIL=1\n' "$((P + 3))" > "$D/fx-bad.conf"
printf 'LOCAL_PORT=%s\nREMOTE_HOST=10.0.0.1\nREMOTE_PORT=22\n' "$((P + 4))" > "$D/fx-ext.conf"
cat > "$D/fx-dyn.conf" <<EOF
FORWARDS=("$((P + 5)):127.0.0.1:1")
DYNAMIC_COMMAND="python3 -c 'import socket,time; s=socket.socket(); s.bind((\"127.0.0.1\", $((P + 5)))); s.listen(); time.sleep(3600)'"
EOF

"$UI" -d "$D" up 'fx-*'
wait_until states_are up fx-a fx-b fx-dyn
wait_until state_is fx-bad dead
"$UI" -d "$D" status
check "A1 up glob: fx-a up (2 forwards)" state_is fx-a up
check "A2 legacy LOCAL_PORT config up" state_is fx-b up
check "A3 DYNAMIC_COMMAND config up" state_is fx-dyn up
check "A4 failed tunnel is dead, window kept" state_is fx-bad dead
check "A5 preview shows error of dead tunnel" preview_has fx-bad "simulated failure"
check "A6 second up says already running" up_says fx-a "Already running"
check "A7 one window per tunnel in session tunnels" window_count '^tt-fx-' 5
"$UI" -d "$D" stop fx-ext >/dev/null 2>&1
wait_until ports_closed $((P + 4))
listen_on $((P + 4))
wait_until port_open $((P + 4))
check "A8 port open outside tt-ui shows ext" state_is fx-ext ext
"$UI" -d "$D" restart fx-a >/dev/null
wait_until state_is fx-a up
check "A9 restart keeps tunnel up" state_is fx-a up
"$UI" -d "$D" restart fx-bad >/dev/null
wait_until state_is fx-bad dead
check "A10 restart of dead tunnel replaces the window" window_count '^tt-fx-bad$' 1
"$UI" -d "$D" stop 'fx-*' >/dev/null 2>&1
wait_until ports_closed "$P"
check "A11 stop glob: fx-a stopped" state_is fx-a -
check "A12 stop glob: ports closed" ports_closed "$P" $((P + 1)) $((P + 2))
check "A13 stop of stopped tunnel fails" stop_fails fx-a

echo "---- dashboard keys (fzf in private tmux, keys sent with send-keys)"
"$UI" -d "$D" ui >/dev/null 2>&1
wait_until screen_has "tunnels>"
check "A14 ui creates dashboard window" screen_has "fx-a"
keys 'fx-a' Enter
wait_until state_is fx-a up
check "A15 enter starts selected tunnel" state_is fx-a up
keys C-x
wait_until state_is fx-a -
check "A16 ctrl-x stops tunnel" state_is fx-a -
keys C-u 'fx-'
sleep 0.5
keys M-a
sleep 0.3
keys Enter
wait_until states_are up fx-a fx-b fx-dyn
check "A17 alt-a + enter starts the filtered group" states_are up fx-a fx-b fx-dyn
keys C-l
sleep 1
echo "---- dashboard screen:"
"${TM[@]}" capture-pane -p -t =tunnels:=dashboard | sed 's/[[:space:]]*$//' | grep -v '^$' | head -12
"$UI" -d "$D" stop 'fx-*' >/dev/null 2>&1
"${TM[@]}" kill-window -t =tunnels:=dashboard 2>/dev/null
unset TT_BIN

echo "################ Part B: real sshd + tt.sh, 2 hops, 2 forwards"
W="$T/e2e"
D="$W/confs"
mkdir -p "$W/b1" "$W/b2" "$D"
echo backend-one > "$W/b1/index.html"
echo backend-two > "$W/b2/index.html"
ssh-keygen -q -t ed25519 -N '' -f "$W/host_key"
ssh-keygen -q -t ed25519 -N '' -f "$W/id"
cp "$W/id.pub" "$W/authorized_keys"
chmod 600 "$W/authorized_keys" "$W/id"
S=$((P + 10)) B1=$((P + 11)) B2=$((P + 12)) L1=$((P + 13)) L2=$((P + 14))
cat > "$W/sshd_config" <<CFG
Port $S
ListenAddress 127.0.0.1
HostKey $W/host_key
PidFile $W/sshd.pid
AuthorizedKeysFile $W/authorized_keys
UsePAM no
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowTcpForwarding yes
CFG
/usr/sbin/sshd -D -e -f "$W/sshd_config" 2>"$W/sshd.log" &
python3 -m http.server -b 127.0.0.1 -d "$W/b1" "$B1" >/dev/null 2>&1 &
python3 -m http.server -b 127.0.0.1 -d "$W/b2" "$B2" >/dev/null 2>&1 &
if ! wait_until port_open "$S" || ! wait_until port_open "$B1" || ! wait_until port_open "$B2"; then
  echo "setup failed"
  cat "$W/sshd.log"
  exit 1
fi
cat > "$D/e2e.conf" <<CFG
FORWARDS=(
  "$L1:127.0.0.1:$B1" # one
  "$L2:127.0.0.1:$B2" # two
)
HOST_CHAIN=(
  "$USER@127.0.0.1:$S|$W/id"
  "$USER@127.0.0.1:$S|$W/id"
)
CFG
"$UI" -d "$D" up e2e
wait_until state_is e2e up
"$UI" -d "$D" status
check "B1 real tunnel up" state_is e2e up
check "B2 forward 1 answers" http_is "$L1" backend-one
check "B3 forward 2 answers" http_is "$L2" backend-two
check "B4 preview shows tt output" preview_has e2e "Forwards (2)"
"$UI" -d "$D" stop e2e
wait_until ports_closed "$L1" "$L2"
wait_until no_ssh_for "$L1"
check "B5 stop closes ports" ports_closed "$L1" "$L2"
check "B6 no orphan ssh after stop" no_ssh_for "$L1"
listen_on "$L2"
wait_until port_open "$L2"
"$UI" -d "$D" up e2e >/dev/null
wait_until state_is e2e dead
check "B7 port in use: tunnel dead" state_is e2e dead
check "B8 preview shows bind error" preview_has e2e "Address already in use"
"$UI" -d "$D" stop e2e >/dev/null 2>&1

echo "################ Part C: TUNNELS, one login per host for many tunnels"
logins() { grep -c 'Accepted publickey' "$W/sshd.log"; }
logins_grew_by() { [[ $(($(logins) - before)) == "$1" ]]; }
no_tt_ssh() { ! pgrep -f "[s]sh -F .*ControlMaster=yes.*$S" >/dev/null && ! pgrep -f "[s]sh -F .*-O forward.*$C1" >/dev/null; }
C1=$((P + 21)) C2=$((P + 22)) C3=$((P + 23)) C4=$((P + 24))
cat > "$D/multi.conf" <<CFG
HOST_CHAIN=("$USER@127.0.0.1:$S|$W/id")
TUNNELS=(
  "g1 $C1:127.0.0.1:$B1"
  "g2 $C2:127.0.0.1:$B2"
  "t1 $C3:127.0.0.1:$B1  $USER@localhost:$S|$W/id"
  "t2 $C4:127.0.0.1:$B2  $USER@localhost:$S|$W/id"
)
CFG
before=$(logins)
"$UI" -d "$D" up multi
wait_until state_is multi up
"$UI" -d "$D" status
check "C1 TUNNELS config up in tt-ui" state_is multi up
check "C2 gateway forward 1 answers" http_is "$C1" backend-one
check "C3 gateway forward 2 answers" http_is "$C2" backend-two
check "C4 second-host forward 1 answers" http_is "$C3" backend-one
check "C5 second-host forward 2 answers" http_is "$C4" backend-two
check "C6 one login per host (2 hosts, 4 tunnels)" logins_grew_by 2
"$UI" -d "$D" stop multi
wait_until ports_closed "$C1" "$C2" "$C3" "$C4"
wait_until no_tt_ssh
check "C7 stop closes all ports" ports_closed "$C1" "$C2" "$C3" "$C4"
check "C8 stop leaves no ssh" no_tt_ssh

echo "################ result: $fails failed"
exit "$fails"
