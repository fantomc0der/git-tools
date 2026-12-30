# repo-secrets (sync GitHub Actions secrets across repos)

[`set-repo-secrets.ps1`](set-repo-secrets.ps1) writes the shared GitHub Actions repository secrets to every repo that needs them, so rotating a key is one command instead of a trip through each repo's settings page.

It manages these secrets:

| Secret | Parameter | Expected prefix |
|---|---|---|
| `ANTHROPIC_API_KEY` | `-AnthropicApiKey` | `sk-ant-api` |
| `CLAUDE_CODE_OAUTH_TOKEN` | `-ClaudeCodeOAuthToken` | `sk-ant-oat` |
| `PR_AUTOMATION_PAT` | `-PrAutomationPat` | `ghp_` or `github_pat_` |

`ANTHROPIC_API_KEY` and `CLAUDE_CODE_OAUTH_TOKEN` are alternative ways to authenticate Claude, and a repo normally needs only one of them:

- `ANTHROPIC_API_KEY` is a Claude Console API key. Usage is billed separately, pay as you go.
- `CLAUDE_CODE_OAUTH_TOKEN` is a long-lived token tied to a Claude subscription (Pro, Max, Team or Enterprise), so usage counts against the subscription instead of a separate bill. Generate one by running `claude setup-token` with Claude Code installed.

The script only writes secrets. Each repo's workflows must also read the one you set, for example `claude_code_oauth_token: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}` on `anthropics/claude-code-action` in place of `anthropic_api_key`.

By default it targets these repos, owned by whichever account `gh` is logged in as: `ampline`, `claude-blackbox`, `claude-plugin-roundup`, `claude-plugin-cruise`, `lvx-esp32`, `livejournal-backup`.

---

## Prerequisites

- PowerShell 5.1 or PowerShell 7+
- The [GitHub CLI](https://cli.github.com) (`gh`) on `PATH`, logged in (`gh auth login`) with a token that can write secrets on the target repos (the `repo` scope for a classic token)

---

## Usage

Run it with no secret parameters to be prompted for each value. Input is hidden, and leaving a prompt blank skips that secret:

```powershell
.\set-repo-secrets.ps1
```

Or pass the values as parameters. Only the secrets you supply are written, so rotating one leaves the others untouched:

```powershell
.\set-repo-secrets.ps1 -AnthropicApiKey $newKey
.\set-repo-secrets.ps1 -ClaudeCodeOAuthToken $newToken
.\set-repo-secrets.ps1 -AnthropicApiKey $newKey -PrAutomationPat $newPat
```

Preview what would change without writing anything:

```powershell
.\set-repo-secrets.ps1 -AnthropicApiKey $newKey -WhatIf
```

Target a different set of repos, as bare names or `OWNER/REPO`:

```powershell
.\set-repo-secrets.ps1 -PrAutomationPat $newPat -Repos ampline, someone/other-repo
```

A value typed directly on the command line can end up in your PowerShell history file. Prefer the prompt, or load the value into a variable first, for example with `$newKey = Read-Host -AsSecureString` or `$newKey = Get-Clipboard`.

---

## Options

| Parameter | Description |
|---|---|
| `-AnthropicApiKey <value>` | New value for `ANTHROPIC_API_KEY`. Accepts a string or a `SecureString`. |
| `-ClaudeCodeOAuthToken <value>` | New value for `CLAUDE_CODE_OAUTH_TOKEN`, from `claude setup-token`. Accepts a string or a `SecureString`. |
| `-PrAutomationPat <value>` | New value for `PR_AUTOMATION_PAT`. Accepts a string or a `SecureString`. |
| `-Repos <names>` | Repos to update, as bare names or `OWNER/REPO`. Defaults to the list above. |
| `-Owner <name>` | Owner applied to bare repo names. Defaults to the account `gh` is logged in as. |
| `-SkipFormatCheck` | Skip the prefix check described below. |
| `-WhatIf` | Show which secrets would be set on which repos without changing anything. |

---

## Behavior

- Values are piped to `gh secret set` over stdin, so they never appear on a command line or in the process list. `gh` encrypts them locally before upload.
- Surrounding whitespace is trimmed from each value, which covers the stray newline that often comes along with a pasted key.
- Before anything is written, each value is checked against the prefix expected for its secret. This catches values being swapped (including an OAuth token pasted as the API key, or the reverse), which would otherwise break the workflows in every repo at once. Pass `-SkipFormatCheck` if a legitimate value uses a different prefix.
- Every repo is attempted even when an earlier one fails. Failures are listed at the end and the script exits with code 1.

To change the default repos or add another shared secret, edit the `-Repos` default and the `$SecretSpecs` table near the top of the script (a new secret also needs a matching parameter).

---

## Troubleshooting

### "failed to fetch public key: HTTP 404"

The repo does not exist under that owner, or the `gh` token cannot see it. Check the name, pass `-Owner` or the full `OWNER/REPO`, and confirm the active account with `gh auth status`.

### "HTTP 403" when setting a secret

The `gh` token lacks permission to write secrets on that repo. A classic token needs the `repo` scope; a fine-grained token needs read and write access to **Secrets** on each target repo.

### Confirming the update

GitHub never returns secret values, but the update time shows that the write landed:

```powershell
gh secret list --repo <owner>/<repo>
```
