#Requires -Version 5.1
<#
.SYNOPSIS
    Sets the shared GitHub Actions repository secrets across a list of repos.

.DESCRIPTION
    Writes ANTHROPIC_API_KEY, CLAUDE_CODE_OAUTH_TOKEN and/or PR_AUTOMATION_PAT as Actions
    repository secrets on every repo in -Repos, using the GitHub CLI (gh secret set).

    ANTHROPIC_API_KEY and CLAUDE_CODE_OAUTH_TOKEN are two ways to authenticate Claude:
    the API key bills usage separately through the Claude Console, while the OAuth token
    (a long-lived token from 'claude setup-token') uses your Claude subscription.

    Only the secrets you supply are written, so rotating one leaves the others alone. Run
    the script with no secret parameters to be prompted for each value with hidden input,
    which keeps the values out of your shell history.

    Values are piped to gh over stdin and never appear on a command line. Every repo is
    attempted even if an earlier one fails, and the script exits with code 1 if any
    secret could not be set.

.PARAMETER AnthropicApiKey
    New value for the ANTHROPIC_API_KEY secret. Accepts a string or a SecureString.

.PARAMETER ClaudeCodeOAuthToken
    New value for the CLAUDE_CODE_OAUTH_TOKEN secret, a long-lived subscription token
    generated with 'claude setup-token'. Accepts a string or a SecureString.

.PARAMETER PrAutomationPat
    New value for the PR_AUTOMATION_PAT secret. Accepts a string or a SecureString.

.PARAMETER Repos
    Repos to update, as bare names or OWNER/REPO. Defaults to the repos that publish
    outputs and rely on these secrets.

.PARAMETER Owner
    Owner applied to bare repo names. Defaults to the account gh is logged in as.

.PARAMETER SkipFormatCheck
    Skip the check that each value starts with the prefix expected for its secret
    (sk-ant-api for the API key, sk-ant-oat for the OAuth token, ghp_ or github_pat_ for
    the PAT).

.EXAMPLE
    .\set-repo-secrets.ps1

    Prompts for each secret (leave any blank to skip it), then updates every default repo.

.EXAMPLE
    .\set-repo-secrets.ps1 -AnthropicApiKey $newKey

    Rotates only ANTHROPIC_API_KEY across the default repos.

.EXAMPLE
    .\set-repo-secrets.ps1 -ClaudeCodeOAuthToken $newToken

    Sets only CLAUDE_CODE_OAUTH_TOKEN, so the repos can use a Claude subscription instead
    of a separately billed API key.

.EXAMPLE
    .\set-repo-secrets.ps1 -PrAutomationPat $newPat -Repos ampline, someone/other-repo

.EXAMPLE
    .\set-repo-secrets.ps1 -AnthropicApiKey $newKey -WhatIf

    Shows which secrets would be set on which repos without changing anything.
#>
[CmdletBinding(SupportsShouldProcess, PositionalBinding = $false)]
param(
    [object]$AnthropicApiKey,
    [object]$ClaudeCodeOAuthToken,
    [object]$PrAutomationPat,
    [string[]]$Repos = @(
        'ampline'
        'claude-blackbox'
        'claude-plugin-roundup'
        'claude-plugin-cruise'
        'lvx-esp32'
        'livejournal-backup'
    ),
    [string]$Owner,
    [switch]$SkipFormatCheck
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SecretSpecs = @(
    @{ Name = 'ANTHROPIC_API_KEY';       Parameter = 'AnthropicApiKey';      Pattern = '^sk-ant-api';          Expected = 'sk-ant-api' }
    @{ Name = 'CLAUDE_CODE_OAUTH_TOKEN'; Parameter = 'ClaudeCodeOAuthToken'; Pattern = '^sk-ant-oat';          Expected = 'sk-ant-oat' }
    @{ Name = 'PR_AUTOMATION_PAT';       Parameter = 'PrAutomationPat';      Pattern = '^(ghp_|github_pat_)'; Expected = 'ghp_ or github_pat_' }
)

function Write-Step { param([string]$Message) Write-Host $Message -ForegroundColor Yellow }
function Write-Ok   { param([string]$Message) Write-Host "[OK] $Message" -ForegroundColor Green }
function Write-Fail { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info { param([string]$Message) Write-Host $Message -ForegroundColor Cyan }

function ConvertTo-PlainText {
    param([string]$ParameterName, $Value)
    if ($Value -is [securestring]) {
        return [System.Net.NetworkCredential]::new('', $Value).Password.Trim()
    }
    if ($Value -is [string]) { return $Value.Trim() }
    throw "-$ParameterName must be a string or a SecureString."
}

function Invoke-Gh {
    param([string[]]$Arguments, [string]$InputText)
    # Windows PowerShell turns redirected native stderr into terminating errors under
    # 'Stop', so relax it for the call and report failure through the exit code instead.
    $ErrorActionPreference = 'Continue'
    if ($PSBoundParameters.ContainsKey('InputText')) {
        $output = $InputText | & gh @Arguments 2>&1
    }
    else {
        $output = & gh @Arguments 2>&1
    }
    [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = (@($output) | ForEach-Object { "$_" }) -join "`n"
    }
}

Write-Info '====================================='
Write-Info 'Repository Secrets Sync'
Write-Info '====================================='
Write-Host ''

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw 'The GitHub CLI (gh) is not on PATH. Install it from https://cli.github.com and run: gh auth login'
}

# Collect the values to write, prompting only when none were passed as parameters
$promptForValues = -not ($SecretSpecs | Where-Object { $PSBoundParameters.ContainsKey($_.Parameter) })
$secrets = [ordered]@{}
foreach ($spec in $SecretSpecs) {
    if ($promptForValues) {
        $raw = Read-Host -AsSecureString -Prompt "$($spec.Name) (leave blank to skip)"
        if ($raw.Length -eq 0) { continue }
    }
    elseif ($PSBoundParameters.ContainsKey($spec.Parameter)) {
        $raw = $PSBoundParameters[$spec.Parameter]
    }
    else {
        continue
    }

    $value = ConvertTo-PlainText -ParameterName $spec.Parameter -Value $raw
    if ($value.Length -eq 0) {
        throw "The value for $($spec.Name) is empty."
    }
    if (-not $SkipFormatCheck -and $value -cnotmatch $spec.Pattern) {
        throw "The value for $($spec.Name) does not start with $($spec.Expected). Check that the values are not swapped, or pass -SkipFormatCheck to set it anyway."
    }
    $secrets[$spec.Name] = $value
}

if ($secrets.Count -eq 0) {
    throw 'No secret values were provided, so there is nothing to set.'
}

$login = Invoke-Gh -Arguments @('api', 'user', '--jq', '.login')
if ($login.ExitCode -ne 0) {
    throw "gh could not authenticate to GitHub. Run 'gh auth login' and try again.`n$($login.Output)"
}
if ([string]::IsNullOrWhiteSpace($Owner)) { $Owner = $login.Output.Trim() }

$targets = @(
    foreach ($repo in $Repos) {
        $name = $repo.Trim()
        if ($name -notmatch '^[\w.-]+(/[\w.-]+)?$') {
            throw "Invalid repo '$repo'. Use a repo name or OWNER/REPO."
        }
        if ($name.Contains('/')) { $name } else { "$Owner/$name" }
    }
) | Select-Object -Unique

Write-Step "Secrets: $($secrets.Keys -join ', ')"
Write-Step "Repos:   $(@($targets).Count)"

$failures = @()
$setCount = 0
foreach ($target in $targets) {
    Write-Host ''
    Write-Host $target
    foreach ($secretName in $secrets.Keys) {
        if (-not $PSCmdlet.ShouldProcess($target, "Set secret $secretName")) { continue }

        $result = Invoke-Gh -Arguments @('secret', 'set', $secretName, '--repo', $target, '--app', 'actions') -InputText $secrets[$secretName]
        if ($result.ExitCode -eq 0) {
            Write-Ok $secretName
            $setCount++
        }
        else {
            Write-Fail "${secretName}: $($result.Output)"
            $failures += "$target $secretName"
        }
    }
}

Write-Host ''
if ($failures.Count -gt 0) {
    Write-Fail "$($failures.Count) secret(s) could not be set:"
    $failures | ForEach-Object { Write-Host "  $_" }
    exit 1
}

if ($WhatIfPreference) {
    Write-Info 'Dry run only: no secrets were changed.'
}
else {
    Write-Ok "Set $setCount secret(s) across $(@($targets).Count) repo(s)."
}
