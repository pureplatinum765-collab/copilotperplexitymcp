# Setup-AI-Workbench.ps1
#
# Paste-once Windows bootstrap for a solo-founder AI workbench.
# Idempotent and non-destructive: re-runnable, never overwrites existing
# Claude Desktop config (always backs up + merges), never deletes files.
#
# What it does:
#   1. winget-installs Node.js LTS, Ollama, Git, GitHub CLI (skips if present)
#   2. Pulls a small Ollama model (llama3.2:3b) for offline / private work
#   3. Builds the Tidy3 3-bin file system at $Root with a Desktop drop-shortcut
#   4. Wires Claude Desktop with the four MCP servers that pay off daily:
#        filesystem, memory, sequential-thinking, github (optional, needs PAT)
#      plus optional brave-search if you have a key
#
# What it deliberately skips (you can add later):
#   - The StackOne/Perplexity bridge in this repo — needs stdio support first
#   - 1Password Connect, Cloudflare tunnels — only matter when you go public
#
# Secrets stay on your machine: every token prompt uses Read-Host
# -AsSecureString and is zero'd from unmanaged memory after use.

[CmdletBinding()]
param(
    [string]$Root = (Join-Path $HOME 'Life'),
    [string]$OllamaModel = 'llama3.2:3b',
    [switch]$SkipInstall,
    [switch]$SkipOllama,
    [switch]$SkipTidy3,
    [switch]$SkipClaude,
    # Print what WOULD change to claude_desktop_config.json and skip every
    # mutation: no winget, no ollama pull, no folder creation, no config
    # write, no Claude Desktop restart. Token prompts are skipped too —
    # placeholder strings appear in the printed diff instead.
    [switch]$DryRun,
    # Used by Pester tests + scripted automation. When set, pre-fills answers
    # to the interactive prompts: 'tavily' | 'brave' | 'skip' for web search,
    # 'y' | 'n' for the bridge prompt.
    [ValidateSet('tavily', 'brave', 'skip')]
    [string]$SearchChoice,
    [ValidateSet('y', 'n')]
    [string]$BridgeChoice
)

Set-ExecutionPolicy Bypass -Scope Process -Force
$ErrorActionPreference = 'Stop'

function Write-Section($t) {
    Write-Host ''
    Write-Host "=== $t ===" -ForegroundColor Cyan
}
function Step($msg) { Write-Host "  $msg" -ForegroundColor Green }
function Skip($msg) { Write-Host "  $msg" -ForegroundColor DarkGray }
function Note($msg) { Write-Host "  $msg" -ForegroundColor Yellow }

function Has-Command($n) { return [bool](Get-Command $n -ErrorAction SilentlyContinue) }

function Read-Secret($prompt) {
    # DryRun never asks for real secrets. Tests + automation can drive the
    # script end-to-end without prompting; the printed config diff shows
    # placeholders where real values would go.
    if ($DryRun) { return 'DRYRUN_PLACEHOLDER_NOT_A_REAL_TOKEN' }
    $secure = Read-Host -AsSecureString $prompt
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) | Out-Null
    }
}

# UTF-8 without BOM. PS 5.1's Set-Content -Encoding utf8 emits a BOM which
# some JSON parsers reject.
function Write-JsonUtf8NoBom($path, $content) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($path, $content, $enc)
}

# ---------------------------------------------------------------------------
Write-Section 'Preflight'
if (-not (Has-Command winget)) {
    Write-Host "winget not found. Update Windows or install 'App Installer' from Microsoft Store, then re-run." -ForegroundColor Red
    exit 1
}
Step 'winget available'
$psVer = "$($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)"
Step "PowerShell $psVer"

# ---------------------------------------------------------------------------
if (-not $SkipInstall) {
    Write-Section 'Step 1/4 — Install tools (skip with -SkipInstall)'

    $packages = @(
        @{ Id = 'OpenJS.NodeJS.LTS'; Cmd = 'node';   Name = 'Node.js LTS' },
        @{ Id = 'Ollama.Ollama';     Cmd = 'ollama'; Name = 'Ollama'      },
        @{ Id = 'Git.Git';           Cmd = 'git';    Name = 'Git'         },
        @{ Id = 'GitHub.cli';        Cmd = 'gh';     Name = 'GitHub CLI'  }
    )
    foreach ($pkg in $packages) {
        if (Has-Command $pkg.Cmd) {
            Skip "already installed: $($pkg.Name)"
        } elseif ($DryRun) {
            Skip "[DryRun] would install: $($pkg.Name)"
        } else {
            Note "installing $($pkg.Name)..."
            & winget install --id $pkg.Id --accept-source-agreements --accept-package-agreements --silent | Out-Host
        }
    }
    Step 'installs done'
    Note 'If anything was newly installed, you may need a fresh shell for PATH updates to take effect.'
}

# ---------------------------------------------------------------------------
if (-not $SkipOllama) {
    Write-Section "Step 2/4 — Ollama model: $OllamaModel (skip with -SkipOllama)"

    if (-not (Has-Command ollama)) {
        Note 'ollama not on PATH yet. Open a fresh PowerShell window and re-run with -SkipInstall -SkipTidy3 -SkipClaude.'
    } else {
        $modelRoot = $OllamaModel.Split(':')[0]
        $existing = & ollama list 2>$null | Select-String -Pattern $modelRoot
        if ($existing) {
            Skip "$OllamaModel already pulled"
        } elseif ($DryRun) {
            Skip "[DryRun] would pull $OllamaModel"
        } else {
            Note "pulling $OllamaModel (a few minutes, ~2GB)..."
            & ollama pull $OllamaModel
            Step "pulled $OllamaModel"
        }
    }
}

# ---------------------------------------------------------------------------
if (-not $SkipTidy3) {
    Write-Section "Step 3/4 — Tidy3 file system at $Root"

    $bins = [ordered]@{
        Inbox   = Join-Path $Root '1 INBOX'
        Daily   = Join-Path $Root '2 DAILY'
        Archive = Join-Path $Root '3 ARCHIVE'
    }
    foreach ($name in $bins.Keys) {
        $p = $bins[$name]
        if (Test-Path $p) { Skip "exists  $p" }
        elseif ($DryRun) { Skip "[DryRun] would create $p" }
        else { New-Item -ItemType Directory -Path $p -Force | Out-Null; Step "created $p" }
    }

    $year = (Get-Date).Year.ToString()
    $yearPath = Join-Path $bins.Archive $year
    if (-not (Test-Path $yearPath)) {
        if ($DryRun) { Skip "[DryRun] would create $yearPath" }
        else { New-Item -ItemType Directory -Path $yearPath -Force | Out-Null; Step "created $yearPath" }
    }

    foreach ($sub in @('Money','Health','Home','Important Docs')) {
        $sp = Join-Path $bins.Daily $sub
        if (Test-Path $sp) { continue }
        if ($DryRun) { Skip "[DryRun] would create $sp" }
        else { New-Item -ItemType Directory -Path $sp -Force | Out-Null; Step "created $sp" }
    }

    $readmes = @{
        Inbox   = "THIS IS THE DUMP ZONE.`r`n`r`nDrop anything here. No sorting, no thinking. The only rule is: don't lose it.`r`n`r`nOnce a week, clear it in one pass:`r`n  - stuff you actually use      -> ..\2 DAILY`r`n  - keep but won't touch soon   -> ..\3 ARCHIVE\<year>`r`n  - junk                        -> Recycle Bin`r`n"
        Daily   = "YOUR PRACTICAL LIFE LIVES HERE.`r`n`r`nMoney, health, home, important docs - things you might need this year.`r`nKeep it shallow. Add folders only when you have something to put in them right now.`r`nIf you haven't opened something in a year, move it to 3 ARCHIVE.`r`n"
        Archive = "KEEP-BUT-FORGET.`r`n`r`nDrop into the current year folder. Don't organize. When you need something, search.`r`nOtherwise, forget it exists. That's allowed.`r`n"
    }
    foreach ($name in $bins.Keys) {
        $rp = Join-Path $bins[$name] '_READ ME.txt'
        if (Test-Path $rp) { Skip "kept    $rp (your edits are safe)" }
        elseif ($DryRun) { Skip "[DryRun] would write $rp" }
        else {
            $enc = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::WriteAllText($rp, $readmes[$name], $enc)
            Step "wrote   $rp"
        }
    }

    # Desktop drop-shortcut for friction-free capture.
    try {
        $desktop = [Environment]::GetFolderPath('Desktop')
        $lnkPath = Join-Path $desktop 'DROP FILES HERE (Inbox).lnk'
        if (Test-Path $lnkPath) { Skip "exists  $lnkPath" }
        elseif ($DryRun) { Skip "[DryRun] would create Desktop shortcut: $lnkPath" }
        else {
            $ws = New-Object -ComObject WScript.Shell
            $lnk = $ws.CreateShortcut($lnkPath)
            $lnk.TargetPath = $bins.Inbox
            $lnk.Description = 'Drag anything here. Sort it later.'
            $lnk.Save()
            Step 'created Desktop shortcut: DROP FILES HERE (Inbox)'
        }
    } catch {
        Skip "skipped Desktop shortcut ($($_.Exception.Message))"
    }
}

# ---------------------------------------------------------------------------
if (-not $SkipClaude) {
    Write-Section 'Step 4/4 — Wire Claude Desktop MCP servers'

    # Allow tests to point at a temp file instead of touching the real config.
    $configFile = if ($env:MCP_CLAUDE_CONFIG_PATH) {
        $env:MCP_CLAUDE_CONFIG_PATH
    } else {
        Join-Path $env:APPDATA 'Claude\claude_desktop_config.json'
    }
    $configDir = Split-Path -Parent $configFile
    if (-not (Test-Path $configDir)) {
        if ($DryRun) { Skip "[DryRun] would create $configDir" }
        else { New-Item -ItemType Directory -Path $configDir | Out-Null }
    }

    # Load existing config (or initialize). Refuses to proceed on malformed JSON.
    $config = $null
    if (Test-Path $configFile) {
        $raw = Get-Content -Raw -Path $configFile -ErrorAction SilentlyContinue
        if ($raw -and $raw.Trim()) {
            try { $config = $raw | ConvertFrom-Json }
            catch {
                Write-Host "Existing claude_desktop_config.json is not valid JSON." -ForegroundColor Red
                Write-Host "  $($_.Exception.Message)" -ForegroundColor Yellow
                Write-Host "Fix or move it, then re-run. Aborting before any write." -ForegroundColor Yellow
                exit 1
            }
        }
        if (-not $DryRun) {
            $backup = "$configFile.bak.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
            Copy-Item $configFile $backup
            Skip "backup: $backup"
        } else {
            Skip "[DryRun] would back up to $configFile.bak.<timestamp>"
        }
    }
    if (-not $config) { $config = New-Object PSObject }
    if (-not ($config.PSObject.Properties.Name -contains 'mcpServers')) {
        $config | Add-Member -NotePropertyName 'mcpServers' -NotePropertyValue (New-Object PSObject)
    }

    # filesystem: Documents + your Tidy3 root
    $fsPaths = @((Join-Path $env:USERPROFILE 'Documents'), $Root) |
        Where-Object { Test-Path $_ }
    $fsEntry = [PSCustomObject]@{
        command = 'npx'
        args    = @('-y', '@modelcontextprotocol/server-filesystem') + $fsPaths
    }
    $config.mcpServers | Add-Member -NotePropertyName 'filesystem' -NotePropertyValue $fsEntry -Force
    Step "wired filesystem ($($fsPaths -join ' + '))"

    # memory: persistent knowledge graph across chats
    $memEntry = [PSCustomObject]@{
        command = 'npx'
        args    = @('-y', '@modelcontextprotocol/server-memory')
    }
    $config.mcpServers | Add-Member -NotePropertyName 'memory' -NotePropertyValue $memEntry -Force
    Step 'wired memory'

    # sequential-thinking: better reasoning for complex tasks
    $stEntry = [PSCustomObject]@{
        command = 'npx'
        args    = @('-y', '@modelcontextprotocol/server-sequential-thinking')
    }
    $config.mcpServers | Add-Member -NotePropertyName 'sequential-thinking' -NotePropertyValue $stEntry -Force
    Step 'wired sequential-thinking'

    # github (optional, standalone — separate from our bridge below)
    Write-Host ''
    # Skip the github MCP prompt entirely when any pre-filled answer was
    # passed in (tests / scripted runs). The bridge below covers most github
    # use cases, and the standalone github MCP is opt-in.
    $g = if ($SearchChoice -or $BridgeChoice) { 'n' }
         else { Read-Host "Wire standalone GitHub MCP? (needs a PAT - github.com/settings/tokens) [y/N]" }
    if ($g -eq 'y' -or $g -eq 'Y') {
        $pat = Read-Secret 'Paste GitHub PAT (ghp_... or github_pat_...)'
        if ($pat) {
            $ghEntry = [PSCustomObject]@{
                command = 'npx'
                args    = @('-y', '@modelcontextprotocol/server-github')
                env     = [PSCustomObject]@{ GITHUB_PERSONAL_ACCESS_TOKEN = $pat }
            }
            $config.mcpServers | Add-Member -NotePropertyName 'github' -NotePropertyValue $ghEntry -Force
            Step 'wired github'
            $pat = $null
        } else { Skip 'empty PAT, skipped github' }
    } else { Skip 'skipped github (re-run later to add)' }

    # Web search MCP — Tavily by default. Brave's "free" tier now requires
    # a credit card on file; Tavily gives you 1000 free searches/month with
    # just an email signup (no card). Skip with Enter.
    Write-Host ''
    Write-Host "Web search options:" -ForegroundColor DarkGray
    Write-Host "  - Tavily:  free tier, email signup only, no card  -> https://tavily.com" -ForegroundColor DarkGray
    Write-Host "  - Brave:   needs card on file even for free tier  -> brave.com/search/api" -ForegroundColor DarkGray
    Write-Host "  - skip:    re-run this script later to add either" -ForegroundColor DarkGray
    $b = if ($SearchChoice) { $SearchChoice }
         else { Read-Host "Wire web search MCP? [tavily / brave / skip] (default: skip)" }
    switch -Regex ($b) {
        '^(t|tavily)$' {
            $tk = Read-Secret 'Paste Tavily API key (tvly-...)'
            if ($tk) {
                $tvEntry = [PSCustomObject]@{
                    command = 'npx'
                    args    = @('-y', 'tavily-mcp')
                    env     = [PSCustomObject]@{ TAVILY_API_KEY = $tk }
                }
                $config.mcpServers | Add-Member -NotePropertyName 'tavily' -NotePropertyValue $tvEntry -Force
                Step 'wired tavily'
                $tk = $null
            } else { Skip 'empty key, skipped tavily' }
        }
        '^(b|brave)$' {
            $bk = Read-Secret 'Paste Brave Search API key'
            if ($bk) {
                $bvEntry = [PSCustomObject]@{
                    command = 'npx'
                    args    = @('-y', '@modelcontextprotocol/server-brave-search')
                    env     = [PSCustomObject]@{ BRAVE_API_KEY = $bk }
                }
                $config.mcpServers | Add-Member -NotePropertyName 'brave-search' -NotePropertyValue $bvEntry -Force
                Step 'wired brave-search'
                $bk = $null
            } else { Skip 'empty key, skipped brave-search' }
        }
        default { Skip 'skipped web search (re-run later to add)' }
    }

    # Local bridge (this repo's stdio entry) — optional.
    Write-Host ''
    $useBridge = if ($BridgeChoice) { $BridgeChoice }
                 else { Read-Host "Wire the StackOne/GitHub bridge in this repo (dist/stdio.js) into Claude Desktop? [y/N]" }
    if ($useBridge -eq 'y' -or $useBridge -eq 'Y') {
        # Try to detect dist/stdio.js relative to this script's home.
        $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
        $stdioJs = Join-Path $scriptDir 'dist\stdio.js'
        $havePath = Test-Path $stdioJs
        if (-not $havePath -and -not $DryRun) {
            $stdioJs = Read-Host "dist\stdio.js not found at $stdioJs. Paste the absolute path"
            $havePath = Test-Path $stdioJs
        }
        if ($havePath -or $DryRun) {
            $bridgeEntry = [PSCustomObject]@{
                command = 'node'
                args    = @( if ($havePath) { (Resolve-Path $stdioJs).Path } else { $stdioJs } )
            }
            $pat = Read-Secret 'Paste GITHUB_TOKEN for the bridge (leave blank to skip)'
            if ($pat) {
                $bridgeEntry | Add-Member -NotePropertyName 'env' -NotePropertyValue ([PSCustomObject]@{ GITHUB_TOKEN = $pat })
                $pat = $null
            }
            $config.mcpServers | Add-Member -NotePropertyName 'stackone-github-bridge' -NotePropertyValue $bridgeEntry -Force
            Step "wired stackone-github-bridge ($stdioJs)"
        } else {
            Skip 'bridge stdio.js not found, skipped'
        }
    } else { Skip 'skipped bridge wiring (re-run later to add)' }

    $json = $config | ConvertTo-Json -Depth 10
    if ($DryRun) {
        Write-Host ''
        Write-Host "[DryRun] would write $configFile with:" -ForegroundColor Yellow
        Write-Host '---'
        Write-Host $json
        Write-Host '---'
    } else {
        Write-JsonUtf8NoBom -path $configFile -content $json
        Step "wrote $configFile"
    }
}

# ---------------------------------------------------------------------------
Write-Section 'Done'
Write-Host ''
Write-Host 'Your AI workbench:' -ForegroundColor Cyan
Write-Host "  Files:          $Root  (3-bin system, Desktop drop-shortcut)"
Write-Host "  Local LLM:      ollama run $OllamaModel"
Write-Host '  Claude Desktop: restart it; in a new chat, /mcp lists wired servers'
Write-Host ''
Write-Host 'Three things to try in a fresh Claude Desktop chat:' -ForegroundColor Yellow
Write-Host "  1. 'List what's in $Root\1 INBOX and tell me what's piling up.'"
Write-Host "  2. 'Remember: I'm working on the StackOne MCP bridge. Track it as active.'"
Write-Host "  3. 'Walk me through restructuring my month with sequential thinking.'"
Write-Host ''
Write-Host 'For private / offline / no-cloud work:' -ForegroundColor Yellow
Write-Host "  ollama run $OllamaModel"
Write-Host ''
Write-Host 'Weekly habit (this is what makes it work):' -ForegroundColor Yellow
Write-Host "  ask Claude: 'Triage my INBOX folder - oldest first - and suggest where each goes.'"
Write-Host ''
