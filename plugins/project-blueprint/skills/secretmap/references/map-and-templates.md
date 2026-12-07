# secretmap: map, templates, stores, errors

Detail for the [`secretmap`](../SKILL.md) skill, current as of secretmap's map `version = 1`. The source of truth is the [secret-map README](https://github.com/rcodesmith/secret-map#readme) and `secretmap <command> --help`. Trust those where this page disagrees.

## Commands

| Command | Reads the store | Does |
|---|---|---|
| `secretmap check` | no | Validates the map and every template, prints the GitHub repo `github` targets resolve to, one `ok` line per target, and which targets use each store. Exits 0 even when it prints warnings |
| `secretmap list` | no | One line per target: name, source, destination |
| `secretmap pull [--target NAME]... [--dry-run] [--force]` | yes | Writes `file` targets |
| `secretmap push [--target NAME]... [--dry-run] [--force]` | yes | Sends `github` targets |

- `--map PATH` (any command) uses a map other than `secretmap.toml` at the repo root. Paths in the map are always relative to the repo root.
- `--target` can be repeated. Naming a `github` target in `pull`, or a `file` target in `push`, is an error.
- `--dry-run` prints key names (env), "would create/change" plus the references used (text), or "would push" (remote). It never prints values, and the names of keys that only the existing file has are counted, not shown.
- `--force`: for `pull`, replace a file secretmap didn't generate or that was edited since. For `push`, send values that look unchanged.

Both `pull` and `push` render every selected target before writing anything, so one bad value leaves all destinations untouched.

## The map

```toml
version = 1                 # required; only 1 is supported
stores = ["pass"]           # reference schemes this map uses; default ["pass"]

[[target]]
name = "local"              # letters, digits, '-' and '_'; unique in the map
template = "env-templates/local.env.tpl"   # committed file, or:
# value = "pass://Vault/item/field"        # exactly one of template / value
# format = "text"                          # template only: "env" (default) or "text"
# delimiters = ["<<", ">>"]                # format = "text" only; default ["{{", "}}"]
file = ".env"               # exactly one destination: file, or:
# github = { secret = "NAME" }                            # repository secret
# github = { environment = "production", secret = "NAME" } # Environment secret
```

Unknown keys are refused, so a map using a newer key fails on an older secretmap: upgrade the tool.

**Targets**

- A `file` destination needs a `template`. A `value` goes to a remote destination only.
- No two targets may share a destination. GitHub ignores case in names, so `production/API_KEY` and `PRODUCTION/api_key` count as the same.
- A `template` must be tracked by git. `push` also requires it to match `HEAD`.
- A `file` must resolve inside the repo, outside `.git`, not through a symlink, be gitignored and untracked, and be ignored by its own name, not because a directory containing it is ignored.

**GitHub names**

- `secret`: letters, digits and `_`. It can't start with a digit or with `GITHUB_`.
- `environment`: letters, digits and `-_.`, not starting with `-`.
- The repo is always the one `origin` points to, which must be on github.com. Values go to `gh secret set` over stdin, so `gh` must be installed and logged in with permission to set secrets.

**Store names** (`stores = [...]`): lowercase letters, digits and `-`, starting with a letter. Common URL schemes (`http`, `https`, `ws`, `wss`, `file`, `ftp`, `ssh`, `git`, `postgres`, `postgresql`, `mysql`, `redis`, `rediss`, `amqp`, `mongodb`, `s3`, `gs`) are refused, because ordinary URLs would turn into lookups.

**References**: `<store>://<path>`. For Proton Pass the path is `<vault>/<item>/<field>`, and spaces inside a segment are fine. No segment may be empty, `.` or `..`, or start with `-`, and the path can't contain control characters.

## Env templates (`format = "env"`, the default)

```sh
# Comments and blank lines are copied as written.
APP_ENV=local
API_URL=https://api.example.com            # https isn't a declared store: a literal
CLIENT_SECRET=pass://App-Prod/oauth/client_secret
export TOKEN=pass://App-Prod/api/token     # stays exported
```

- Only a value that is exactly `<store>://<path>`, unquoted, is fetched.
- A reference to a store defined in the person's config but not listed in the map's `stores` is an error.
- Any other `scheme://` value is copied with a warning, and so is a `{{pass://...}}` placeholder (that syntax needs `format = "text"`). `check` prints these warnings: treat each as a typo until shown otherwise.
- Fetched values are quoted when needed. Values that env-file parsers don't all read back unchanged are refused: multi-line values, values ending in `\` or containing `\\`, and values mixing `'` with `"`, `\`, `$` or a backtick.
- A generated env file starts with a header naming its template and target. That header is how `pull` recognizes files it may overwrite.

## Text templates (`format = "text"`)

For any UTF-8 file: TOML, YAML, JSON, INI.

```toml
# config/credentials.toml.tpl
client_id = "example-dev"
client_secret = "{{pass://Example-Dev/oauth/client_secret}}"
signing_key = {{ pass://Example-Dev/signing/pem | json }}
```

- `{{pass://...}}` inserts the value as is. The value must be non-empty and use only ASCII letters, digits and `-_./+=`. Put the placeholder inside quotes if the format has them, since a bare `123` or `true` changes type.
- `{{ pass://... | json }}` inserts a complete double-quoted string that JSON, TOML and YAML all read back unchanged. It takes any value, multi-line included. Don't put quotes around it.
- A placeholder must be on one line. Only one starting with a declared store's scheme is replaced. Other delimited text (`{{ .Values.x }}`, `${{ github.sha }}`) is copied unchanged, so text templates coexist with Helm or Actions syntax. If a template already uses `{{ }}` heavily, pick other `delimiters`.
- **Placeholders inside comments are replaced too**, since secretmap doesn't know the file's comment syntax. It doesn't validate the output's syntax either.
- Paths containing `|`, `"`, `{`, `}` or the closing delimiter can't be used.
- Everything else is copied byte for byte, line endings included. If git converts line endings on checkout, set `eol` for the template in `.gitattributes`.
- Delimiters: two different strings with no whitespace, control characters, letters, digits, quotes, `|`, `:` or `/`. A lone `-`, `_` or `.` is refused.
- Text outputs have no header. `pull` instead records a salted digest of each file it writes in `.git/secretmap/pull-state.toml`, and refuses to replace a file that doesn't match, or that it has no record of, without `--force`.

## Stores

`pass` works with no setup: Proton Pass through Proton's `pass-cli`. Each run prompts for a personal access token, logs in to a throwaway session in a private temp directory, fetches every value in that one session, then logs out and deletes it. Nothing on the machine can read the store between runs.

Any other store, or a change to `pass`, goes in the person's own `~/.config/secretmap/config.toml` (or under `$XDG_CONFIG_HOME`), keyed by the scheme. A map can't contain store settings: they choose which program runs and which credentials it gets.

```toml
[stores.pass]
backend = "proton-pass"
command = "/opt/homebrew/bin/pass-cli"   # default: pass-cli on PATH
auth = "pat-prompt"                      # default; or "existing-session" to use pass-cli's own login

[stores.lp]                              # the map then lists stores = ["pass", "lp"]
backend = "exec"                         # any CLI that prints one secret to stdout
command = "/usr/local/bin/some-cli"
args = ["get", "{0}", "--field", "{1}"]  # {path} = everything after lp://; {0}, {1}... = its segments
```

**Proton Pass token setup** (the person's job): put project secrets in their own vaults, then create a short-lived token with viewer access to only those vaults (`pass-cli pat create --name secretmap --expiration 3m`, then `pass-cli pat access grant ...` per vault). Keep the token in the main Proton Pass and paste it when prompted.

## State in `.git/secretmap/`

- `pull-state.toml`: a digest of each text file `pull` wrote.
- `push-state.toml`: a digest of what was last pushed to each destination from this clone. `push` skips unchanged values. Another clone, or a change made in the GitHub UI, isn't known here: use `push --force` after one.

Both live in `.git`, so they're per-clone and never committed.

## Errors and fixes

| Message contains | Cause | Fix |
|---|---|---|
| `unsupported version` | `version` isn't 1 | Set `version = 1`, or upgrade secretmap |
| `unknown field` (while parsing) | A typo, or a key from a newer secretmap | Fix the key, or upgrade |
| `invalid type: map, expected a sequence` (while parsing, at `[stores.X]`) | Store settings written in the map | Move them to the person's `~/.config/secretmap/config.toml`; the map lists only scheme names (`stores = ["pass"]`) |
| `isn't committed to git` | Template is untracked | `git add` it. Staging is enough for `check`; `push` needs it committed |
| `has uncommitted changes; commit it before pushing` | `push` needs the template to match `HEAD` | Commit it |
| `isn't gitignored (or is tracked)` | Output file isn't ignored, or is tracked | Add the filename to `.gitignore`; `git rm --cached` it if tracked, and treat the committed value as leaked: rotate it |
| `is inside an ignored directory` | Ignored only by a directory rule | Ignore the file by name |
| `exists and secretmap didn't generate it` | Hand-made file at an env target | Person runs `pull --dry-run --force --target NAME`, then `--force` |
| `has changed since secretmap wrote it` / `has no record of writing it` | Text target edited or never pulled | Same as above |
| `the map needs store X, which isn't defined` | A scheme in `stores` with no config | Add `[stores.X]` to the person's config, or remove it from the map |
| `is a common URL scheme` | Reserved store name | Choose another |
| `malformed reference` | Empty, `.`, `..` or `-`-prefixed segment | Fix the path |
| `value must reference a declared store` | `value` isn't `<declared-store>://...` | Fix the reference or `stores` |
| `set exactly one of template or value` / `set exactly one destination` | Zero or two sources or destinations | One of each |
| `a file target needs a template` | `value` with `file` | Use a template, or a `github` destination |
| `two targets are named` / `same destination as another` | Duplicate | Rename, or remove one |
| `origin isn't a github.com repository` | `github` target but origin is elsewhere or missing | Fix `origin`, or drop the `github` targets |
| `isn't a valid GitHub secret name` | Bad `secret` | Letters, digits and `_`; not `GITHUB_...` |
| `item view ... failed` / `returned an empty value` | Wrong reference, missing item, or the token lacks access to the vault | Check the item exists and the token has viewer access to its vault |
| `login failed` | Bad or expired token | Person creates a fresh token |
| `gh secret set ... failed` | `gh` missing, logged out, or lacks permission | `gh auth status`; needs admin or secrets write on the repo |
