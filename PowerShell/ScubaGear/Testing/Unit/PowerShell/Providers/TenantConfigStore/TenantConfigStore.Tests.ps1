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
        $AIBaseline = Get-TenantConfigDataset -Name 'PurviewDlpCompliance' -Fetch $Fetch

        $script:FetchCount | Should -Be 1
        $SecuritySuite.FromCache | Should -BeFalse
        $SecuritySuite.PublishJson | Should -BeTrue
        $AIBaseline.FromCache | Should -BeTrue
        $AIBaseline.PublishJson | Should -BeFalse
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
