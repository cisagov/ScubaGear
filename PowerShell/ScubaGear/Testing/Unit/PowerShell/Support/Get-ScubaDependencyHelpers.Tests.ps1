Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../../../Modules/Support')

InModuleScope 'Support' {
    Describe "ScubaGear dependency helper functions" {
        BeforeAll {
            # Load the actual RequiredVersions.ps1 data for testing
            $RequiredVersionsPath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\..\..\RequiredVersions.ps1"
            if (Test-Path -Path $RequiredVersionsPath) {
                . $RequiredVersionsPath
                $script:RealModuleList = $ModuleList
            } else {
                throw "Could not find RequiredVersions.ps1 at expected path: $RequiredVersionsPath"
            }
        }

        Context "Get-ScubaRequiredModuleList" {
            It "Should return the list of required modules from RequiredVersions.ps1" {
                $result = Get-ScubaRequiredModuleList
                $result.Count | Should -Be $script:RealModuleList.Count
                foreach ($module in $script:RealModuleList) {
                    ($result | Where-Object { $_.ModuleName -eq $module.ModuleName }) | Should -Not -BeNullOrEmpty
                }
            }

            It "Should prepend PowerShellGet when -IncludePowerShellGet is set" {
                $result = Get-ScubaRequiredModuleList -IncludePowerShellGet
                $result.Count | Should -Be ($script:RealModuleList.Count + 1)
                $result[0].ModuleName | Should -Be 'PowerShellGet'
            }

            Context "RequiredModulesPath" {
                BeforeAll {
                    $script:RequiredModulesDirectory = Join-Path $TestDrive 'required-modules'
                    New-Item -ItemType Directory -Path $script:RequiredModulesDirectory | Out-Null
                    $script:RequiredModulesFile = Join-Path $script:RequiredModulesDirectory 'RequiredVersions.ps1'
                    @'
$ModuleList = @(
    @{
        ModuleName = 'ExampleOnlyModule'
        ModuleVersion = [version]'1.0.0'
        MaximumVersion = [version]'1.2.0'
        Purpose = 'Unit test fixture'
    }
)
'@ | Set-Content -Path $script:RequiredModulesFile -Encoding utf8
                }

                It "Should load modules from a directory path" {
                    $result = Get-ScubaRequiredModuleList -RequiredModulesPath $script:RequiredModulesDirectory

                    $result.ModuleName | Should -Be 'ExampleOnlyModule'
                    $result.ModuleVersion | Should -Be ([version]'1.0.0')
                }

                It "Should load modules from a direct file path" {
                    $result = Get-ScubaRequiredModuleList -RequiredModulesPath $script:RequiredModulesFile

                    $result.ModuleName | Should -Be 'ExampleOnlyModule'
                    $result.MaximumVersion | Should -Be ([version]'1.2.0')
                }

                It "Should throw when the path does not exist" {
                    $missingPath = Join-Path $TestDrive 'does-not-exist'
                    { Get-ScubaRequiredModuleList -RequiredModulesPath $missingPath } |
                        Should -Throw '*Unable to find RequiredVersions.ps1*'
                }
            }
        }

        Context "Get-ScubaModuleDependencyStatus" {
            It "Should report a missing module when none is installed" {
                $status = Get-ScubaModuleDependencyStatus -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12' -InstalledModules $null

                $status.Installed | Should -BeFalse
                $status.Action | Should -Be "Install"
                $status.HighestVersionStatus | Should -Be "MISSING"
            }

            It "Should report a single in-range version as requiring no action" {
                $installed = @(
                    [PSCustomObject]@{
                        Name = 'powershell-yaml'
                        Version = [version]'0.4.7'
                        ModuleBase = "$env:USERPROFILE\Documents\PowerShell\Modules\powershell-yaml\0.4.7"
                    }
                )

                $status = Get-ScubaModuleDependencyStatus -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12' -InstalledModules $installed

                $status.Installed | Should -BeTrue
                $status.Action | Should -Be "None"
                $status.HighestVersionStatus | Should -Be "OK"
                $status.BestVersionToKeep | Should -Be ([version]'0.4.7')
                $status.VersionCount | Should -Be 1
            }

            It "Should flag a version above the maximum as requiring an update" {
                $installed = @(
                    [PSCustomObject]@{
                        Name = 'powershell-yaml'
                        Version = [version]'9.9.9'
                        ModuleBase = "$env:USERPROFILE\Documents\PowerShell\Modules\powershell-yaml\9.9.9"
                    }
                )

                $status = Get-ScubaModuleDependencyStatus -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12' -InstalledModules $installed

                $status.Action | Should -Be "Update"
                $status.HighestVersionStatus | Should -Be "ABOVE MAX"
                $status.VersionsInRange.Count | Should -Be 0
                $status.VersionsAboveMaximum | Should -Contain ([version]'9.9.9')
                $status.VersionsToRemove | Should -Contain ([version]'9.9.9')
            }

            It "Should recommend cleanup when multiple versions exist and one is in range" {
                $installed = @(
                    [PSCustomObject]@{
                        Name = 'powershell-yaml'
                        Version = [version]'0.4.5'
                        ModuleBase = "$env:USERPROFILE\Documents\PowerShell\Modules\powershell-yaml\0.4.5"
                    },
                    [PSCustomObject]@{
                        Name = 'powershell-yaml'
                        Version = [version]'0.4.7'
                        ModuleBase = "$env:USERPROFILE\Documents\PowerShell\Modules\powershell-yaml\0.4.7"
                    }
                )

                $status = Get-ScubaModuleDependencyStatus -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12' -InstalledModules $installed

                $status.Action | Should -Be "Cleanup"
                $status.VersionCount | Should -Be 2
                $status.BestVersionToKeep | Should -Be ([version]'0.4.7')
                $status.VersionsToRemove | Should -Contain ([version]'0.4.5')
                $status.VersionsToRemove | Should -Not -Contain ([version]'0.4.7')
            }
        }

        Context "Get-ScubaGearDependencyStatus" {
            BeforeEach {
                # Deterministic OPA status so these tests do not touch the filesystem or network.
                Mock Get-ScubaOpaDependencyStatus {
                    [PSCustomObject]@{
                        PSTypeName           = 'ScubaGear.DependencyStatus'
                        ModuleName           = 'OPA'
                        Installed            = $true
                        VersionCount         = 1
                        HighestVersion       = '1.18.2'
                        HighestVersionStatus = 'OK'
                        Action               = 'None'
                        Modules              = @()
                        InstalledVersions    = @()
                        VersionsInRange      = @()
                        VersionsBelowMinimum = @()
                        VersionsAboveMaximum = @()
                        VersionsOutOfRange   = @()
                        BestVersionToKeep    = '1.18.2'
                        VersionsToRemove     = @()
                        InProgramFiles       = $false
                        MinimumVersion       = $null
                        MaximumVersion       = $null
                    }
                }

                # Deterministic ScubaGear status so these tests do not query PSGallery.
                Mock Get-ScubaGearModuleStatus {
                    [PSCustomObject]@{
                        PSTypeName           = 'ScubaGear.DependencyStatus'
                        ModuleName           = 'ScubaGear'
                        Installed            = $true
                        VersionCount         = 1
                        HighestVersion       = '1.8.0'
                        HighestVersionStatus = 'OK'
                        Action               = 'None'
                        Modules              = @()
                        InstalledVersions    = @()
                        VersionsInRange      = @()
                        VersionsBelowMinimum = @()
                        VersionsAboveMaximum = @()
                        VersionsOutOfRange   = @()
                        BestVersionToKeep    = '1.8.0'
                        VersionsToRemove     = @()
                        InProgramFiles       = $false
                        MinimumVersion       = $null
                        MaximumVersion       = $null
                    }
                }
            }

            It "Should return a status object for every module plus OPA and ScubaGear" {
                Mock Get-Module { return $null }

                $statuses = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList

                $statuses.Count | Should -Be ($script:RealModuleList.Count + 2)
                foreach ($module in $script:RealModuleList) {
                    ($statuses | Where-Object { $_.ModuleName -eq $module.ModuleName }) | Should -Not -BeNullOrEmpty
                }
                ($statuses | Where-Object { $_.ModuleName -eq 'OPA' }) | Should -Not -BeNullOrEmpty
                ($statuses | Where-Object { $_.ModuleName -eq 'ScubaGear' }) | Should -Not -BeNullOrEmpty
            }

            It "Should load the module list itself when none is provided" {
                Mock Get-Module { return $null }

                $statuses = Get-ScubaGearDependencyStatus

                $statuses.Count | Should -Be ($script:RealModuleList.Count + 2)
            }

            It "Should exclude OPA when -ExcludeOpa is specified" {
                Mock Get-Module { return $null }

                $statuses = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList -ExcludeOpa

                $statuses.Count | Should -Be ($script:RealModuleList.Count + 1)
                ($statuses | Where-Object { $_.ModuleName -eq 'OPA' }) | Should -BeNullOrEmpty
                Should -Invoke -CommandName Get-ScubaOpaDependencyStatus -Times 0
            }

            It "Should exclude ScubaGear when -ExcludeScubaGear is specified" {
                Mock Get-Module { return $null }

                $statuses = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList -ExcludeOpa -ExcludeScubaGear

                $statuses.Count | Should -Be $script:RealModuleList.Count
                ($statuses | Where-Object { $_.ModuleName -eq 'ScubaGear' }) | Should -BeNullOrEmpty
                Should -Invoke -CommandName Get-ScubaGearModuleStatus -Times 0
            }

            It "Should advise Install-ScubaDependencies when a dependency is missing" {
                Mock Get-Module { return $null }  # all modules missing -> install needed
                Mock Write-Information { }

                $null = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList

                Should -Invoke -CommandName Write-Information -ParameterFilter {
                    $MessageData -like "*Install-ScubaDependencies*"
                }
                Should -Invoke -CommandName Write-Information -Times 0 -ParameterFilter {
                    $MessageData -like "*Reset-ScubaGearDependencies*"
                }
            }

            It "Should advise Reset-ScubaGearDependencies when a module needs update or cleanup" {
                # Return an above-maximum version for every requested module -> Action 'Update'
                Mock Get-Module {
                    param($Name)
                    @($Name) | ForEach-Object {
                        [PSCustomObject]@{
                            Name = $_
                            Version = [version]'99.0.0'
                            ModuleBase = "$env:USERPROFILE\Documents\PowerShell\Modules\$_\99.0.0"
                        }
                    }
                }
                Mock Write-Information { }

                $null = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList

                Should -Invoke -CommandName Write-Information -ParameterFilter {
                    $MessageData -like "*Reset-ScubaGearDependencies*"
                }
                Should -Invoke -CommandName Write-Information -Times 0 -ParameterFilter {
                    $MessageData -like "*Install-ScubaDependencies*"
                }
            }

            It "Should recommend only Reset-ScubaGearDependencies when both install and cleanup are needed" {
                # One module missing (needs install) + others out of range (need reset).
                # Reset handles everything, so Install should NOT also be recommended.
                Mock Get-Module {
                    param($Name)
                    @($Name) | Where-Object { $_ -ne 'MicrosoftTeams' } | ForEach-Object {
                        [PSCustomObject]@{
                            Name = $_
                            Version = [version]'99.0.0'
                            ModuleBase = "$env:USERPROFILE\Documents\PowerShell\Modules\$_\99.0.0"
                        }
                    }
                }
                Mock Write-Information { }

                $null = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList

                Should -Invoke -CommandName Write-Information -ParameterFilter {
                    $MessageData -like "*Reset-ScubaGearDependencies*"
                }
                Should -Invoke -CommandName Write-Information -Times 0 -ParameterFilter {
                    $MessageData -like "*Install-ScubaDependencies*"
                }
            }

            It "Should not advise when all dependencies are optimal" {
                Mock Get-Module {
                    param($Name)
                    @($Name) | ForEach-Object {
                        $reqName = $_
                        $match = $script:RealModuleList | Where-Object { $_.ModuleName -eq $reqName } | Select-Object -First 1
                        if ($match) {
                            [PSCustomObject]@{
                                Name = $reqName
                                Version = $match.ModuleVersion
                                ModuleBase = "$env:USERPROFILE\Documents\PowerShell\Modules\$reqName\$($match.ModuleVersion)"
                            }
                        }
                    }
                }
                Mock Write-Information { }

                $null = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList

                Should -Invoke -CommandName Write-Information -Times 0 -ParameterFilter {
                    $MessageData -like "*Install-ScubaDependencies*" -or $MessageData -like "*Reset-ScubaGearDependencies*"
                }
            }

            It "Should advise Update-ScubaGear when ScubaGear itself is outdated" {
                Mock Get-Module {
                    param($Name)
                    @($Name) | ForEach-Object {
                        $reqName = $_
                        $match = $script:RealModuleList | Where-Object { $_.ModuleName -eq $reqName } | Select-Object -First 1
                        if ($match) {
                            [PSCustomObject]@{
                                Name = $reqName
                                Version = $match.ModuleVersion
                                ModuleBase = "$env:USERPROFILE\Documents\PowerShell\Modules\$reqName\$($match.ModuleVersion)"
                            }
                        }
                    }
                }
                Mock Get-ScubaGearModuleStatus {
                    [PSCustomObject]@{
                        PSTypeName           = 'ScubaGear.DependencyStatus'
                        ModuleName           = 'ScubaGear'
                        Installed            = $true
                        VersionCount         = 1
                        HighestVersion       = '1.7.0'
                        HighestVersionStatus = 'OUTDATED'
                        Action               = 'Update'
                        Modules              = @()
                        InstalledVersions    = @()
                        VersionsInRange      = @()
                        VersionsBelowMinimum = @()
                        VersionsAboveMaximum = @()
                        VersionsOutOfRange   = @()
                        BestVersionToKeep    = '1.7.0'
                        VersionsToRemove     = @()
                        InProgramFiles       = $false
                        MinimumVersion       = '1.8.0'
                        MaximumVersion       = $null
                    }
                }
                Mock Write-Information { }

                $null = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList

                Should -Invoke -CommandName Write-Information -ParameterFilter {
                    $MessageData -like "*Update-ScubaGear*"
                }
                # ScubaGear must never route users to the dependency cmdlets.
                Should -Invoke -CommandName Write-Information -Times 0 -ParameterFilter {
                    $MessageData -like "*Reset-ScubaGearDependencies*"
                }
            }

            It "Should ignore RequiredModulesPath when ModuleList is also provided" {
                Mock Get-Module { return $null }
                Mock Write-Warning { }
                Mock Get-ScubaRequiredModuleList {
                    throw 'RequiredModulesPath should be ignored when ModuleList is provided.'
                }

                $statuses = Get-ScubaGearDependencyStatus -ModuleList $script:RealModuleList -RequiredModulesPath 'C:\ignored\RequiredVersions.ps1'

                $statuses.Count | Should -Be ($script:RealModuleList.Count + 2)
                Should -Invoke -CommandName Write-Warning -Times 1 -ParameterFilter {
                    $Message -eq 'RequiredModulesPath was provided, but is ignored because ModuleList was provided.'
                }
                Should -Invoke -CommandName Get-ScubaRequiredModuleList -Times 0
            }
        }

        Context "Get-ScubaOpaDependencyStatus" {
            It "Should report OPA as missing (Install) when the executable does not exist" {
                Mock Test-Path { return $false }

                $status = Get-ScubaOpaDependencyStatus

                $status.ModuleName | Should -Be 'OPA'
                $status.Installed | Should -BeFalse
                $status.Action | Should -Be 'Install'
                $status.HighestVersionStatus | Should -Be 'MISSING'
            }

            It "Should report OPA as OK (None) when the executable exists and the hash matches" {
                Mock Test-Path { return $true }
                Mock Get-ExeHash -ModuleName Support { return 'AABBCCDD' }
                Mock Get-FileHash { return [PSCustomObject]@{ Hash = 'AABBCCDD' } }

                $status = Get-ScubaOpaDependencyStatus

                $status.Installed | Should -BeTrue
                $status.Action | Should -Be 'None'
                $status.HighestVersionStatus | Should -Be 'OK'
            }

            It "Should flag OPA for update (MISMATCH) when the hash does not match" {
                Mock Test-Path { return $true }
                Mock Get-ExeHash -ModuleName Support { return 'AABBCCDD' }
                Mock Get-FileHash { return [PSCustomObject]@{ Hash = 'DIFFERENT' } }

                $status = Get-ScubaOpaDependencyStatus

                $status.Installed | Should -BeTrue
                $status.Action | Should -Be 'Update'
                $status.HighestVersionStatus | Should -Be 'MISMATCH'
            }

            It "Should skip the hash download when -SkipHashVerification is used" {
                Mock Test-Path { return $true }
                Mock Get-ExeHash -ModuleName Support { return 'AABBCCDD' }
                Mock Get-FileHash { return [PSCustomObject]@{ Hash = 'AABBCCDD' } }

                $status = Get-ScubaOpaDependencyStatus -SkipHashVerification

                $status.Installed | Should -BeTrue
                $status.Action | Should -Be 'None'
                $status.HighestVersionStatus | Should -Be 'UNVERIFIED'
                Should -Invoke -CommandName Get-ExeHash -Times 0
                Should -Invoke -CommandName Get-FileHash -Times 0
            }
        }

        Context "Get-ScubaLatestAcceptableModuleVersion" {
            BeforeEach {
                Mock Get-PSRepository {
                    return @(
                        [PSCustomObject]@{ Name = 'PSGallery'; InstallationPolicy = 'Trusted' }
                        [PSCustomObject]@{ Name = 'PrivateGallery'; InstallationPolicy = 'Trusted' }
                    )
                }
            }

            It "Should use the highest version when several repositories return the module" {
                Mock Find-Module -ParameterFilter { $Repository -eq 'PSGallery' } {
                    return @(
                        [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.5'; Repository = 'PSGallery' }
                        [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'PSGallery' }
                    )
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'PrivateGallery' } { throw 'No match was found.' }

                $version = Get-ScubaLatestAcceptableModuleVersion -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12'

                $version | Should -Be ([version]'0.4.12')
            }

            It "Should choose the highest version when more than one repository has the module" {
                Mock Find-Module -ParameterFilter { $Repository -eq 'PSGallery' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.7'; Repository = 'PSGallery' }
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'PrivateGallery' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'PrivateGallery' }
                }

                $version = Get-ScubaLatestAcceptableModuleVersion -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12'

                $version | Should -Be ([version]'0.4.12')
                Should -Invoke Find-Module -Times 1 -ParameterFilter { $Repository -eq 'PSGallery' }
                Should -Invoke Find-Module -Times 1 -ParameterFilter { $Repository -eq 'PrivateGallery' }
            }

            It "Should choose PSGallery when two repositories publish the same version" {
                Mock Find-Module -ParameterFilter { $Repository -eq 'PSGallery' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.7'; Repository = 'PSGallery' }
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'PrivateGallery' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.7'; Repository = 'PrivateGallery' }
                }

                $chosen = Find-ScubaAcceptableModule -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12'

                $chosen.Repository | Should -Be 'PSGallery'
                $chosen.Version | Should -Be '0.4.7'
            }

            It "Should not query PSGallery when that repository is not registered" {
                Mock Get-PSRepository {
                    return [PSCustomObject]@{ Name = 'InternalRepo'; InstallationPolicy = 'Trusted' }
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'PSGallery' } { throw 'PSGallery should not be queried.' }
                Mock Find-Module -ParameterFilter { $Repository -eq 'InternalRepo' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'InternalRepo' }
                }

                $version = Get-ScubaLatestAcceptableModuleVersion -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12'

                $version | Should -Be ([version]'0.4.12')
                Should -Invoke Find-Module -Times 0 -ParameterFilter { $Repository -eq 'PSGallery' }
            }
        }

        Context "Set-ScubaPSGalleryTrust" {
            BeforeEach {
                # Mock the thin wrapper instead of Set-PSRepository. PowerShellGet's
                # Set-PSRepository dynamic parameter binder validates Location and
                # throws under Pester even when Set-PSRepository itself is mocked.
                Mock Set-ScubaPSRepository { }
            }

            It "Should not update trust when PSGallery is already Trusted" {
                Mock Get-PSRepository {
                    return [PSCustomObject]@{
                        Name               = 'PSGallery'
                        InstallationPolicy = 'Trusted'
                        Trusted            = $true
                    }
                }

                Set-ScubaPSGalleryTrust

                Should -Invoke Set-ScubaPSRepository -Times 0
            }

            It "Should trust PSGallery when its installation policy is not Trusted" {
                Mock Get-PSRepository {
                    return [PSCustomObject]@{
                        Name               = 'PSGallery'
                        InstallationPolicy = 'Untrusted'
                        Trusted            = $false
                    }
                }

                Set-ScubaPSGalleryTrust

                Should -Invoke Set-ScubaPSRepository -Times 1 -ParameterFilter {
                    $Name -eq 'PSGallery' -and $InstallationPolicy -eq 'Trusted'
                }
            }

            It "Should not change trust when DoNotAutoTrustRepository is set" {
                Mock Get-PSRepository {
                    return [PSCustomObject]@{
                        Name               = 'PSGallery'
                        InstallationPolicy = 'Untrusted'
                        Trusted            = $false
                    }
                }

                Set-ScubaPSGalleryTrust -DoNotAutoTrustRepository

                Should -Invoke Set-ScubaPSRepository -Times 0
            }

            It "Should continue when PSGallery is not registered" {
                Mock Get-PSRepository {
                    return [PSCustomObject]@{
                        Name               = 'InternalRepo'
                        InstallationPolicy = 'Trusted'
                        Trusted            = $true
                    }
                }

                { Set-ScubaPSGalleryTrust } | Should -Not -Throw
                Should -Invoke Set-ScubaPSRepository -Times 0
            }
        }

        Context "Install-ScubaModule" {
            BeforeEach {
                Mock Get-Module -ParameterFilter { $ListAvailable -and $Name -eq 'powershell-yaml' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = [version]'0.4.12' }
                }
            }

            It "Should install from a registered repository when PSGallery is not available" {
                Mock Get-PSRepository {
                    return [PSCustomObject]@{ Name = 'InternalRepo'; InstallationPolicy = 'Trusted' }
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'PSGallery' } { throw 'Unable to find repository PSGallery.' }
                Mock Find-Module -ParameterFilter { $Repository -eq 'InternalRepo' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.7'; Repository = 'InternalRepo' }
                }
                Mock Install-Module { }
                Mock Get-Module -ParameterFilter { $ListAvailable -and $Name -eq 'powershell-yaml' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = [version]'0.4.7' }
                }

                $installed = Install-ScubaModule -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12' -Scope CurrentUser

                $installed.Repository | Should -Be 'InternalRepo'
                Should -Invoke Install-Module -Times 1 -ParameterFilter {
                    $Name -eq 'powershell-yaml' -and $Repository -eq 'InternalRepo'
                }
                Should -Invoke Find-Module -Times 0 -ParameterFilter { $Repository -eq 'PSGallery' }
            }

            It "Should install from PSGallery when that download succeeds" {
                Mock Get-PSRepository {
                    return @(
                        [PSCustomObject]@{ Name = 'azure-powershell'; InstallationPolicy = 'Trusted' }
                        [PSCustomObject]@{ Name = 'PSGallery'; InstallationPolicy = 'Trusted' }
                    )
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'PSGallery' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'PSGallery' }
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'azure-powershell' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'azure-powershell' }
                }
                Mock Install-Module { }

                $installed = Install-ScubaModule -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12' -Scope CurrentUser

                $installed.Repository | Should -Be 'PSGallery'
                Should -Invoke Install-Module -Times 1 -ParameterFilter { $Repository -eq 'PSGallery' }
                Should -Invoke Install-Module -Times 0 -ParameterFilter { $Repository -eq 'azure-powershell' }
            }

            It "Should try the next repository when the PSGallery download fails" {
                Mock Get-PSRepository {
                    return @(
                        [PSCustomObject]@{ Name = 'azure-powershell'; InstallationPolicy = 'Trusted' }
                        [PSCustomObject]@{ Name = 'PSGallery'; InstallationPolicy = 'Trusted' }
                    )
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'PSGallery' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'PSGallery' }
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'azure-powershell' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'azure-powershell' }
                }
                Mock Install-Module -ParameterFilter { $Repository -eq 'PSGallery' } {
                    throw "Package 'powershell-yaml' failed to download."
                }
                Mock Install-Module -ParameterFilter { $Repository -eq 'azure-powershell' } { }

                $installed = Install-ScubaModule -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12' -Scope CurrentUser

                $installed.Repository | Should -Be 'azure-powershell'
                $installed.Version | Should -Be ([version]'0.4.12')
                Should -Invoke Install-Module -Times 1 -ParameterFilter { $Repository -eq 'PSGallery' }
                Should -Invoke Install-Module -Times 1 -ParameterFilter { $Repository -eq 'azure-powershell' }
            }

            It "Should try the next repository when PSGallery returns without installing the module" {
                $script:YamlDownloaded = $false
                Mock Get-PSRepository {
                    return @(
                        [PSCustomObject]@{ Name = 'PSGallery'; InstallationPolicy = 'Trusted' }
                        [PSCustomObject]@{ Name = 'azure-powershell'; InstallationPolicy = 'Trusted' }
                    )
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'PSGallery' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'PSGallery' }
                }
                Mock Find-Module -ParameterFilter { $Repository -eq 'azure-powershell' } {
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = '0.4.12'; Repository = 'azure-powershell' }
                }
                Mock Install-Module -ParameterFilter { $Repository -eq 'PSGallery' } { }
                Mock Install-Module -ParameterFilter { $Repository -eq 'azure-powershell' } { $script:YamlDownloaded = $true }
                Mock Get-Module -ParameterFilter { $ListAvailable -and $Name -eq 'powershell-yaml' } {
                    if (-not $script:YamlDownloaded) { return }
                    return [PSCustomObject]@{ Name = 'powershell-yaml'; Version = [version]'0.4.12' }
                }

                $installed = Install-ScubaModule -ModuleName 'powershell-yaml' -MinimumVersion '0.4.2' -MaximumVersion '0.4.12' -Scope CurrentUser

                $installed.Repository | Should -Be 'azure-powershell'
                Should -Invoke Install-Module -Times 1 -ParameterFilter { $Repository -eq 'PSGallery' }
                Should -Invoke Install-Module -Times 1 -ParameterFilter { $Repository -eq 'azure-powershell' }
            }
        }

        Context "Install-ScubaDependencies alias" {
            It "Should expose Install-ScubaDependencies as a function" {
                Get-Command -Name 'Install-ScubaDependencies' -CommandType Function | Should -Not -BeNullOrEmpty
            }

            It "Should retain Initialize-SCuBA as an alias for Install-ScubaDependencies" {
                $alias = Get-Alias -Name 'Initialize-SCuBA' -ErrorAction SilentlyContinue
                $alias | Should -Not -BeNullOrEmpty
                $alias.ResolvedCommandName | Should -Be 'Install-ScubaDependencies'
            }
        }
    }
}
