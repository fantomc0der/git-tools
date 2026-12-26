# Name: enhance-git
# Description: Helper behaviors like tab completion for git with PowerShell terminals

# Local + remote branch names (short form, e.g. "main" or "origin/main") matching the given prefix.
# $GitArgs carries global options such as `-C <dir>` so the lookup runs against the same repository.
$script:EG_GetBranches = {
    param([string]$WordToComplete, [string[]]$GitArgs = @())
    $refs = git @GitArgs for-each-ref --format='%(refname)' refs/heads/ refs/remotes/ 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $refs) { return @() }
    $refs |
        Where-Object { $_ -notmatch '/HEAD$' } |
        ForEach-Object { $_ -replace '^refs/(heads|remotes)/', '' } |
        Where-Object { $_ -like "$WordToComplete*" } |
        Sort-Object -Unique
}

# Parsed `git worktree list --porcelain`: one object per worktree, main worktree first
$script:EG_GetWorktrees = {
    param([string[]]$GitArgs = @())
    $lines = git @GitArgs worktree list --porcelain 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $lines) { return @() }
    $items = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $lines) {
        if ($line -like 'worktree *') {
            $current = [pscustomobject]@{
                Path = $line.Substring(9); Branch = ''; Locked = $false; Main = ($items.Count -eq 0)
            }
            $items.Add($current)
        }
        elseif ($null -eq $current) { continue }
        elseif ($line -like 'branch *') { $current.Branch = $line.Substring(7) -replace '^refs/heads/', '' }
        elseif ($line -eq 'detached')  { $current.Branch = '(detached)' }
        elseif ($line -eq 'bare')      { $current.Branch = '(bare)' }
        elseif ($line -like 'locked*') { $current.Locked = $true }
    }
    $items
}

# Worktrees whose full path starts with the typed text, or whose leaf folder or branch contains it
$script:EG_CompleteWorktreePaths = {
    param([string]$WordToComplete, [string[]]$GitArgs = @(), [scriptblock]$Filter = { $true })
    $word = $WordToComplete.Trim("'", '"').Replace('\', '/')
    $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
    & $script:EG_GetWorktrees $GitArgs |
        Where-Object $Filter |
        Where-Object {
            $_.Path.StartsWith($word, $ignoreCase) -or
            [System.IO.Path]::GetFileName($_.Path).IndexOf($word, $ignoreCase) -ge 0 -or
            $_.Branch.IndexOf($word, $ignoreCase) -ge 0
        } |
        ForEach-Object {
            $text = $_.Path
            if ($text -match '[\s''"`$(){};&|,<>@#]') { $text = "'" + $text.Replace("'", "''") + "'" }
            # CompletionResult rejects an empty tooltip, so fall back to the path
            $tip = if ($_.Branch) { $_.Branch } else { $_.Path }
            if ($_.Locked) { $tip = "$tip [locked]" }
            [System.Management.Automation.CompletionResult]::new($text, $_.Path, 'ParameterValue', $tip)
        }
}

$script:EG_WorktreeSubcommands = [ordered]@{
    add    = 'Create a worktree and check out a branch or commit into it'
    list   = 'List the worktrees of this repository'
    lock   = 'Protect a worktree from being pruned, moved or removed'
    move   = 'Move a worktree to a new location'
    prune  = 'Clean up records of worktrees whose folders are gone'
    remove = 'Remove a worktree'
    repair = 'Fix worktree links after a folder was moved by hand'
    unlock = 'Unlock a locked worktree'
}
$script:EG_WorktreeOptions = @{
    add    = @('-b', '-B', '--detach', '--checkout', '--no-checkout', '--force', '--guess-remote',
               '--no-guess-remote', '--lock', '--orphan', '--quiet', '--reason', '--relative-paths',
               '--no-relative-paths', '--track', '--no-track')
    list   = @('--porcelain', '--verbose', '--expire', '-z')
    lock   = @('--reason')
    move   = @('--force', '--relative-paths', '--no-relative-paths')
    prune  = @('--dry-run', '--verbose', '--expire')
    remove = @('--force')
    repair = @('--relative-paths', '--no-relative-paths')
    unlock = @()
}
# Options that consume the following token as their value
$script:EG_WorktreeValueOptions = @('-b', '-B', '--reason', '--expire')
# Which worktrees each subcommand makes sense for
$script:EG_WorktreeFilters = @{
    remove = { -not $_.Main }
    move   = { -not $_.Main }
    lock   = { -not $_.Main -and -not $_.Locked }
    unlock = { $_.Locked }
    repair = { $true }
}

# Completes the word after `git worktree`. $Prior holds the words already typed after `worktree`.
# Returning nothing lets PowerShell fall back to its default file and folder completion.
$script:EG_CompleteWorktree = {
    param([string]$WordToComplete, [string[]]$Prior = @(), [string[]]$GitArgs = @())
    $newResult = {
        param($Text, $Tip)
        [System.Management.Automation.CompletionResult]::new($Text, $Text, 'ParameterValue', $Tip)
    }

    if ($Prior.Count -eq 0) {
        return $script:EG_WorktreeSubcommands.Keys | Where-Object { $_ -like "$WordToComplete*" } |
            ForEach-Object { & $newResult $_ $script:EG_WorktreeSubcommands[$_] }
    }

    $sub = $Prior[0]
    if (-not $script:EG_WorktreeSubcommands.Contains($sub)) { return }

    # Count positional arguments already given, skipping options and their values
    $position = 0
    $valueOption = $null
    $optionsEnded = $false
    foreach ($token in ($Prior | Select-Object -Skip 1)) {
        if ($valueOption) { $valueOption = $null; continue }
        if ($optionsEnded -or $token -notlike '-*') { $position++; continue }
        if ($token -eq '--') { $optionsEnded = $true; continue }
        if ($token -in $script:EG_WorktreeValueOptions) { $valueOption = $token }
    }

    if ($valueOption) {
        # -B resets a branch that may already exist; the other option values are free text
        if ($valueOption -ceq '-B') {
            return & $script:EG_GetBranches $WordToComplete $GitArgs | ForEach-Object { & $newResult $_ $_ }
        }
        return
    }

    if (-not $optionsEnded -and $WordToComplete -like '-*') {
        return $script:EG_WorktreeOptions[$sub] | Where-Object { $_ -like "$WordToComplete*" } |
            ForEach-Object { & $newResult $_ $_ }
    }

    if ($sub -eq 'add') {
        # `add <path> [<commit-ish>]`: the path is left to file completion
        if ($position -eq 1) {
            & $script:EG_GetBranches $WordToComplete $GitArgs | ForEach-Object { & $newResult $_ $_ }
        }
        return
    }

    # repair accepts any number of worktrees, the others only as their first argument
    $filter = $script:EG_WorktreeFilters[$sub]
    if ($filter -and ($position -eq 0 -or $sub -eq 'repair')) {
        & $script:EG_CompleteWorktreePaths $WordToComplete $GitArgs $filter
    }
}

# Complete branch names for git commands where a branch argument is the common case
$script:EG_BranchCommands = @('switch', 'checkout', 'branch', 'rebase', 'merge')
# Global git options that consume the following token as their value
$script:EG_GlobalValueOptions = @('-C', '-c', '--git-dir', '--work-tree', '--namespace', '--config-env',
                                  '--attr-source')
$script:EG_GitCompleter = {
    param($wordToComplete, $commandAst, $cursorPosition)
    # The git calls below must not change the exit code that the prompt and the next command see
    $exitCode = $global:LASTEXITCODE
    try {
        # Words before the one being completed. Anything right of the cursor is ignored, so
        # completion also works when editing the middle of a command line.
        $prior = @($commandAst.CommandElements |
            Where-Object { $_.Extent.StartOffset -lt $cursorPosition } |
            Select-Object -Skip 1 |
            ForEach-Object { $_.Extent.Text })
        if ($wordToComplete -ne '' -and $prior.Count -gt 0) { $prior = @($prior | Select-Object -SkipLast 1) }

        # Find the git subcommand, stepping over global options. The ones that take a value, such as
        # `-C <dir>`, are passed on to the git calls made here.
        $gitArgs = @()
        $i = 0
        while ($i -lt $prior.Count -and $prior[$i] -like '-*') {
            if ($prior[$i] -in $script:EG_GlobalValueOptions) {
                if ($i + 1 -ge $prior.Count) { return }  # current word is that option's value
                $gitArgs += $prior[$i], $prior[$i + 1].Trim("'", '"')
                $i++
            }
            $i++
        }

        if ($i -ge $prior.Count) {
            # Current word is the subcommand itself
            if ($wordToComplete -ne '' -and 'worktree'.StartsWith($wordToComplete)) {
                return [System.Management.Automation.CompletionResult]::new(
                    'worktree', 'worktree', 'ParameterValue', 'Manage multiple working trees')
            }
            return
        }

        if ($prior[$i] -eq 'worktree') {
            $afterWorktree = @($prior | Select-Object -Skip ($i + 1))
            return & $script:EG_CompleteWorktree $wordToComplete $afterWorktree $gitArgs
        }

        if (-not ($prior | Where-Object { $_ -in $script:EG_BranchCommands })) { return }

        & $script:EG_GetBranches $wordToComplete $gitArgs | ForEach-Object {
            [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)
        }
    }
    finally {
        $global:LASTEXITCODE = $exitCode
    }
}
Register-ArgumentCompleter -CommandName git -Native -ScriptBlock $script:EG_GitCompleter
