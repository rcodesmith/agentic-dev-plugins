---
name: secretmap
description: Project secrets and config with secretmap (`secretmap.toml`, `*.env.tpl` templates, `pass://` references), the blueprint's way of handling secrets. Use in a repo that has a `secretmap.toml` or follows the project blueprint when adding, moving or rotating a secret or config value, setting up `.env` in a new checkout, or setting GitHub Actions secrets; when adopting secretmap in a repo; or when a `secretmap` command fails.
---

# secretmap

[secretmap](https://github.com/rcodesmith/secret-map) renders a project's config from files committed to git and fetches only the secret values from a secret store (Proton Pass by default). It delivers the result to gitignored local files (`pull`) or to remote secret managers such as GitHub Actions secrets (`push`). The repo is the home of the code and its README is the authoritative reference. Read it when this skill and the installed version disagree.

Three pieces:

- **Store**: holds each secret once, as one item, addressed as `pass://<vault>/<item>/<field>`. Every project that needs the secret refers to that item. Nothing else holds the value.
- **Map** (`secretmap.toml` at the repo root, committed): a list of **targets**. Each target has one source (a `template`, or a `value` naming one secret) and one destination (a gitignored `file`, or a `github` secret).
- **Templates** (committed, usually `env-templates/*.env.tpl`): the whole config file as it should look. Non-secret values are written in plainly, and each secret is a reference.

The result is that config is reviewed like code, every secret has **one source**, and a new checkout gets working env files with one command.

## Who runs what

`pull` and `push` prompt on the terminal for a Proton Pass access token and handle real secret values. The person runs them; the agent never does, even with `--dry-run` (which also reads the store). Projects back this with deny rules in `.claude/settings.json` (see [Adopting secretmap](#adopting-secretmap-in-a-repo)).

**The agent:**

- edits `secretmap.toml` and the templates
- runs `secretmap check` and `secretmap list`, which read no secrets
- commits map and template changes on a work branch, following `trunk-delivery`
- writes the project docs

**The person** (suggest `! <command>`):

- runs `secretmap pull` and `secretmap push`, with or without `--dry-run` and `--force`
- creates, rotates and revokes items in the store, and grants access to them
- promotes or redeploys after a push

`check` validates every path, template, reference and destination, and prints the GitHub repo that `github` targets go to. Run it after every edit to the map or a template, once any new template is at least `git add`ed: `check` refuses an untracked template. It's done when every target prints `ok` and there are no warnings. `check` exits 0 even when it prints warnings, so read its output rather than relying on the exit code.

Never read the generated files (`.env` and the rest) to check a result. Ask the person to run `secretmap pull --dry-run` and paste the output: it lists key names only, never values.

## Where a value goes

Decide this before touching a file:

| The value is | It goes |
|---|---|
| Non-secret config (URLs, client IDs, flags, ports) | Written directly in the template |
| A secret needed locally | A `pass://` reference in the local template, which becomes a `file` target |
| A secret for CI or a deployed service | Its own `[[target]]` with `value = "pass://..."` and a `github` destination |
| A non-secret setting for a deployed service | Committed in the deploy config the project already uses (a Terraform `.env`, a manifest), or a GitHub Actions variable (`vars.NAME`) when a workflow reads it. Never a GitHub secret |
| A per-user grant (a user's refresh token, an account number) | Nowhere in the map: it belongs to the user, not the project |

Keep the local and deployed secrets apart: a separate store item (or field) for each environment, such as `.../local_secret_key` and `.../vm_secret_key`. A leaked laptop `.env` then reveals nothing in production.

## Steps

### Adding a secret

1. Choose a store reference: an existing item, or ask the person to create one (vault, item and field names are theirs to choose). Don't invent references that don't exist yet; `check` can't tell, and `pull` fails.
2. **Local:** add `KEY=pass://<vault>/<item>/<field>` to the template, next to related keys, with a comment if the key's purpose isn't obvious.
   **Deployed:** add a target, then wire the secret into whatever consumes it (the deploy workflow's `env:`, a deploy script's required-keys check). Search the repo for an existing secret's name to find every place.
   ```toml
   [[target]]
   name = "stripe-key"
   value = "pass://App-Prod/stripe/secret_key"
   github = { environment = "production", secret = "STRIPE_SECRET_KEY" }
   ```
3. Add the key to `env.example`, or whatever file documents the project's variables, with a placeholder value.
4. `git add` any new template, then run `secretmap check`.
5. Commit the map and templates on a work branch (`trunk-delivery` covers branching). `push` refuses a template that differs from `HEAD`. It reads `HEAD` of whatever branch is checked out, so a push can happen before review. For a secret that the merge's deploy needs, that's the right order: push from the branch, then merge.
6. Hand off: `! secretmap pull` for local files, or `! secretmap push --target <name>`, then a redeploy, for remote ones.

Done when `check` is clean, everything is committed, and the person has the exact commands to run.

### Moving a key out of a blob into its own secret

Some projects push a whole env file as one GitHub secret (a template target with a `github` destination). Prefer individual secrets: each can be rotated, audited and granted on its own, and a deploy can check for each one by name.

A push changes GitHub immediately, but the workflow that reads the new secret only takes effect once it's merged and deployed. Any deploy in between runs the old code, which reads the blob. So move a key in two changes, and let it live in both places for a while:

1. **Add.** Add the key's own target and its consumer wiring (as in [Adding a secret](#adding-a-secret)), but leave the line in the blob's template. Commit, hand off `! secretmap push --target <new-target>`, then merge and deploy. The consumer must prefer the new secret if both are set.
2. **Remove.** Once every environment has deployed the new code, and no artifact you might roll back to still reads the key from the blob (a rollback runs with today's secrets), delete the line from the blob's template in a follow-up change, commit, hand off `! secretmap push --target <blob-target>`, and redeploy.

Done when the key is in exactly one place, its own secret. Don't leave it in both once step 2 is possible.

### Rotating a secret

Nothing in git changes. The steps, all the person's:

1. Issue the new credential and update the store item.
2. `secretmap pull` refreshes local files, and `secretmap push` sends the new value to GitHub. Push sends a changed store value without being asked. It needs `--force` only when the GitHub secret was set outside this clone (in the GitHub UI or from another clone), because push compares against the digest of what this clone last sent.
3. Redeploy every environment that uses it. A deployed service only sees the new value after a redeploy: **secrets ship by redeploy**.
4. Revoke the old credential with whoever issued it (the API provider, the database). Revoking is what makes a rotation real. For a leaked secret, revoke at once and accept the downtime until step 3.

### New checkout

The person installs the tool once (`cargo install --git https://github.com/rcodesmith/secret-map`, plus Proton's `pass-cli` on `PATH`), then runs `secretmap pull`. If a file was created by hand earlier, `pull` refuses to overwrite it. Compare first with `secretmap pull --dry-run --force`, then re-run with `--force`. With no store access (in a sandbox, for example), copy `env.example` and fill it in by hand.

### Adopting secretmap in a repo

1. Inventory every config file and GitHub secret the project uses, and every key in them. Read key names only (`cut -d= -f1 .env`), never values. Ask the person which keys are secret and for the non-secret values. Sort each key with [Where a value goes](#where-a-value-goes).
2. Ask the person for the store layout: one vault per project and environment, plus a shared vault for values used across projects. Personal items stay in other vaults. Each secret becomes one item.
3. Write the templates from the current files, replacing each secret with its reference. Then write `secretmap.toml`, starting with the header comment below. Each target needs a short, unique `name` (`local`, `vm-prod`, `stripe-key`): `--target` selects it.
   ```toml
   # How this repo's env files and GitHub secrets are built from the secret store.
   # `secretmap check` validates this file and reads no secrets; `secretmap pull`
   # writes the local files; `secretmap push` sets the GitHub secrets.
   # https://github.com/rcodesmith/secret-map
   version = 1
   stores = ["pass"]
   ```
4. Gitignore each output file by name (`.env`, not a directory it lives in). A glob such as `.env.*` counts as by name. `check` refuses a destination that isn't ignored, or that is ignored only because its directory is.
5. Add deny rules to `.claude/settings.json`, so agents can't read the outputs or reach the store. Add a `Read(...)` rule for every `file` target that `**/.env*` doesn't cover:
   ```json
   "deny": [
     "Read(**/.env*)",
     "Bash(*pass-cli*)",
     "Bash(*secretmap*pull*)",
     "Bash(*secretmap*push*)"
   ]
   ```
   The patterns are wide on purpose. `secretmap` takes `--map` before the subcommand (`secretmap --map x.toml pull`), and can be called by its full path. A narrower `Bash(secretmap pull*)` misses both. The cost is that they also block harmless commands mentioning both words (`grep 'secretmap pull' README.md`): use the Grep tool for those. These rules are a second line of defence, not a boundary: they don't stop `cat .env` or a script that reads the file. The boundary is the rule above: the agent never runs `pull` or `push`, and never reads a generated file.
6. Document it (below). `git add` the map and templates, then run `secretmap check`. Commit on a work branch, and hand the person `secretmap pull --dry-run --force` to compare against their existing files.

Done when `check` is clean, the person's dry run shows no unexpected changes, and the docs are in place.

## What a project documents

The tool's README covers the tool. The project's own docs cover what belongs to the project:

- **README, Prerequisites**: `secretmap` and Proton's `pass-cli`, with the versions in use (`secretmap --version`). Like `lefthook`, these are developer-only tools that CI never runs.
- **README, new-checkout section**: the install line, `secretmap pull`, which vaults the access token needs viewer access to, and the fallback without store access.
- **A "where does a value go" table** in `docs/configuration.md`, naming this project's files and secrets.
- **`docs/delivery.md`**: which GitHub secrets come from `secretmap push`, and that a pushed secret ships with the next deploy.

The blueprint's SECRET rules check these files (`blueprint/rules.md`).

## Gotchas

- **`pull` uses the working copy; `push` uses `HEAD`.** A template can be edited and tried locally before committing, but must be committed before pushing.
- **The map can't configure a store.** How a store is reached (its command and authentication) lives only in the person's `~/.config/secretmap/config.toml`. A map that sets one is rejected.
- **`github` targets always go to the repo `origin` points at**, which must be on github.com. The map can't send a secret anywhere else.
- **`push` remembers what it sent** (a salted digest in `.git/secretmap/`) and skips unchanged values. A fresh clone pushes everything once.
- **Env templates refuse some values** that env-file parsers don't all read back the same way: multi-line values, a trailing `\`, and some mixes of quotes. For a PEM key or other multi-line value, use a `format = "text"` template with `{{ pass://... | json }}`, or a single `value` target.
- **A store value loses one trailing newline**, and an empty value is an error.

The map and template syntax, text templates, other stores and every refusal, with its fix: [`references/map-and-templates.md`](references/map-and-templates.md). Read it before writing a `format = "text"` template, configuring a store other than Proton Pass, or fixing a `check` error.
