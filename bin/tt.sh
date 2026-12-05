#!/usr/bin/env bash
set -euo pipefail

# --- helpers ---------------------------------------------------------------
err()  { printf '❌ %s\n' "$*" >&2; }
warn() { printf '⚠️  %s\n' "$*" >&2; }
info() { printf '➜ %s\n' "$*"; }
die()  { err "$*"; exit 1; }
valid_port() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }
is_array() { [[ "$(declare -p "$1" 2>/dev/null)" == "declare -a"* ]]; }
prefix_lines() { local line; while IFS= read -r line; do printf '[%s] %s\n' "$1" "$line"; done; }

# --- input/config ----------------------------------------------------------
CONFIG_FILE="${1:-./tt-chain.conf}"
[[ -f "$CONFIG_FILE" ]] || die "Config file not found: $CONFIG_FILE"

# shellcheck disable=SC1090
source "$CONFIG_FILE"

# NEW: configurable listen/bind address (defaults to localhost)
LISTEN_ADDR="${LISTEN_ADDR:-127.0.0.1}"

# Forwards as LOCAL_PORT:REMOTE_HOST:REMOTE_PORT entries
FORWARD_SPECS=()
if declare -p FORWARDS >/dev/null 2>&1; then
  is_array FORWARDS || die "FORWARDS must be a Bash array, e.g. FORWARDS=(\"4000:10.0.0.5:3389\" \"2222:10.0.0.5:22\")"
  FORWARD_SPECS+=("${FORWARDS[@]}")
fi

# Legacy single forward
if [[ -n "${LOCAL_PORT:-}${REMOTE_HOST:-}${REMOTE_PORT:-}" ]]; then
  : "${LOCAL_PORT:?Missing LOCAL_PORT}"
  : "${REMOTE_HOST:?Missing REMOTE_HOST}"
  : "${REMOTE_PORT:?Missing REMOTE_PORT}"
  FORWARD_SPECS+=("${LOCAL_PORT}:${REMOTE_HOST}:${REMOTE_PORT}")
fi

# Several tunnels in one config: "NAME FORWARD[,FORWARD...] [HOP...]", hops come after HOST_CHAIN
TUNNEL_SPECS=()
if declare -p TUNNELS >/dev/null 2>&1; then
  is_array TUNNELS || die "TUNNELS must be a Bash array, e.g. TUNNELS=(\"web 8080:127.0.0.1:80 user@10.0.0.5:22|~/.ssh/key\")"
  TUNNEL_SPECS+=("${TUNNELS[@]}")
fi
(( ${#FORWARD_SPECS[@]} + ${#TUNNEL_SPECS[@]} > 0 )) ||
  die "No forwards: set FORWARDS, TUNNELS, or LOCAL_PORT, REMOTE_HOST and REMOTE_PORT"

# HOST_CHAIN: hops of the tunnel, or the first hops of every TUNNELS entry
CHAIN_PREFIX=()
if declare -p HOST_CHAIN >/dev/null 2>&1; then
  is_array HOST_CHAIN || die "HOST_CHAIN must be a Bash array, e.g. HOST_CHAIN=(user@host:22|~/.ssh/key)"
  CHAIN_PREFIX+=("${HOST_CHAIN[@]}")
fi
if (( ${#TUNNEL_SPECS[@]} == 0 )); then
  declare -p HOST_CHAIN >/dev/null 2>&1 || die "Missing HOST_CHAIN array"
  (( ${#CHAIN_PREFIX[@]} > 0 )) || die "HOST_CHAIN is empty"
fi

command -v ssh >/dev/null 2>&1 || die "ssh not found in PATH"

# --- derive -L argument safely (IPv4/IPv6) --------------------------------
# OpenSSH expects IPv6 literals in brackets: [bind_addr]:port:[host]:hostport.
build_L_arg() {
  local bind="$1" lport="$2" rhost="$3" rport="$4"
  if [[ "$bind" == *:* && "$bind" != \[*\] ]]; then
    bind="[$bind]"
  fi
  if [[ "$rhost" == *:* && "$rhost" != \[*\] ]]; then
    rhost="[$rhost]"
  fi
  printf '%s:%s:%s:%s' "$bind" "$lport" "$rhost" "$rport"
}

declare -A SEEN_LOCAL_PORTS=()
# Checks forward specs; sets CUR_L (-L values) and CUR_DESC (log lines).
parse_forwards() {
  local label="$1" i spec where lport rest rport rhost
  shift
  CUR_L=()
  CUR_DESC=()
  i=0
  for spec in "$@"; do
    where="${label:+$label/}$i"
    i=$((i + 1))
    [[ "$spec" == *:*:* ]] || die "Invalid forward [$where] '$spec': expected LOCAL_PORT:REMOTE_HOST:REMOTE_PORT"
    lport="${spec%%:*}"
    rest="${spec#*:}"
    rport="${rest##*:}"
    rhost="${rest%:*}"
    valid_port "$lport" || die "Invalid local port in forward [$where] '$spec': $lport"
    valid_port "$rport" || die "Invalid remote port in forward [$where] '$spec': $rport"
    [[ -n "$rhost" && "$rhost" != *[[:space:]]* ]] || die "Invalid remote host in forward [$where] '$spec': '$rhost'"
    lport=$((10#$lport))
    rport=$((10#$rport))
    [[ -z "${SEEN_LOCAL_PORTS[$lport]:-}" ]] || die "Duplicate local port $lport in forward [$where] '$spec'"
    SEEN_LOCAL_PORTS[$lport]=1
    CUR_L+=("$(build_L_arg "$LISTEN_ADDR" "$lport" "$rhost" "$rport")")
    CUR_DESC+=("${LISTEN_ADDR}:${lport} → ${rhost}:${rport}")
  done
}

# Friendly warnings for wide binds
case "$LISTEN_ADDR" in
  0.0.0.0|::|*\*) warn "Binding to $LISTEN_ADDR exposes the port on all interfaces. Ensure your firewall is configured.";;
esac

# --- temp ssh config -------------------------------------------------------
TMP_SSH_CONFIG=$(mktemp)
declare -A TUNNEL_PIDS=()
trap 'if (( ${#TUNNEL_PIDS[@]} > 0 )); then kill "${!TUNNEL_PIDS[@]}" 2>/dev/null || true; fi; rm -f "$TMP_SSH_CONFIG"' EXIT

# Global defaults to improve tunnel reliability and avoid hostkey prompts
{
  echo "Host *"
  echo "  ExitOnForwardFailure yes"
  echo "  ServerAliveInterval 60"
  echo "  ServerAliveCountMax 3"
} >> "$TMP_SSH_CONFIG"

declare -A HOP_ALIAS=()
HOP_DESCRIPTIONS=()
# Writes one Host block per distinct hop; sets HOP to its alias.
add_hop() {
  local entry="$1" userhostport key user hostport host port alias perm
  if [[ -n "${HOP_ALIAS[$entry]:-}" ]]; then
    HOP="${HOP_ALIAS[$entry]}"
    return 0
  fi
  [[ -n "$entry" ]] || die "Empty hop entry"

  IFS='|' read -r userhostport key <<< "$entry"
  IFS='@' read -r user hostport <<< "$userhostport"
  [[ -n "${user:-}" && -n "${hostport:-}" ]] || die "Invalid hop '$entry': expected user@host[:port][|key]"
  IFS=':' read -r host port <<< "$hostport"
  port="${port:-22}"
  [[ "$port" =~ ^[0-9]+$ ]] || die "Invalid port in hop '$entry': $port"

  alias="hop${#HOP_ALIAS[@]}"
  HOP_ALIAS[$entry]="$alias"

  # expand ~ in key path if provided
  if [[ -n "${key:-}" ]]; then
    [[ "$key" == ~* ]] && key="${key/#\~/$HOME}"
    if [[ ! -f "$key" ]]; then
      warn "Identity file not found for $alias: $key"
    else
      perm=$(stat -c '%a' "$key" 2>/dev/null || echo "")
      if [[ -n "$perm" && "$perm" != "600" && "$perm" != "400" ]]; then
        warn "Identity file permissions for $key are $perm (recommend 600)"
      fi
    fi
  fi

  {
    echo "Host $alias"
    echo "  HostName $host"
    echo "  User $user"
    echo "  Port $port"
    [[ -n "${key:-}" ]] && echo "  IdentityFile \"$key\""
    echo "  IdentitiesOnly yes"
    echo "  StrictHostKeyChecking no"
    echo "  UserKnownHostsFile /dev/null"
  } >> "$TMP_SSH_CONFIG"

  local desc="$alias = ${user}@${host}:${port}"
  [[ -n "${key:-}" ]] && desc+=" (key: $key)"
  HOP_DESCRIPTIONS+=("$desc")
  HOP="$alias"
}

# Sets SSH_ARGS for a hop chain and the -L values in CUR_L.
build_ssh_args() {
  local hop l jump=""
  local -a aliases=()
  for hop in "$@"; do
    add_hop "$hop"
    aliases+=("$HOP")
  done
  if (( ${#aliases[@]} > 1 )); then
    jump=$(IFS=, ; printf '%s' "${aliases[*]:0:${#aliases[@]}-1}")
  fi
  SSH_ARGS=(-F "$TMP_SSH_CONFIG")
  if [[ -n "$jump" ]]; then
    SSH_ARGS+=(-J "$jump")
  fi
  SSH_ARGS+=(-o ExitOnForwardFailure=yes -N)
  for l in "${CUR_L[@]}"; do
    SSH_ARGS+=(-L "$l")
  done
  SSH_ARGS+=("${aliases[-1]}")
}

print_hops() {
  local j
  info "Hops (${#HOP_DESCRIPTIONS[@]}):"
  for j in "${!HOP_DESCRIPTIONS[@]}"; do
    printf '   [%d] %s\n' "$j" "${HOP_DESCRIPTIONS[$j]}"
  done
}

# --- one tunnel ------------------------------------------------------------
if (( ${#TUNNEL_SPECS[@]} == 0 )); then
  parse_forwards "" "${FORWARD_SPECS[@]}"
  build_ssh_args "${CHAIN_PREFIX[@]}"

  info "Forwards (${#CUR_DESC[@]}):"
  for j in "${!CUR_DESC[@]}"; do
    printf '   [%d] %s\n' "$j" "${CUR_DESC[$j]}"
  done
  print_hops
  echo
  echo "SSH command:"
  printf '  ssh'
  printf ' %q' "${SSH_ARGS[@]}"
  echo
  echo

  ssh "${SSH_ARGS[@]}"
  exit $?
fi

# --- several tunnels (TUNNELS) ---------------------------------------------
(( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 1) )) || die "TUNNELS needs bash 5.1 or newer"

if (( ${#FORWARD_SPECS[@]} > 0 )); then
  TUNNEL_SPECS=("main $(IFS=, ; printf '%s' "${FORWARD_SPECS[*]}")" "${TUNNEL_SPECS[@]}")
fi

declare -A SEEN_NAMES=()
TUNNEL_NAMES=()
ALL_ARGS=()
ARGS_START=()
ARGS_LEN=()
for i in "${!TUNNEL_SPECS[@]}"; do
  read -r name fwds hops <<< "${TUNNEL_SPECS[$i]}"
  [[ -n "${name:-}" && -n "${fwds:-}" ]] || die "Invalid TUNNELS[$i]: expected \"NAME FORWARD[,FORWARD...] [HOP...]\""
  [[ -z "${SEEN_NAMES[$name]:-}" ]] || die "Duplicate tunnel name in TUNNELS: $name"
  SEEN_NAMES[$name]=1
  IFS=, read -r -a fwd_list <<< "$fwds"
  hop_list=()
  if [[ -n "${hops:-}" && "$hops" != "-" ]]; then
    read -r -a hop_list <<< "$hops"
  fi
  chain=("${CHAIN_PREFIX[@]}" "${hop_list[@]}")
  (( ${#chain[@]} > 0 )) || die "Tunnel $name has no hops: set HOST_CHAIN or add hops to its TUNNELS entry"

  parse_forwards "$name" "${fwd_list[@]}"
  build_ssh_args "${chain[@]}"
  ARGS_START+=("${#ALL_ARGS[@]}")
  ARGS_LEN+=("${#SSH_ARGS[@]}")
  ALL_ARGS+=("${SSH_ARGS[@]}")
  TUNNEL_NAMES+=("$name")

  info "Tunnel $name: $(printf '%s, ' "${CUR_DESC[@]}" | sed 's/, $//') via ${chain[*]%%|*}"
done
print_hops
echo

trap 'exit 130' INT TERM HUP
for i in "${!TUNNEL_NAMES[@]}"; do
  args=("${ALL_ARGS[@]:${ARGS_START[$i]}:${ARGS_LEN[$i]}}")
  printf '[%s] ssh' "${TUNNEL_NAMES[$i]}"
  printf ' %q' "${args[@]}"
  echo
  ssh "${args[@]}" > >(prefix_lines "${TUNNEL_NAMES[$i]}") 2>&1 &
  TUNNEL_PIDS[$!]="${TUNNEL_NAMES[$i]}"
done
echo
info "Started ${#TUNNEL_PIDS[@]} tunnels. Press Ctrl+C to stop all."

while (( ${#TUNNEL_PIDS[@]} > 0 )); do
  rc=0
  done_pid=""
  wait -n -p done_pid "${!TUNNEL_PIDS[@]}" || rc=$?
  [[ -n "$done_pid" ]] || break
  warn "Tunnel ${TUNNEL_PIDS[$done_pid]} exited (code $rc)"
  unset "TUNNEL_PIDS[$done_pid]"
done
exit 1
