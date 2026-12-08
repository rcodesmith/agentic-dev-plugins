---
name: podman-sandbox
description: Set up (or work inside) a Podman devcontainer that runs Claude Code in auto mode with the directory-scope restriction relaxed, using a default-deny egress firewall as the real security boundary instead of per-directory prompts. Use when a user wants to sandbox Claude Code for a project, asks to "set up the podman sandbox", "install the sandbox pattern here", or is working inside an already-installed sandbox and hits one of the known issues this skill documents (OAuth login failing, Playwright MCP browser not found, firewall blocking something unexpectedly).
---

# Podman sandbox

Runs Claude Code with `--permission-mode auto` (not `--dangerously-skip-permissions`)
inside a Podman container with a default-deny egress firewall. Auto mode's safety
classifier stays fully active — it can still refuse or flag risky actions on its own.
What's relaxed is only `blockReadsOutsideWorkingDirectories`, the setting that
otherwise prompts on every path outside the workspace or shell commands where the
auto mode classifier cannot determine the path; once the
container's filesystem and network access are themselves tightly scoped, that
directory-scope check is redundant friction, so the container + firewall — not the
classifier — is the actual security boundary against untrusted network/filesystem
access.

Adapted from Anthropic's own reference devcontainer
(`https://github.com/anthropics/claude-code/tree/main/.devcontainer`).

This skill has two jobs: **installing** the pattern into a new project (this file's
main content), and **carrying forward hard-won debugging knowledge** for working
inside an already-installed sandbox (the Troubleshooting section) — several of these
bugs produce no useful error on their own and took real debugging time to pin down.

## Prerequisites (one-time, per machine)

- Podman, with a machine created (`podman machine init`) on macOS. Size it with
  `podman-sandbox-machine` once the commands below are installed; see "VM memory and swap".
- `@devcontainers/cli`: `npm install -g @devcontainers/cli`
- Don't use VS Code's/Cursor's own Dev Containers UI for this — their Podman support
  has reported rough edges. Drive `devcontainer`/`podman` from the terminal instead.
- Run `scripts/install-cli.sh` (from wherever this plugin is installed) once, and
  again after any plugin update, to get stable `podman-sandbox-*` commands on `PATH`
  (the plugin's own install path is versioned, so these symlinks are what makes the
  commands version-independent). See that script's own comments for exactly what it
  creates.
- Optionally, a `.env.podman-sandbox-secrets` file at a project's workspace root, if
  the agent needs runtime credentials inside the sandbox (GitHub PAT, Grafana token,
  AWS creds, etc.) — see "Secrets" below. Per-project, not shared.

## Installing this into a new project

Do NOT just copy the template files blind — the two steps below need real judgment
about the specific project, not just mechanical copying.

1. **Create `.devcontainer-podman-sandbox/` in the target repo** and copy in this
   plugin's `templates/Dockerfile`, `templates/init-firewall.sh`,
   `templates/web-research-toggle.sh`, and `templates/devcontainer.json` unchanged
   as a starting point.

2. **Inspect the target repo and adapt the Dockerfile's toolchain section.** Look for
   `pyproject.toml`/`requirements.txt` (Python), `package.json` (Node — covered by
   the Node base image; set the `NODE_VERSION` build arg in `devcontainer.json` to the
   project's pinned Node, the exact version from `.node-version` when it has one),
   `go.mod` (Go),
   `Cargo.toml` (Rust), `Gemfile` (Ruby), etc. Add whatever the project needs to
   build/run in the marked `CUSTOMIZE HERE` section of the Dockerfile, which has
   commented-out examples for Python, Rust, and Terraform with tflint. Prefer a pinned static-binary release over piping a shell installer, same reasoning as the
   Dockerfile's own existing tools (reproducible, auditable; a `curl|sh` installer
   downloaded fresh on every build is neither). Check each download against a SHA-256
   written into the Dockerfile, as the Rust and Terraform examples do. Pin each tool at
   the version the project's CI uses, so a pass in the sandbox predicts a pass in CI.
   When a tool downloads plugins or rulesets on first use (`tflint --init`, for example),
   do that download in the Dockerfile too, so the running container never needs it.
   Project-specific linters (`terraform`, `tflint`, and so on) go here, not in the shared
   tools block.
   The base image already ships `just`, `lefthook`, `gitleaks`, `actionlint`,
   `shellcheck` and `yq`; change their `*_VERSION` build args rather than reinstalling
   them.

3. **Add matching entries to `EXTRA_DOMAINS` in `init-firewall.sh`.** Whatever
   registry the toolchain above needs to reach at container *runtime* (not build
   time — builds aren't firewalled, only the running container is) needs to resolve
   through this allowlist or installs will fail with no obvious reason why. Common
   ones: PyPI (`pypi.org`, `files.pythonhosted.org`, `astral.sh` for `uv`), Rust
   (`crates.io`, `index.crates.io`, `static.crates.io`, `static.rust-lang.org`), Go
   (`proxy.golang.org`, `sum.golang.org`), RubyGems (`rubygems.org`), Terraform
   providers (`registry.terraform.io`, `releases.hashicorp.com`). GitHub
   release-asset downloads (e.g. a toolchain's own release tarball) redirect through
   `objects.githubusercontent.com`, which isn't covered by the GitHub IP ranges already in the base allowlist — add it if the
   toolchain installs via a GitHub release.

4. **Ask the user two separate secrets questions.** First, what must *never* be set
   inside the container at all — API keys, broker/vendor credentials, cloud
   credentials, anything that turns "safe to run unattended" code into code that
   reaches a real external account. Write this list into a short section of this
   project's own `.devcontainer-podman-sandbox/README.md`. Second, what the agent
   *does* legitimately need at runtime (e.g. a scoped GitHub PAT for `gh`/`git push`)
   — those go in `.env.podman-sandbox-secrets` at the workspace root, see "Secrets"
   below; make sure it's covered by `.gitignore` before anything is written to it.
   If the agent needs to fetch or push, or the project has private git dependencies,
   see "Git access".

5. **Bring it up and verify the firewall is actually restrictive**:
   ```
   cd <target-repo>
   devcontainer up --workspace-folder . --config .devcontainer-podman-sandbox/devcontainer.json --docker-path podman
   ```
   From inside (`devcontainer exec ... -- bash`), confirm `curl -m5 https://example.com`
   fails and whatever package manager you added works (e.g. `pip install` / `cargo
   search` / `go list` against its registry).

6. **Log in and install plugins once, before the first `podman-sandbox-start`.** The
   container's `~/.claude` is a named volume for this project only, so it starts with
   no login, marketplaces or plugins, even if you have them on the host or in another
   sandbox. Use `claude auth login --claudeai`, not the default login flow or
   `claude setup-token` (why: "Claude Code auth" below). On the host, run
   `claude plugin marketplace list` and `claude plugin list` to see what to add:
   ```
   podman-sandbox-start --shell      # brings the container up, drops into zsh
   claude auth login --claudeai      # approve in the browser, paste the code back
   claude plugin marketplace add <owner/repo>                      # each marketplace you need
   claude plugin install <plugin>@<marketplace> --scope user       # each plugin you need
   exit
   ```
   Rebuilds keep all of this. Then **run `podman-sandbox-start` from inside the target
   repo** going forward. Add these lines as a "First run" section in the project's own
   `.devcontainer-podman-sandbox/README.md`, listing the actual marketplaces and
   plugins, so the step isn't lost.

## Daily usage (once installed)

```
cd <project>
podman-sandbox-start                    # bring up + attach
podman-sandbox-start --remote-control   # pass extra claude flags through
podman-sandbox-rebuild                  # rebuild image + recreate container, then attach
podman-sandbox-research-on              # from a separate terminal, while a session is running
podman-sandbox-research-off
podman-sandbox-network open|restrict|status   # turn this project's restrictions off or on
podman-sandbox-cleanup                  # remove stopped sandbox containers, any project
podman-sandbox-machine                  # size the VM's memory and swap; `status` shows them
podman-sandbox-list [--running]         # list sandbox containers, any project
```

Each project gets its own container identity (named config volume keyed off the
workspace path) — auth, installed MCP servers, plugins, and the secrets file don't
carry over between projects by design.

**Edits to the Dockerfile, `init-firewall.sh` (e.g. a new `EXTRA_DOMAINS` entry), or
`web-research-toggle.sh` need `podman-sandbox-rebuild`.** They're `COPY`ed into the
image at build time; `podman-sandbox-start` reuses the existing container, and
restarting it re-runs the old baked-in `init-firewall.sh`. Rebuild uses the build
cache (`--no-cache` to force every layer, e.g. for a newer Claude Code); `--no-attach`
stops after the rebuild; other args pass through to `start`. Named volumes survive,
so no re-login.

To point any of these at a project other than the current directory, add
`--workspace <path>` (useful for running a quick command against a project you're not
currently sitting in).

## VM memory and swap

On macOS all sandboxes share one podman machine VM, so these settings are per host, not per
project. Run on the host:

```
podman-sandbox-machine                              # 6144 MiB memory, 2048 MiB swap
podman-sandbox-machine --memory 8192 --swap 4096    # choose sizes, in MiB
podman-sandbox-machine --swap 0                     # remove the swap file, memory untouched
podman-sandbox-machine status
```

With no flags both defaults apply; with only `--memory` or only `--swap`, the other setting is left
alone. Changing memory restarts the VM and **stops every running container**, so it asks first.
Get the user's agreement before passing `--yes`. Changing only swap restarts nothing. The defaults
never shrink a larger setting. Memory persists across VM restarts. Swap is kept by a systemd unit
in the VM, but surviving a restart is not yet tested: if `free -m` shows no swap after one, rerun
`podman-sandbox-machine`. Neither survives `podman machine rm`.

## Sharing packages across projects with a tree

A tree is a host folder holding several projects that share one mount and one package store,
so `uv` and `pnpm` hard link each package once across all of them. Use one tree for projects
you trust equally, and another for the rest:

```
~/sandboxes/work/         a tree, mounted at /workspaces in each of its projects' containers
├── .packages/            the shared store, created on first use
├── project-a/            each project has its own .devcontainer-podman-sandbox/
└── project-b/
```

1. List each tree's path, one per line, in `~/.config/podman-sandbox/trees`.
2. Clone projects into the tree. Each still gets its own container, login, firewall and session
   tokens, and sessions start in the project's own folder.
3. Add `uv` to the `Dockerfile` for Python projects. The template already enables `pnpm` through
   Corepack, using the version in `packageManager`, so a project copy older than that needs
   `RUN corepack enable` added. The store is set only for sessions from `podman-sandbox-start`, so
   run installs there and not through a bare `podman exec` or `devcontainer exec`.
4. Put worktrees inside the project, created from the container.
5. Run `podman-sandbox-rebuild` for a project that already has a container.

**A tree is one trust boundary.** Code in any of its sandboxes can read and change every project
in the tree, including their secrets files and SSH keys, and `podman-sandbox-start` warns about
those. A tampered store file changes that package in every project, because hard links share one
file. Recover by deleting `.packages` and reinstalling in each project.

Keep the tree out of cloud-synced folders. On the host, only read and edit files in these
projects: planted hooks or scripts could otherwise run on the host.

## Turning network restrictions off

Run these on the host, from the project root. They apply to that project only, and need
no rebuild.

- `podman-sandbox-network open` lifts all network restrictions now. They stay off through
  restarts and rebuilds until you turn them back on, and `podman-sandbox-start` warns at
  every launch.
- `podman-sandbox-network restrict` turns them back on now.
- `podman-sandbox-network status` shows the saved choice and the running container's state.

While they're off, anything in the sandbox can send the session's tokens and the workspace's
files to any host, so keep tokens narrowly scoped. `podman-sandbox-research-on` and `-off`
have no effect while restrictions are off. For a one-off task, prefer `research-on`, which
opens only ports 80 and 443.

## Claude Code auth

**Use `claude auth login --claudeai` inside the container, not the default
first-run login flow and not `claude setup-token`.**

The default browser-based login tries to redirect to a listener on `127.0.0.1`
*inside the container's own network namespace* — your host browser can't reach that,
so it fails with "Sign-in did not complete" and nothing useful in the terminal.
`claude setup-token` sidesteps that (mint a token on the host, inject via
`--remote-env` per session) but does **not** register the session the same way a real
login does — if you ever want Remote Control, sessions authenticated this way won't
show up in Claude Desktop (`claude auth status` reports `authMethod: "oauth_token"`
instead of `"claude.ai"`).

`claude auth login --claudeai` uses a different flow: the redirect goes to a real
hosted page (`platform.claude.com/oauth/code/callback`), which shows a code to paste
back into the terminal (`Paste code here if prompted >`) instead of trying a local
redirect. This works from inside the container, and persists in the
`claude-code-config-*` named volume — survives container recreation, so it's a
one-time thing per project. The container must be running first; the simplest way is
`podman-sandbox-start --shell`, then `claude auth login --claudeai` at its prompt. If
it's already up, this does the same from the host:

```
devcontainer exec --workspace-folder . --config .devcontainer-podman-sandbox/devcontainer.json --docker-path podman -- claude auth login --claudeai
```

Skipping this is easy to do: plain `podman-sandbox-start` launches bare `claude`, and
with no login that falls into the default flow. Besides the "Sign-in did not complete"
failure above, it has also been seen to end in the browser with `Redirect URI
https://platform.claude.com/oauth/code/callback is not supported by client`. Both mean
the same thing — log in with `--claudeai` as above. `podman-sandbox-start` now checks
`claude auth status` before launching and stops with these instructions when it
reports `"loggedIn": false`.

Remote Control (`claude --remote-control`) works once logged in this way. Requires a
Pro/Max/Team/Enterprise plan; API keys aren't supported.

## Secrets

Not wired up by default — no credentials mounted or baked in. Any runtime credential
the agent needs inside the container (GitHub PAT, Grafana token, AWS creds, whatever
the project uses) goes in one file at the **workspace root** (not inside
`.devcontainer-podman-sandbox/`): `.env.podman-sandbox-secrets`, plain `KEY=VALUE`
lines, one per secret. It's per-project, not shared, and optional — nothing is
injected if the file doesn't exist.

1. Create the file and add whatever's needed, e.g. `GH_TOKEN=ghp_...`. If one of the
   entries is a GitHub PAT, use a **fine-grained, scoped** one — limited
   repos/permissions, with an expiration, not a broad personal token: `research-on`
   mode means a compromised dependency could reach anywhere this token can.
2. `chmod 600 .env.podman-sandbox-secrets`.
3. Make sure it's git-ignored. `podman-sandbox-start` double-checks both the
   permission and the git-ignore status at every launch and **refuses to use the
   file** (hard error, not a silent skip) if either check fails.

`podman-sandbox-start` passes the file straight to `podman exec --env-file`, never as
a `--remote-env`-style command-line argument — a value passed that way sits in the
`devcontainer`/`podman exec` process's own argv, visible via `ps` to any local
process, for the entire session. The file itself still lives briefly on disk in
plaintext (mode 600, never committed) — a smaller exposure than a live cleartext
argv, but not nothing; don't put a project using this file inside a folder that syncs
to cloud storage or gets backed up unencrypted.

## Git access

The template's `containerEnv` (the `GIT_CONFIG_*` entries) makes git in the container
reach github.com over HTTPS, authenticated with `GH_TOKEN`. This covers SSH-form
remotes and private git dependencies, with one token. Remote URLs stay as they are, so
the host keeps using SSH.

1. Add `GH_TOKEN` to `.env.podman-sandbox-secrets` (see "Secrets"). Use a fine-grained
   token with Contents access on every private repo the agent needs: read for
   dependencies, write for pushing. A fine-grained token covers one owner, so a repo
   under another owner stays out of reach.
2. For a project whose `devcontainer.json` lacks these entries, copy them from the
   template and run `podman-sandbox-rebuild`. `containerEnv` is fixed when the
   container is created. If the project sets its own `GIT_CONFIG_*`, merge them and
   renumber, with `GIT_CONFIG_COUNT` equal to the number of pairs.
3. Verify from a `podman-sandbox-start --shell` session: `git ls-remote origin`.

Only sessions from `podman-sandbox-start` get the token, so private fetches fail under
a bare `podman exec` or `devcontainer exec`. Other git hosts aren't covered: they need
their own credentials and an `EXTRA_DOMAINS` entry.

## Optional: git over SSH

Use this instead of "Git access" for a project that reaches a single repo and doesn't
need a token. A deploy key can't reach any other repo, so it won't fetch private
dependencies. The firewall already allows outbound port 22.

First, in the project's `devcontainer.json`, set `GIT_CONFIG_COUNT` to `1` and delete
the `GIT_CONFIG_KEY_1`, `_VALUE_1`, `_KEY_2` and `_VALUE_2` entries. Git rewrites
github.com URLs to HTTPS while they're present, and never uses the key.

1. On the host, generate a key **just for this sandbox** — no passphrase, since
   nothing in the container can prompt for one:
   ```
   ssh-keygen -t ed25519 -N '' -C "podman-sandbox <project>" -f <project>/.podman-sandbox-ssh-key
   ```
2. Add the `.pub` half as a **deploy key** on that one repo (Settings → Deploy keys),
   ticking "Allow write access" only if the agent needs to push. Then delete or move
   the `.pub` file out of the workspace.
3. `chmod 600 .podman-sandbox-ssh-key` and make sure it's git-ignored —
   `podman-sandbox-start` holds it to the same checks as the secrets file and refuses
   to launch if either fails.
4. If the project's `.devcontainer-podman-sandbox/Dockerfile` predates the
   host-key pinning, copy the template's "Pin GitHub's SSH host keys" `RUN` block into
   it and run `podman-sandbox-rebuild` — `podman-sandbox-start` alone reuses the old
   image and still fails host-key verification. Otherwise just restart via
   `podman-sandbox-start`. Either way it sets `GIT_SSH_COMMAND` to use the key
   (`IdentitiesOnly`, so nothing else is tried). The key is already inside the
   container through the workspace bind mount — nothing extra is mounted.

Verify from inside: `ssh -T git@github.com` should greet the repo by name.

Why a deploy key rather than the alternatives:

- **Forwarding the host's SSH agent** exposes *every* key it holds, for every host and
  repo they unlock, to anything running in the container — and through a macOS
  `podman machine` VM the host's agent socket doesn't reliably reach the container
  anyway.
- **Mounting `~/.ssh`** puts your real private keys inside the sandbox, which is
  exactly the host-credential mount this pattern avoids.

A deploy key reaches one repo, can be read-only, and is revocable on its own. As with
the PAT, treat it as reachable by anything in the container during `research-on`.

Only GitHub's host keys are pinned (Dockerfile, from `api.github.com/meta` at build
time). For another SSH remote, append its keys to `/home/node/.ssh/known_hosts` in the
Dockerfile the same way — check them against the provider's published fingerprints
rather than trusting a bare `ssh-keyscan`.

## Optional: browser automation (Playwright MCP)

Not installed by default — adds real image size and a specific gotcha (below). If
wanted:

1. Add to the Dockerfile (pin both versions, and make sure they match — see next
   point):
   ```
   ARG PLAYWRIGHT_MCP_VERSION=0.0.83
   ARG PLAYWRIGHT_VERSION=1.64.0-alpha-1790635538000
   RUN npm install -g @playwright/mcp@${PLAYWRIGHT_MCP_VERSION}
   USER root
   RUN npx -y playwright@${PLAYWRIGHT_VERSION} install-deps chromium
   USER node
   RUN npx -y playwright@${PLAYWRIGHT_VERSION} install chromium
   ```
2. **`PLAYWRIGHT_VERSION` must exactly match `@playwright/mcp`'s own `playwright`
   dependency** — check with `npm view @playwright/mcp@<version> dependencies`.
   `@playwright/mcp` often pins to an alpha snapshot of the *next* Playwright release,
   not whatever's currently tagged `latest` on the standalone `playwright` package —
   installing "latest stable" chromium instead can silently install the wrong browser
   revision for what `@playwright/mcp` expects at runtime.
3. **Known gotcha**: `@playwright/mcp` defaults to launching the *real Google Chrome*
   channel (`--browser chrome`, looking for `/opt/google/chrome/chrome`), not the
   bundled Chromium that actually gets installed above. Real Chrome isn't installed
   (keeps the image smaller), so the MCP server fails at init with `Chromium
   distribution 'chrome' is not found`, and its own suggested fix
   (`npx playwright install chrome`) fails too — it needs non-interactive root
   (`apt-get`) that this container doesn't grant. Fix: register the MCP server with
   an explicit `--executable-path` pointing at the bundled binary instead:
   ```
   devcontainer exec --workspace-folder . --config .devcontainer-podman-sandbox/devcontainer.json --docker-path podman -- \
     claude mcp add --scope user playwright -- npx @playwright/mcp@0.0.83 \
     --headless --browser chrome \
     --executable-path /home/node/.cache/ms-playwright/chromium-<rev>/chrome-linux-arm64/chrome \
     --no-sandbox
   ```
   Find `<rev>` with `find ~/.cache/ms-playwright -iname '*chrome*' -type f` inside
   the container — it's a version-specific directory name tied to `PLAYWRIGHT_VERSION`,
   re-check it any time that pin changes. `--scope user` persists the registration in
   the same named volume as auth, so it's one-time per project. `--no-sandbox` is
   needed because Chrome's own internal sandboxing wants kernel features this
   container doesn't grant by default.
4. A currently-running `claude` session won't see a newly-registered MCP server —
   MCP servers load at process start. Restart it: `/exit`, then
   `podman-sandbox-start --continue` (resumes the same conversation).
5. Navigating anywhere **not** on the firewall allowlist still needs
   `podman-sandbox-research-on` first, same as any other outbound request.

## Troubleshooting

- **A process dies with `Killed`, or a session or build vanishes.** The VM may be out of memory.
  Check on the host with `podman machine ssh 'journalctl -k | grep -i "out of memory"'`, then
  raise the limits (see "VM memory and swap").
- **Every outbound connection times out (DNS still works), or the firewall log ends
  with `all egress blocked`.** `init-firewall.sh` failed partway — check `iptables -S`
  and `ipset list allowed-domains | head` inside the container. Older copies of the
  template didn't reset the default policies before flushing, so any *re-run* inside an
  already-firewalled container (e.g. `sudo init-firewall.sh` to pick up a change) hung
  fetching GitHub's ranges under the previous run's `DROP` and left an empty allowlist;
  older copies also failed *open* on a fresh container. The current template resets
  policies first and fails closed. Common failure now: an `EXTRA_DOMAINS` entry that
  doesn't resolve. Recover with `podman-sandbox-rebuild` — never a bare
  `podman restart`, which skips `postStartCommand` and so comes back with no firewall.
- **`init-firewall.sh` aborts mid-run with an `ipset` error.** CDN-backed domains can
  resolve to the same IP as each other across separate `dig` calls within the script
  — a plain `ipset add` errors on that duplicate and, under `set -e`, aborts the
  whole script. The template here already uses `ipset add ... -exist` for this; if
  you're diagnosing a copy that doesn't have that yet, that's the fix.
- **A newly installed plugin or MCP server doesn't show up in an already-running
  session.** Both load at `claude` process startup, not hot-reloaded. Restart:
  `/exit`, then `podman-sandbox-start --continue` to resume the same conversation
  (or `--resume` for an interactive picker if there's more than one recent session).
- **The firewall allowlist resolves hostnames to IPs once, at container start.** If a
  CDN-backed allowlisted host rotates IPs during a long-lived session, egress to it
  can start failing until the container restarts and `init-firewall.sh` re-resolves.
  A restart only re-resolves the *existing* list, though — a newly added domain needs
  `podman-sandbox-rebuild` (see "Daily usage").
- **An allowlisted host still fails with "No route to host" / instant connection
  refused.** That's the firewall's final `REJECT` rule: the host isn't in the running
  container's `allowed-domains` ipset. Usually the domain was added to
  `EXTRA_DOMAINS` but the container wasn't rebuilt — check with
  `grep <domain> /usr/local/bin/init-firewall.sh` inside the container. Note the
  allowlist is by IP, any port, so non-443 ports (e.g. `:8443`) work once the host is
  listed, while `research-on` only opens 80/443.
- **Making a host plugin/skill (e.g. one installed via `claude plugin install`)
  available inside the container**: the container's `~/.claude` is an isolated named
  volume, not your host's real one — install it again inside the container,
  `--scope user`, same marketplace/plugin name as the host. Find what's on the host
  first with `claude plugin marketplace list` / `claude plugin list` so the container
  matches exactly (same marketplace source, same plugin), rather than guessing.
