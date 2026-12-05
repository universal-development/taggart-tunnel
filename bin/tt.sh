#!/usr/bin/env bash
set -euo pipefail

# --- helpers ---------------------------------------------------------------
err()  { printf '❌ %s\n' "$*" >&2; }
warn() { printf '⚠️  %s\n' "$*" >&2; }
info() { printf '➜ %s\n' "$*"; }
die()  { err "$*"; exit 1; }
valid_port() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }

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
  case "$(declare -p FORWARDS)" in
    declare\ -a*) ;;
    *) die "FORWARDS must be a Bash array, e.g. FORWARDS=(\"4000:10.0.0.5:3389\" \"2222:10.0.0.5:22\")" ;;
  esac
  FORWARD_SPECS+=("${FORWARDS[@]}")
fi

# Legacy single forward
if [[ -n "${LOCAL_PORT:-}${REMOTE_HOST:-}${REMOTE_PORT:-}" ]]; then
  : "${LOCAL_PORT:?Missing LOCAL_PORT}"
  : "${REMOTE_HOST:?Missing REMOTE_HOST}"
  : "${REMOTE_PORT:?Missing REMOTE_PORT}"
  FORWARD_SPECS+=("${LOCAL_PORT}:${REMOTE_HOST}:${REMOTE_PORT}")
fi
(( ${#FORWARD_SPECS[@]} > 0 )) || die "No forwards: set the FORWARDS array or LOCAL_PORT, REMOTE_HOST and REMOTE_PORT"

# Validate HOST_CHAIN as non-empty Bash array
if ! declare -p HOST_CHAIN >/dev/null 2>&1; then
  die "Missing HOST_CHAIN array"
fi
case "$(declare -p HOST_CHAIN)" in
  declare\ -a*) ;;
  *) die "HOST_CHAIN must be a Bash array, e.g. HOST_CHAIN=(user@host:22|~/.ssh/key)" ;;
esac
(( ${#HOST_CHAIN[@]} > 0 )) || die "HOST_CHAIN is empty"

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

L_SPECS=()
FORWARD_DESCRIPTIONS=()
declare -A SEEN_LOCAL_PORTS=()
for i in "${!FORWARD_SPECS[@]}"; do
  spec="${FORWARD_SPECS[$i]}"
  [[ "$spec" == *:*:* ]] || die "Invalid forward [$i] '$spec': expected LOCAL_PORT:REMOTE_HOST:REMOTE_PORT"
  lport="${spec%%:*}"
  rest="${spec#*:}"
  rport="${rest##*:}"
  rhost="${rest%:*}"
  valid_port "$lport" || die "Invalid local port in forward [$i] '$spec': $lport"
  valid_port "$rport" || die "Invalid remote port in forward [$i] '$spec': $rport"
  [[ -n "$rhost" && "$rhost" != *[[:space:]]* ]] || die "Invalid remote host in forward [$i] '$spec': '$rhost'"
  lport=$((10#$lport))
  rport=$((10#$rport))
  [[ -z "${SEEN_LOCAL_PORTS[$lport]:-}" ]] || die "Duplicate local port $lport in forward [$i] '$spec'"
  SEEN_LOCAL_PORTS[$lport]=1

  L_SPECS+=("$(build_L_arg "$LISTEN_ADDR" "$lport" "$rhost" "$rport")")
  FORWARD_DESCRIPTIONS+=("${LISTEN_ADDR}:${lport} → ${rhost}:${rport}")
done

# Friendly warnings for wide binds
case "$LISTEN_ADDR" in
  0.0.0.0|::|*\*) warn "Binding to $LISTEN_ADDR exposes the port on all interfaces. Ensure your firewall is configured.";;
esac

# --- temp ssh config -------------------------------------------------------
TMP_SSH_CONFIG=$(mktemp)
trap 'rm -f "$TMP_SSH_CONFIG"' EXIT

# Global defaults to improve tunnel reliability and avoid hostkey prompts
{
  echo "Host *"
  echo "  ExitOnForwardFailure yes"
  echo "  ServerAliveInterval 60"
  echo "  ServerAliveCountMax 3"
} >> "$TMP_SSH_CONFIG"

ALIASES=()
HOP_DESCRIPTIONS=()

# Build SSH config entries for each hop alias
for i in "${!HOST_CHAIN[@]}"; do
  entry="${HOST_CHAIN[$i]}"
  [[ -n "$entry" ]] || die "Empty HOST_CHAIN entry at index $i"

  IFS='|' read -r userhostport key <<< "$entry"
  IFS='@' read -r user hostport <<< "$userhostport"
  [[ -n "${user:-}" && -n "${hostport:-}" ]] || die "Invalid HOST_CHAIN[$i]: expected user@host[:port][|key]"
  IFS=':' read -r host port <<< "$hostport"
  port="${port:-22}"
  [[ "$port" =~ ^[0-9]+$ ]] || die "Invalid port for HOST_CHAIN[$i]: $port"

  alias="hop${i}"
  ALIASES+=("$alias")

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

  desc="$alias = ${user}@${host}:${port}"
  [[ -n "${key:-}" ]] && desc+=" (key: $key)"
  HOP_DESCRIPTIONS+=("$desc")
done

# Determine final host and optional jump chain for -J
NUM_HOPS=${#ALIASES[@]}
FINAL_ALIAS="${ALIASES[$((NUM_HOPS-1))]}"
JUMP_CHAIN=""
if (( NUM_HOPS > 1 )); then
  mapfile -t _jump_aliases < <(printf '%s\n' "${ALIASES[@]:0:$((NUM_HOPS-1))}")
  JUMP_CHAIN=$(IFS=, ; printf '%s' "${_jump_aliases[*]}")
fi

SSH_ARGS=(-F "$TMP_SSH_CONFIG")
if [[ -n "$JUMP_CHAIN" ]]; then
  SSH_ARGS+=(-J "$JUMP_CHAIN")
fi
SSH_ARGS+=(-o ExitOnForwardFailure=yes -N)
for l_spec in "${L_SPECS[@]}"; do
  SSH_ARGS+=(-L "$l_spec")
done
SSH_ARGS+=("$FINAL_ALIAS")

# --- logging ---------------------------------------------------------------
info "Forwards (${#FORWARD_DESCRIPTIONS[@]}):"
for j in "${!FORWARD_DESCRIPTIONS[@]}"; do
  printf '   [%d] %s\n' "$j" "${FORWARD_DESCRIPTIONS[$j]}"
done
info "Hops (${NUM_HOPS}):"
for j in "${!HOP_DESCRIPTIONS[@]}"; do
  printf '   [%d] %s\n' "$j" "${HOP_DESCRIPTIONS[$j]}"
done
echo
echo "SSH command:"
printf '  ssh'
printf ' %q' "${SSH_ARGS[@]}"
echo
echo

# --- execute ---------------------------------------------------------------
ssh "${SSH_ARGS[@]}"

