BeforeAll {
    $ModulesPath = Join-Path $PSScriptRoot '..\..\..\..\..\Modules'
    Import-Module (Join-Path $ModulesPath 'Providers\ProviderHelpers\CommandTracker.psm1') -Force
    Import-Module (Join-Path $ModulesPath 'Utility\ScubaLogging.psm1') -Function Initialize-ScubaLogging, Stop-ScubaLogging
}

Describe 'CommandTracker failure diagnostics' {
    BeforeEach {
        Initialize-ScubaLogging -LogPath $TestDrive -DisableAutoReport
    }

    AfterEach {
        Stop-ScubaLogging
    }

    It 'warns concisely while logging the error and stack trace and tracking the failure' {
        $Tracker = Get-CommandTracker
        $Result = & { $Tracker.TryCommand('Get-Item', @{ LiteralPath = (Join-Path $TestDrive 'missing-item') }) } 3>&1
        $Warning = @($Result | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
        $Warning.Count | Should -Be 1
        $Warning[0].Message | Should -Be "Provider command 'Get-Item' failed. See the debug log for details."
        @($Result | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] }).Count | Should -Be 0
        $Tracker.GetUnSuccessfulCommands() | Should -Contain 'Get-Item'
        $Tracker.GetSuccessfulCommands() | Should -Not -Contain 'Get-Item'

        $Log = Get-Content -LiteralPath (Get-ChildItem -LiteralPath $TestDrive -Filter 'ScubaGear-DebugLog-*.log' | Select-Object -Last 1).FullName -Raw
        $Log | Should -Match 'missing-item'
        $Log | Should -Match 'StackTrace'
        $Log | Should -Match 'TryCommand'
    }

    It 'logs failures when the warning is suppressed' {
        $Tracker = Get-CommandTracker
        $Result = & { $Tracker.TryCommand('Get-Item', @{ LiteralPath = (Join-Path $TestDrive 'suppressed-missing-item') }, $true) } 3>&1
        @($Result).Count | Should -Be 0
        $Tracker.GetUnSuccessfulCommands() | Should -Contain 'Get-Item'
        $Log = Get-Content -LiteralPath (Get-ChildItem -LiteralPath $TestDrive -Filter 'ScubaGear-DebugLog-*.log' | Select-Object -Last 1).FullName -Raw
        $Log | Should -Match 'suppressed-missing-item'
    }

    It 'identifies the underlying Exchange command in the warning and failure tracking' {
        $Tracker = Get-CommandTracker
        $Result = & { $Tracker.TryCommand('Invoke-EXORestMethod', @{ CmdletName = 'Get-RemoteDomain'; ApiEndpoint = ''; AccessToken = 'token' }) } 3>&1
        $Warning = @($Result | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
        $Warning.Count | Should -Be 1
        $Warning[0].Message | Should -Be "Provider command 'Get-RemoteDomain' failed. See the debug log for details."
        $Tracker.GetUnSuccessfulCommands() | Should -Contain 'Get-RemoteDomain'
        $Log = Get-Content -LiteralPath (Get-ChildItem -LiteralPath $TestDrive -Filter 'ScubaGear-DebugLog-*.log' | Select-Object -Last 1).FullName -Raw
        $Log | Should -Match 'Get-RemoteDomain'
        $Log | Should -Match 'StackTrace'
    }
}
