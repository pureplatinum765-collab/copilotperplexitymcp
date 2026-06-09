# Pester tests for Setup-AI-Workbench.ps1.
#
# Runs on Windows in CI (windows-latest). Skipped on non-Windows runners
# because the script targets PS 5.1 / Claude Desktop's Windows config path.
#
# Drives the script through -DryRun + -SearchChoice + -BridgeChoice so we
# can verify config shape without touching the user's real
# claude_desktop_config.json. The MCP_CLAUDE_CONFIG_PATH env var is used
# inside the script to redirect writes; we point it at a temp file here.
#
# Run locally:
#   Invoke-Pester .\tests\Setup-AI-Workbench.Tests.ps1 -Output Detailed

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Setup    = Join-Path $RepoRoot 'Setup-AI-Workbench.ps1'

    # Common args: skip every irreversible step in tests.
    function Invoke-Setup {
        param(
            [Parameter(Mandatory)] [string]$SearchChoice,
            [Parameter(Mandatory)] [string]$BridgeChoice,
            [string]$ConfigPath,
            [switch]$DryRun
        )
        $env:MCP_CLAUDE_CONFIG_PATH = $ConfigPath
        try {
            $args = @(
                '-File', $script:Setup,
                '-SkipInstall',
                '-SkipOllama',
                '-SkipTidy3',
                '-SearchChoice', $SearchChoice,
                '-BridgeChoice', $BridgeChoice
            )
            if ($DryRun) { $args += '-DryRun' }
            $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass @args 2>&1
            return @{
                ExitCode = $LASTEXITCODE
                Output   = $output -join "`n"
            }
        } finally {
            Remove-Item Env:MCP_CLAUDE_CONFIG_PATH -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Setup-AI-Workbench.ps1 -DryRun' {
    BeforeEach {
        $script:TempCfg = Join-Path $env:TEMP "claude-cfg-$([guid]::NewGuid()).json"
    }
    AfterEach {
        Remove-Item $script:TempCfg -ErrorAction SilentlyContinue
    }

    It 'never writes the config file in DryRun mode' {
        $result = Invoke-Setup -SearchChoice 'tavily' -BridgeChoice 'n' -ConfigPath $script:TempCfg -DryRun
        $result.ExitCode | Should -Be 0
        Test-Path $script:TempCfg | Should -BeFalse
    }

    It 'prints the would-write JSON containing the expected MCP servers (tavily branch)' {
        $result = Invoke-Setup -SearchChoice 'tavily' -BridgeChoice 'n' -ConfigPath $script:TempCfg -DryRun
        $result.Output | Should -Match '\[DryRun\] would write'
        $result.Output | Should -Match '"filesystem"'
        $result.Output | Should -Match '"memory"'
        $result.Output | Should -Match '"sequential-thinking"'
        $result.Output | Should -Match '"tavily"'
        $result.Output | Should -Match 'TAVILY_API_KEY'
        $result.Output | Should -Not -Match '"brave-search"'
        $result.Output | Should -Not -Match '"stackone-github-bridge"'
    }

    It 'wires brave on the brave branch and not on the others' {
        $result = Invoke-Setup -SearchChoice 'brave' -BridgeChoice 'n' -ConfigPath $script:TempCfg -DryRun
        $result.Output | Should -Match '"brave-search"'
        $result.Output | Should -Match 'BRAVE_API_KEY'
        $result.Output | Should -Not -Match '"tavily"'
    }

    It 'skips all web search MCPs on the skip branch' {
        $result = Invoke-Setup -SearchChoice 'skip' -BridgeChoice 'n' -ConfigPath $script:TempCfg -DryRun
        $result.Output | Should -Not -Match '"tavily"'
        $result.Output | Should -Not -Match '"brave-search"'
        $result.Output | Should -Not -Match '"BRAVE_API_KEY"'
        $result.Output | Should -Not -Match '"TAVILY_API_KEY"'
    }

    It 'wires the stackone-github-bridge when BridgeChoice = y' {
        $result = Invoke-Setup -SearchChoice 'skip' -BridgeChoice 'y' -ConfigPath $script:TempCfg -DryRun
        $result.Output | Should -Match '"stackone-github-bridge"'
        $result.Output | Should -Match 'stdio\.js'
    }
}

Describe 'Setup-AI-Workbench.ps1 idempotency (real writes)' {
    BeforeEach {
        $script:TempCfg = Join-Path $env:TEMP "claude-cfg-$([guid]::NewGuid()).json"
    }
    AfterEach {
        Remove-Item $script:TempCfg -ErrorAction SilentlyContinue
        # Clean up timestamped backups too
        Get-ChildItem -Path $env:TEMP -Filter "claude-cfg-*.json.bak.*" -ErrorAction SilentlyContinue |
            Remove-Item -ErrorAction SilentlyContinue
    }

    It 're-running does not duplicate the mcpServers entries' {
        # Two real runs with the same choices.
        $r1 = Invoke-Setup -SearchChoice 'tavily' -BridgeChoice 'n' -ConfigPath $script:TempCfg
        $r1.ExitCode | Should -Be 0
        Test-Path $script:TempCfg | Should -BeTrue

        $r2 = Invoke-Setup -SearchChoice 'tavily' -BridgeChoice 'n' -ConfigPath $script:TempCfg
        $r2.ExitCode | Should -Be 0

        $config = Get-Content -Raw -Path $script:TempCfg | ConvertFrom-Json
        $serverNames = $config.mcpServers.PSObject.Properties.Name

        # Each name should appear exactly once.
        ($serverNames | Where-Object { $_ -eq 'filesystem' }).Count          | Should -Be 1
        ($serverNames | Where-Object { $_ -eq 'memory' }).Count              | Should -Be 1
        ($serverNames | Where-Object { $_ -eq 'sequential-thinking' }).Count | Should -Be 1
        ($serverNames | Where-Object { $_ -eq 'tavily' }).Count              | Should -Be 1
    }

    It 'preserves prior timestamped backups across re-runs' {
        Invoke-Setup -SearchChoice 'tavily' -BridgeChoice 'n' -ConfigPath $script:TempCfg | Out-Null
        Start-Sleep -Seconds 1   # ensure timestamp differs
        Invoke-Setup -SearchChoice 'tavily' -BridgeChoice 'n' -ConfigPath $script:TempCfg | Out-Null

        $backupPattern = "$(Split-Path -Leaf $script:TempCfg).bak.*"
        $backups = Get-ChildItem -Path (Split-Path -Parent $script:TempCfg) -Filter $backupPattern
        # First run made nothing (no prior config to back up). Second run
        # backed up the first run's output. So we expect >= 1 backup.
        $backups.Count | Should -BeGreaterOrEqual 1
    }
}
