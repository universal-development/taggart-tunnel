# 🧭 TaggartTunnel

**TaggartTunnel** is a lightweight, secure, and configurable SSH port forwarding tool designed to traverse multiple
SSH jump hosts and securely access internal, non-public services (such as RDP, databases, or web apps).

---

## 🚀 Features

- 🔐 **Secure multi-hop SSH tunneling**
- 🔀 **Multiple port forwards** in one tunnel (for example SSH and RDP)
- 🖥️ **Tunnel dashboard** (`tt-ui`): run, watch and restart many configs in one tmux session
- 🔧 **Per-host configuration**: user, port, and identity file
- 🧱 **Supports non-SSH services** (RDP, HTTP, DBs)
- ⚡ **Fully self-contained Bash script** (no extra tools required)
- 🪵 **Debug-friendly logging** to show tunnel structure and command

---

## ⚡ Quick Start

1) Copy and edit the example config:
   - `cp example-tt-chain.conf tt-chain.conf`
   - Set your `FORWARDS` and your `HOST_CHAIN`.

2) Run the tunnel:
   - With Task: `task run CONFIG=./tt-chain.conf`
   - Direct script: `bin/tt.sh ./tt-chain.conf`

3) Connect to your local ports (e.g., RDP to `localhost:4000`, `ssh -p 2222 user@localhost`). Press Ctrl+C to stop.

The script prints the hop chain and final SSH command for visibility.

---

## 📁 Configuration Format

You define the port forwarding route using a `.conf` file:

```bash
# project1.conf

# Format: LOCAL_PORT:REMOTE_HOST:REMOTE_PORT
FORWARDS=(
  "4000:192.168.10.10:3389" # RDP
  "2222:192.168.10.10:22"   # SSH
)

# Format: user@host[:port][|optional_key_path]
HOST_CHAIN=(
  "ubuntu@jump1.example.com:22|~/.ssh/jump1.pem"
  "ubuntu@jump2.internal:22|~/.ssh/jump2.pem"
)

```

### Many tunnels in one config (`TUNNELS`)

`TUNNELS` puts several tunnels with different last hops into one file. `tt` opens one shared
SSH connection per host (OpenSSH ControlMaster), one host after the other, so a password is asked
at most once per host. All tunnels to that host use this connection. Ctrl+C closes all of them.
`HOST_CHAIN` is the first hops of every entry. Needs bash 5.1 or newer.

```bash
HOST_CHAIN=(
  "jumpbox@gateway.example.com:22022|~/.ssh/gateway.pem"
)
# "NAME  LOCAL:HOST:PORT[,LOCAL:HOST:PORT...]  [HOP...]" (hops come after HOST_CHAIN)
TUNNELS=(
  "web   8080:10.0.0.9:80"                                        # forward from the gateway
  "desk  4000:127.0.0.1:3389,2222:127.0.0.1:22  user@10.0.0.5:22|~/.ssh/desk.pem"
)
```

- All forwards use one SSH connection through the same `HOST_CHAIN`.
- Each local port must be unique. If one local port is not available, the tunnel does not start.
- `LISTEN_ADDR` (default `127.0.0.1`) applies to all forwards.
- Put an IPv6 remote host in brackets, e.g. `"4000:[fd00::5]:3389"`.
- Put quotes around each `HOST_CHAIN` entry. Without quotes, Bash reads `|` as a pipe.
- The old keys `LOCAL_PORT`, `REMOTE_HOST` and `REMOTE_PORT` still work. The script adds them as one more forward.

---

## 🖥️ Run Many Tunnels (`tt-ui`)

`bin/tt-ui` runs each config of a directory as a window of one tmux session (`tunnels`).

```bash
bin/tt-ui -d ./configs up 'xr*'      # start all xr*.conf tunnels
bin/tt-ui -d ./configs status        # state of each config
bin/tt-ui -d ./configs               # dashboard (same as: task ui DIR=./configs)
bin/tt-ui -d ./configs restart xr1   # stop and start
bin/tt-ui -d ./configs stop 'xr*'    # stop a group
```

Dashboard keys: `enter` start, `ctrl-x` stop, `ctrl-r` restart, `ctrl-o` open the tunnel window,
`ctrl-l` refresh, `tab` mark, `alt-a` mark all, `esc` quit. Type a filter (for example `xr`) and press
`alt-a` to act on a group. The preview shows the forwards, the last output lines and the config.

| State | Meaning |
|---|---|
| `up` | the window runs and all local ports listen |
| `wait` | the window runs, not all local ports listen yet |
| `dead` | the tunnel exited; its window stays open and shows the error |
| `ext` | a local port listens, but not from `tt-ui` |
| `-` | stopped |

- A config can set `DYNAMIC_COMMAND`. Then `tt-ui` runs that command instead of `tt.sh`.
- `TT_SESSION` changes the session name. `TT_TMUX_SOCKET` runs the tunnels on a separate tmux server.
- `task test` runs the `tt-ui` checks on a private tmux server with a local `sshd`.

---

## 📦 Dependencies

- Runtime: `bash` (POSIX shell), `ssh` client, `mktemp` (coreutils), and access to your SSH keys.
- Dashboard (`tt-ui`): `tmux`, and `fzf` for the dashboard view. `ss` (Linux) or `lsof` (macOS) for the port state.
- Optional (development): `task` (https://taskfile.dev), `shellcheck` (lint), `shfmt` (format). These improve contributor workflow but are not required to run the tunnel.

Install Task if you plan to use the provided `Taskfile.yml` tasks: see https://taskfile.dev/#/installation.

---

## 📝 License

This project is licensed under the MIT License. See the `LICENSE` file for details.
