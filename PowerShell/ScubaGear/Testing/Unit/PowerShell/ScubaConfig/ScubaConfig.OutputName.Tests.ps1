using module '..\..\..\..\Modules\ScubaConfig\ScubaConfig.psm1'

Describe 'ScubaConfig output name validation' {
    It 'accepts a typical output name for <PropertyName>' -TestCases @(
        @{ PropertyName = 'OutFolderName' }
        @{ PropertyName = 'OutProviderFileName' }
        @{ PropertyName = 'OutRegoFileName' }
        @{ PropertyName = 'OutReportName' }
        @{ PropertyName = 'OutJsonFileName' }
        @{ PropertyName = 'OutCsvFileName' }
        @{ PropertyName = 'OutActionPlanFileName' }
    ) {
        param($PropertyName)
        [ScubaConfig]::TestOutputName($PropertyName, 'my-results_2') | Should -BeTrue
    }

    It 'rejects <Value> for <PropertyName>' -TestCases @(
        @{ PropertyName = 'OutJsonFileName'; Value = '..\evil' }
        @{ PropertyName = 'OutJsonFileName'; Value = 'sub/name' }
        @{ PropertyName = 'OutJsonFileName'; Value = 'C:\evil' }
        @{ PropertyName = 'OutJsonFileName'; Value = 'results.json' }
        @{ PropertyName = 'OutFolderName'; Value = '..\evil' }
        @{ PropertyName = 'OutReportName'; Value = 'sub/name' }
        @{ PropertyName = 'OutActionPlanFileName'; Value = 'C:\evil' }
        @{ PropertyName = 'OutProviderFileName'; Value = '[]' }
        @{ PropertyName = 'OutRegoFileName'; Value = 'a b' }
    ) {
        param($PropertyName, $Value)
        $Message = $null
        try {
            [void][ScubaConfig]::TestOutputName($PropertyName, $Value)
        }
        catch {
            $Message = $_.Exception.Message
        }
        $Message | Should -BeLike "*is not a valid value for $PropertyName*"
    }

    It 'accepts exactly the values the configuration schema accepts for <Value>' -TestCases @(
        @{ Value = 'ScubaResults' }
        @{ Value = 'my-results_2' }
        @{ Value = 'report.html' }
        @{ Value = '..\evil' }
        @{ Value = 'sub/name' }
        @{ Value = 'C:\evil' }
        @{ Value = '[]' }
        @{ Value = 'a b' }
        @{ Value = '' }
    ) {
        param($Value)
        $Pattern = [ScubaConfig]::GetConfigSchema().properties.OutJsonFileName.pattern
        $SchemaAccepts = $Value -match $Pattern
        $ValidatorAccepts = try {
            [void][ScubaConfig]::TestOutputName('OutJsonFileName', $Value)
            $true
        }
        catch {
            $false
        }
        $ValidatorAccepts | Should -Be $SchemaAccepts
    }
}
