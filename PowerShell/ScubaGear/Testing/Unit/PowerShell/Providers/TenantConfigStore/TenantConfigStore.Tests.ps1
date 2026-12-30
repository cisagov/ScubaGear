$StorePath = Join-Path -Path $PSScriptRoot -ChildPath '../../../../../Modules/Providers/ProviderHelpers/TenantConfigStore.psm1'
Import-Module $StorePath -Force

Describe -Tag 'TenantConfigStore' -Name 'Shared tenant configuration' {
    BeforeEach {
        Reset-TenantConfigStore
    }

    It 'Fetches a dataset once when two providers request it' {
        $script:FetchCount = 0
        $Fetch = {
            $script:FetchCount++
            [pscustomobject]@{ Policies = @('Copilot DLP'); Rules = @('Block sensitive') }
        }

        $SecuritySuite = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch
        Confirm-TenantConfigDatasetPublished -Name 'PurviewDlpCompliance'
        $AIBaseline = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch

        $script:FetchCount | Should -Be 1
        $SecuritySuite.FromCache | Should -BeFalse
        $SecuritySuite.PublishJson | Should -BeTrue
        $AIBaseline.FromCache | Should -BeTrue
        $AIBaseline.PublishJson | Should -BeFalse
        $AIBaseline.Value.Policies | Should -Be $SecuritySuite.Value.Policies
    }

    It 'Hands publish duty to the next caller when the first provider does not confirm' {
        $script:FetchCount = 0
        $Fetch = {
            $script:FetchCount++
            [pscustomobject]@{ Policies = @('Copilot DLP') }
        }

        $SecuritySuite = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch
        # The first provider fetched the dataset, then failed before its JSON was kept.
        $AIBaseline = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch

        $script:FetchCount | Should -Be 1
        $SecuritySuite.PublishJson | Should -BeTrue
        $AIBaseline.FromCache | Should -BeTrue
        $AIBaseline.PublishJson | Should -BeTrue
        $AIBaseline.Value.Policies | Should -Be $SecuritySuite.Value.Policies
    }

    It 'Keeps distinct datasets independent' {
        $script:DlpFetches = 0
        $script:AlertFetches = 0

        $Dlp = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch { $script:DlpFetches++; 'dlp' }
        $Alerts = Get-TenantConfigDataset -Name 'ProtectionAlerts' -Fetch { $script:AlertFetches++; 'alerts' }
        $null = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch { $script:DlpFetches++; 'dlp-again' }

        $Dlp.Value | Should -Be 'dlp'
        $Alerts.Value | Should -Be 'alerts'
        $script:DlpFetches | Should -Be 1
        $script:AlertFetches | Should -Be 1
    }

    It 'Does not repeat a fetch that failed' {
        $script:FetchCount = 0
        $Fetch = {
            $script:FetchCount++
            throw 'Compliance endpoint returned 403'
        }

        { Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch } | Should -Throw '*403*'
        { Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch } | Should -Throw '*403*'
        $script:FetchCount | Should -Be 1
    }

    It 'Throws the failed command names to a later caller' {
        $script:FetchCount = 0
        $Fetch = {
            $script:FetchCount++
            throw 'Compliance endpoint returned 403'
        }
        $Commands = @('Get-DlpCompliancePolicy', 'Get-DlpComplianceRule')

        { Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -CommandNames $Commands -Fetch $Fetch } |
            Should -Throw '*403*'

        $Caught = $null
        try {
            Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch
        }
        catch {
            $Caught = $_
        }

        $Caught | Should -Not -BeNullOrEmpty
        @($Caught.Exception.Data['FailedCommands']) | Should -Be $Commands
        $script:FetchCount | Should -Be 1
    }

    It 'Rejects a second request while the first fetch is still running' {
        $script:FetchCount = 0
        $Fetch = {
            $script:FetchCount++
            Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch {
                $script:FetchCount++
                'nested'
            }
        }

        { Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch } |
            Should -Throw '*requested again while its fetch was still running*'
        $script:FetchCount | Should -Be 1
    }

    It 'Caches a swallowed fetch failure when the caller marks the dataset failed' {
        $script:FetchCount = 0
        $Fetch = {
            $script:FetchCount++
            # Invoke-ComplianceTrackedCommand catches a 403 and returns an empty result.
            $Policies = @()
            Set-TenantConfigDatasetFailure -Name 'PurviewDlpCompliance' -FailedCommands @('Get-DlpCompliancePolicy') -Message 'Compliance endpoint returned 403'
            return $Policies
        }

        { Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -CommandNames @('Get-DlpCompliancePolicy') -Fetch $Fetch } |
            Should -Throw '*403*'

        $Caught = $null
        try {
            Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch
        }
        catch {
            $Caught = $_
        }

        $Caught | Should -Not -BeNullOrEmpty
        @($Caught.Exception.Data['FailedCommands']) | Should -Be @('Get-DlpCompliancePolicy')
        $script:FetchCount | Should -Be 1
    }

    It 'Drops cached tenant data when the run store is reset' {
        $script:FetchCount = 0
        $Fetch = { $script:FetchCount++; 'first-tenant' }

        $FirstRun = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch
        Reset-TenantConfigStore
        $SecondRun = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch

        $FirstRun.Value | Should -Be 'first-tenant'
        $SecondRun.FromCache | Should -BeFalse
        $SecondRun.PublishJson | Should -BeTrue
        $script:FetchCount | Should -Be 2
    }
}

AfterAll {
    Reset-TenantConfigStore
    Remove-Module TenantConfigStore -Force -ErrorAction SilentlyContinue
}
