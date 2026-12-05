# Repository Guidelines

## Project Structure & Module Organization
- `bin/tt.sh`: Main Bash script that builds a multi-hop SSH tunnel using a generated, temporary SSH config.
- `bin/tt-ui`: Runs many configs of a directory as windows of one tmux session, with an fzf dashboard.
- `test/tt-ui-test.sh`: `tt-ui` checks on a private tmux server (stub tt and a local `sshd`).
- `example-tt-chain.conf`: Sample config showing the `FORWARDS` array (`LOCAL_PORT:REMOTE_HOST:REMOTE_PORT` entries) and `HOST_CHAIN`.
- `README.md` and `LICENSE`: Usage overview and license.

## Build, Test, and Development Commands
- Run locally: `task run CONFIG=./example-tt-chain.conf`
  - Starts one local forward per `FORWARDS` entry through the `HOST_CHAIN`, in one SSH connection.
- Dashboard: `task ui DIR=./configs`
  - Opens `tt-ui` for all `*.conf` files in `DIR`.
- Test: `task test`
  - Runs `test/tt-ui-test.sh`. It never uses your own tmux server.
- Lint: `task lint`
  - Runs `shellcheck` on the Bash scripts (override with `SHELLCHECK=/path/to/shellcheck`).
- Format: `task format`
  - Uses `shfmt -w` for consistent Bash formatting.
Note: Install Task from https://taskfile.dev/#/installation.

## Coding Style & Naming Conventions
- Language: Bash with `set -euo pipefail` for safety.
- Indentation: 2 spaces; avoid tabs.
- Naming: Prefer lowercase, hyphen-separated file names (e.g., `tt.sh`), and uppercase for exported config vars (e.g., `LOCAL_PORT`).
- Config files: `.conf` Bash-compatible files that can be `source`d; keep simple key/value plus the `FORWARDS` and `HOST_CHAIN` arrays.

## Testing Guidelines
- Smoke test: Use a safe target or dummy host and verify the printed SSH command without establishing a real connection (Ctrl+C to exit).
- Static checks: `bash -n bin/tt.sh` (syntax), `shellcheck bin/tt.sh` (lint).
- Optional dry-run: `ssh -G` can help inspect computed SSH options for a hop if needed.

## Commit & Pull Request Guidelines
- Commit messages: Short, present-tense summaries (e.g., “Update README”, “Port forwarding update”). Keep under ~72 chars.
- PRs should include: clear description, rationale, sample config used, and relevant logs/output (redact hosts/keys). Link related issues.
- Scope changes narrowly; avoid bundling unrelated edits.

## Security & Configuration Tips
- Do not commit secrets or private keys. Reference keys from `~/.ssh/*.pem` in config (see `example-tt-chain.conf`).
- File permissions: private keys should be `0600`. Keep configs outside version control if they include sensitive hosts.
- Host verification: The tool disables strict host key checking in its temporary SSH config for ease of use. For stricter environments, review and adjust before use.
