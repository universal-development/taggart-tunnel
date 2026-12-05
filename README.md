# 🧭 TaggartTunnel

**TaggartTunnel** is a lightweight, secure, and configurable SSH port forwarding tool designed to traverse multiple
SSH jump hosts and securely access internal, non-public services (such as RDP, databases, or web apps).

---

## 🚀 Features

- 🔐 **Secure multi-hop SSH tunneling**
- 🔀 **Multiple port forwards** in one tunnel (for example SSH and RDP)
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

- All forwards use one SSH connection through the same `HOST_CHAIN`.
- Each local port must be unique. If one local port is not available, the tunnel does not start.
- `LISTEN_ADDR` (default `127.0.0.1`) applies to all forwards.
- Put an IPv6 remote host in brackets, e.g. `"4000:[fd00::5]:3389"`.
- Put quotes around each `HOST_CHAIN` entry. Without quotes, Bash reads `|` as a pipe.
- The old keys `LOCAL_PORT`, `REMOTE_HOST` and `REMOTE_PORT` still work. The script adds them as one more forward.

---

## 📦 Dependencies

- Runtime: `bash` (POSIX shell), `ssh` client, `mktemp` (coreutils), and access to your SSH keys.
- Optional (development): `task` (https://taskfile.dev), `shellcheck` (lint), `shfmt` (format). These improve contributor workflow but are not required to run the tunnel.

Install Task if you plan to use the provided `Taskfile.yml` tasks: see https://taskfile.dev/#/installation.

---

## 📝 License

This project is licensed under the MIT License. See the `LICENSE` file for details.
