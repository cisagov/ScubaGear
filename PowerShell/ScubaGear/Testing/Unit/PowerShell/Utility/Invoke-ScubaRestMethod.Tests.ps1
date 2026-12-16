$UtilityPath = '../../../../Modules/Utility/Utility.psm1'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath $UtilityPath) -Function 'Invoke-ScubaRestMethod' -Force

InModuleScope Utility {
    Describe -Tag 'Utility' -Name 'Invoke-ScubaRestMethod' {
        BeforeAll {
            function New-FakeHttpWebResponse {
                param(
                    [int]$StatusCode,
                    [string]$RetryAfter
                )
                $Headers = [System.Net.WebHeaderCollection]::new()
                if ($RetryAfter) {
                    $Headers.Add('Retry-After', $RetryAfter)
                }
                $FakeResponse = [PSCustomObject]@{
                    StatusCode        = $StatusCode
                    StatusDescription = "Status $StatusCode"
                    ContentType       = "application/json"
                    ContentLength     = 0
                    Headers           = $Headers
                }
                $FakeResponse | Add-Member -MemberType ScriptMethod -Name GetResponseStream -Value { return $null }
                return $FakeResponse
            }

            function New-FakeRestException {
                param(
                    [int]$StatusCode,
                    [string]$RetryAfter
                )
                $Ex = New-Object System.Exception "Simulated HTTP $StatusCode"
                $FakeResponse = New-FakeHttpWebResponse -StatusCode $StatusCode -RetryAfter $RetryAfter
                $Ex | Add-Member -NotePropertyName Response -NotePropertyValue $FakeResponse -Force
                return $Ex
            }
        }

        Context 'Successful call' {
            It 'Returns the response on the first attempt without retrying' {
                Mock -ModuleName Utility Invoke-RestMethod { return [pscustomobject]@{ result = 'ok' } }
                $Result = Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' -MaxRetries 3
                $Result.result | Should -Be 'ok'
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly
            }
        }

        Context '429 retry behavior' {
            It 'Retries on 429 and succeeds once the throttling clears' {
                $script:CallCount = 0
                Mock -ModuleName Utility Invoke-RestMethod {
                    $script:CallCount++
                    if ($script:CallCount -eq 1) {
                        throw (New-FakeRestException -StatusCode 429)
                    }
                    return [pscustomobject]@{ result = 'ok' }
                }
                $Result = Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                    -MaxRetries 2 -RetryDelaySeconds 0 -WarningAction SilentlyContinue
                $Result.result | Should -Be 'ok'
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 2 -Exactly
            }

            It 'Exhausts retries on persistent 429 and throws the original exception' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode 429) }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 2 -RetryDelaySeconds 0 -WarningAction SilentlyContinue -InformationAction SilentlyContinue } | Should -Throw
                # 1 initial attempt + 2 retries = 3 calls
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 3 -Exactly
            }

            It 'Honors the Retry-After header value when sleeping between attempts' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode 429 -RetryAfter '12') }
                Mock -ModuleName Utility Start-Sleep { }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 1 -RetryDelaySeconds 5 -WarningAction SilentlyContinue -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 12 }
            }

            It 'Honors a PS 5.1-style HTTP-date Retry-After header value' {
                $RetryAfter = [DateTimeOffset]::UtcNow.AddSeconds(60).ToString('R')
                $Response = New-FakeHttpWebResponse -StatusCode 429 -RetryAfter $RetryAfter
                $Seconds = Get-RetryAfterSeconds -HttpResponseObject $Response -DefaultSeconds 5
                $Seconds | Should -BeGreaterOrEqual 59
                $Seconds | Should -BeLessOrEqual 60
            }

            It 'Honors a PS 7-style HTTP-date Retry-After header value' {
                Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue
                $Response = [System.Net.Http.HttpResponseMessage]::new()
                try {
                    $RetryAfter = [DateTimeOffset]::UtcNow.AddSeconds(60).ToString('R')
                    $Response.Headers.RetryAfter = [System.Net.Http.Headers.RetryConditionHeaderValue]::Parse($RetryAfter)
                    $Seconds = Get-RetryAfterSeconds -HttpResponseObject $Response -DefaultSeconds 5
                    $Seconds | Should -BeGreaterOrEqual 59
                    $Seconds | Should -BeLessOrEqual 60
                }
                finally {
                    $Response.Dispose()
                }
            }

            It 'Clamps a past HTTP-date Retry-After header value to zero' {
                $RetryAfter = [DateTimeOffset]::UtcNow.AddMinutes(-1).ToString('R')
                $Response = New-FakeHttpWebResponse -StatusCode 429 -RetryAfter $RetryAfter
                Get-RetryAfterSeconds -HttpResponseObject $Response -DefaultSeconds 5 | Should -Be 0
            }

            It 'Caps an excessively large Retry-After value at 3600 seconds' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode 429 -RetryAfter '999999999') }
                Mock -ModuleName Utility Start-Sleep { }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 1 -RetryDelaySeconds 5 -WarningAction SilentlyContinue -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 3600 }
            }

            It 'Caps the Retry-After wait at a lower MaxDelaySeconds when one is supplied' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode 429 -RetryAfter '999999999') }
                Mock -ModuleName Utility Start-Sleep { }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 1 -RetryDelaySeconds 5 -MaxDelaySeconds 120 -WarningAction SilentlyContinue -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 120 }
            }

            It 'Does not lengthen a Retry-After that is already below MaxDelaySeconds' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode 429 -RetryAfter '30') }
                Mock -ModuleName Utility Start-Sleep { }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 1 -RetryDelaySeconds 5 -MaxDelaySeconds 120 -WarningAction SilentlyContinue -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 30 }
            }
        }

        Context '408 retry behavior' {
            It 'Retries on HTTP 408 and succeeds once the error clears' {
                $script:CallCount = 0
                Mock -ModuleName Utility Start-Sleep { }
                Mock -ModuleName Utility Invoke-RestMethod {
                    $script:CallCount++
                    if ($script:CallCount -eq 1) {
                        throw (New-FakeRestException -StatusCode 408)
                    }
                    return [pscustomobject]@{ result = 'ok' }
                }
                $Result = Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                    -MaxRetries 2 -RetryDelaySeconds 1 -WarningAction SilentlyContinue
                $Result.result | Should -Be 'ok'
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 2 -Exactly
                Should -Invoke -ModuleName Utility Start-Sleep -Times 1 -Exactly
            }
        }

        Context 'Standard provider retry settings' {
            It 'Get-ScubaRestRetryDefaults returns 3 retries, a 5 second delay and a 120 second cap' {
                $Defaults = Get-ScubaRestRetryDefaults
                $Defaults.MaxRetries | Should -Be 3
                $Defaults.RetryDelaySeconds | Should -Be 5
                $Defaults.MaxDelaySeconds | Should -Be 120
                $Defaults.Keys.Count | Should -Be 3
            }

            It 'Accepts the defaults as a splat and keeps every wait at or below 120 seconds' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode 429 -RetryAfter '999999999') }
                Mock -ModuleName Utility Start-Sleep { }
                $Retry = Get-ScubaRestRetryDefaults
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' @Retry `
                        -WarningAction SilentlyContinue -InformationAction SilentlyContinue } | Should -Throw
                # 1 initial attempt + 3 retries
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 4 -Exactly
                Should -Invoke -ModuleName Utility Start-Sleep -Times 3 -Exactly -ParameterFilter { $Seconds -eq 120 }
            }
        }

        Context '5xx retry behavior' {
            It 'Retries on <Code> with backoff and eventually throws after exhausting retries' -ForEach @(
                @{ Code = 500 }
                @{ Code = 502 }
                @{ Code = 503 }
                @{ Code = 504 }
            ) {
                $script:RetryCode = $Code
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode $script:RetryCode) }
                Mock -ModuleName Utility Start-Sleep { }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 2 -RetryDelaySeconds 5 -WarningAction SilentlyContinue -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 3 -Exactly
                # First retry waits 5s, second retry doubles to 10s
                Should -Invoke -ModuleName Utility Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 5 }
                Should -Invoke -ModuleName Utility Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 10 }
            }

            It 'Retries on <Code> and succeeds once the gateway recovers' -ForEach @(
                @{ Code = 502 }
                @{ Code = 504 }
            ) {
                $script:RetryCode = $Code
                $script:CallCount = 0
                Mock -ModuleName Utility Invoke-RestMethod {
                    $script:CallCount++
                    if ($script:CallCount -eq 1) {
                        throw (New-FakeRestException -StatusCode $script:RetryCode)
                    }
                    return [pscustomobject]@{ result = 'ok' }
                }
                Mock -ModuleName Utility Start-Sleep { }
                $Result = Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                    -MaxRetries 2 -RetryDelaySeconds 5 -WarningAction SilentlyContinue
                $Result.result | Should -Be 'ok'
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 2 -Exactly
            }
        }

        Context 'Undecoded gzip response fallback' {
            BeforeAll {
                function New-GzipBytes {
                    param([string]$Text)
                    $Output = [System.IO.MemoryStream]::new()
                    $Gzip = [System.IO.Compression.GZipStream]::new($Output, [System.IO.Compression.CompressionMode]::Compress)
                    $Payload = [System.Text.Encoding]::UTF8.GetBytes($Text)
                    $Gzip.Write($Payload, 0, $Payload.Length)
                    $Gzip.Dispose()
                    return , $Output.ToArray()
                }
            }

            It 'Re-reads and decompresses a gzip body that Invoke-RestMethod returned as a string' {
                $script:GzipBytes = New-GzipBytes -Text '[{"Identity":"Global","AutoAdmittedUsers":"EveryoneInCompany"}]'
                Mock -ModuleName Utility Invoke-RestMethod { return ([string][char]0x1F + [char]0xFFFD + 'garbled') }
                Mock -ModuleName Utility Invoke-WebRequest {
                    [pscustomobject]@{ RawContentStream = [System.IO.MemoryStream]::new($script:GzipBytes) }
                }
                $Result = @(Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x')
                $Result[0].Identity | Should -Be 'Global'
                $Result[0].AutoAdmittedUsers | Should -Be 'EveryoneInCompany'
                Should -Invoke -ModuleName Utility Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                    $Uri -eq 'https://example.com/x' -and $Headers['Authorization'] -match 'tok'
                }
            }

            It 'Does not re-issue the request for ordinary string responses' {
                Mock -ModuleName Utility Invoke-RestMethod { return 'plain text' }
                Mock -ModuleName Utility Invoke-WebRequest { throw 'should not be called' }
                Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' | Should -Be 'plain text'
                Should -Invoke -ModuleName Utility Invoke-WebRequest -Times 0 -Exactly
            }
        }

        Context 'Transient connection error retry behavior' {
            BeforeAll {
                Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue
            }

            It 'Retries on a connection timeout (WebException) and succeeds once the connection recovers' {
                $script:CallCount = 0
                Mock -ModuleName Utility Invoke-RestMethod {
                    $script:CallCount++
                    if ($script:CallCount -eq 1) {
                        throw (New-Object System.Net.WebException('The operation has timed out', [System.Net.WebExceptionStatus]::Timeout))
                    }
                    return [pscustomobject]@{ result = 'ok' }
                }
                $Result = Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                    -MaxRetries 2 -RetryDelaySeconds 0 -WarningAction SilentlyContinue
                $Result.result | Should -Be 'ok'
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 2 -Exactly
            }

            It 'Exhausts retries on a persistent connection timeout and throws the original exception' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-Object System.Net.WebException('The operation has timed out', [System.Net.WebExceptionStatus]::Timeout)) }
                Mock -ModuleName Utility Start-Sleep { }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 2 -RetryDelaySeconds 1 -WarningAction SilentlyContinue -InformationAction SilentlyContinue } | Should -Throw '*timed out*'
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 3 -Exactly
            }

            It 'Does not retry on a non-transient WebException status with no response object' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-Object System.Net.WebException('Trust failure', [System.Net.WebExceptionStatus]::TrustFailure)) }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 3 -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly
            }

            It 'Retries on a PS7-style HttpRequestException with no response object' {
                $script:CallCount2 = 0
                Mock -ModuleName Utility Invoke-RestMethod {
                    $script:CallCount2++
                    if ($script:CallCount2 -eq 1) {
                        throw (New-Object System.Net.Http.HttpRequestException('Connection reset by peer'))
                    }
                    return [pscustomobject]@{ result = 'ok' }
                }
                $Result = Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                    -MaxRetries 2 -RetryDelaySeconds 0 -WarningAction SilentlyContinue
                $Result.result | Should -Be 'ok'
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 2 -Exactly
            }
        }

        Context 'Non-retryable errors' {
            It 'Does not retry on 404 and throws immediately' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode 404) }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 3 -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly
            }

            It 'Does not retry on <Code> and throws immediately' -ForEach @(
                @{ Code = 400 }
                @{ Code = 401 }
                @{ Code = 403 }
            ) {
                $script:RetryCode = $Code
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode $script:RetryCode) }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -MaxRetries 3 -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly
            }

            It 'Does not retry when MaxRetries is not specified (defaults to 0)' {
                Mock -ModuleName Utility Invoke-RestMethod { throw (New-FakeRestException -StatusCode 429) }
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                        -InformationAction SilentlyContinue } | Should -Throw
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly
            }
        }

        Context 'Failure diagnostics' {
            BeforeAll {
                Add-Type -AssemblyName System.Net.Http
                Import-Module (Join-Path (Get-Module Utility).ModuleBase 'ScubaLogging.psm1') -Function Initialize-ScubaLogging, Stop-ScubaLogging
            }

            BeforeEach {
                $script:RestLogDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString())
                Initialize-ScubaLogging -LogPath $script:RestLogDirectory -DisableAutoReport
                $script:CaughtRestError = $null
            }

            AfterEach {
                Stop-ScubaLogging
            }

            It 'Logs the <Environment> Power BI response without printing it (<ResponseStyle>)' -ForEach @(
                @{ Environment = 'gcchigh'; ResponseStyle = 'WebResponse' }
                @{ Environment = 'dod'; ResponseStyle = 'HttpResponseMessage' }
            ) {
                $ResponseBody = '{"errorCode":"FeatureNotAvailable","message":"The feature is not available"}'
                $Response = if ($ResponseStyle -eq 'WebResponse') {
                    $FakeResponse = New-FakeHttpWebResponse -StatusCode 403
                    $FakeResponse | Add-Member -MemberType ScriptMethod -Name GetResponseStream -Force -Value {
                        return [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes('{"errorCode":"FeatureNotAvailable","message":"The feature is not available"}'))
                    }
                    $FakeResponse
                } else {
                    [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::Forbidden)
                }
                try {
                    $Response.Headers.Add('x-ms-public-api-error-code', 'FeatureNotAvailable')
                    $Response.Headers.Add('RequestId', 'test-request-id')
                    $Failure = [System.Exception]::new('The remote server returned an error: (403) Forbidden.')
                    $Failure | Add-Member -NotePropertyName Response -NotePropertyValue $Response
                    $script:RestFailureRecord = [System.Management.Automation.ErrorRecord]::new(
                        $Failure, 'PowerBIUpdateFailed', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
                    $script:RestFailureRecord.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($ResponseBody)
                    Mock Invoke-RestMethod { throw $script:RestFailureRecord }
                    $BaseUrl = Get-ScubaGearServiceEndpoint -Product powerbi -Environment $Environment
                    $Endpoint = '/v1/admin/tenantsettings/AllowServicePrincipalsUseReadAdminAPIs/update'

                    $ConsoleOutput = @(& {
                        try {
                            Invoke-ScubaRestMethod -BaseUrl $BaseUrl -Endpoint $Endpoint -Method POST -Body '{"enabled":true}' -AccessToken 'secret-token-not-for-log'
                        } catch {
                            $script:CaughtRestError = $_
                        }
                    } *>&1)

                    $script:CaughtRestError.Exception | Should -Be $Failure
                    $script:CaughtRestError.ErrorDetails.Message | Should -Be $ResponseBody
                    $ConsoleOutput | Should -BeNullOrEmpty
                    $LogContent = Get-Content -LiteralPath (Get-ChildItem -LiteralPath $script:RestLogDirectory -Filter '*.log').FullName
                    $LogEntry = $LogContent | Where-Object { $_ -like '    Data: *' } | ForEach-Object {
                        $_.Substring('    Data: '.Length) | ConvertFrom-Json
                    }
                    $LogEntry.Uri | Should -Be "$BaseUrl$Endpoint"
                    $LogEntry.Method | Should -Be 'POST'
                    $LogEntry.StatusCode | Should -Be 403
                    $LogEntry.ResponseDetails | Should -Match ([regex]::Escape($ResponseBody))
                    $LogEntry.ResponseDetails | Should -Match 'RequestId: test-request-id'
                    $LogContent | Out-String | Should -Not -Match 'secret-token-not-for-log'
                    Should -Invoke Invoke-RestMethod -Times 1 -Exactly
                }
                finally {
                    if ($Response -is [System.IDisposable]) {
                        $Response.Dispose()
                    }
                }
            }

            It 'Logs failures without an HTTP response and preserves the original exception without console noise' {
                $script:ConnectionFailure = [System.Net.WebException]::new('Unable to connect to the remote server')
                Mock Invoke-RestMethod { throw $script:ConnectionFailure }

                $ConsoleOutput = @(& {
                    try {
                        Invoke-ScubaRestMethod -BaseUrl 'https://example.test' -Endpoint '/x' -AccessToken 'tok'
                    } catch {
                        $script:CaughtRestError = $_
                    }
                } *>&1)

                $script:CaughtRestError.Exception | Should -Be $script:ConnectionFailure
                $ConsoleOutput | Should -BeNullOrEmpty
                $LogContent = Get-Content -LiteralPath (Get-ChildItem -LiteralPath $script:RestLogDirectory -Filter '*.log').FullName -Raw
                $LogContent | Should -Match 'No HTTP response object was returned'
                $LogContent | Should -Match 'Unable to connect to the remote server'
                $LogContent | Should -Match 'System.Net.WebException'
                Should -Invoke Invoke-RestMethod -Times 1 -Exactly
            }
        }

        Context 'Header, timeout, and body pass-through' {
            It 'Passes AdditionalHeaders, TimeoutSec, Method, and Body to Invoke-RestMethod' {
                Mock -ModuleName Utility Invoke-RestMethod { return [pscustomobject]@{ result = 'ok' } }
                $null = Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                    -Method POST -Body '{"a":1}' -TimeoutSec 30 -AdditionalHeaders @{ 'X-Custom' = 'value' }
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and
                    $Body -eq '{"a":1}' -and
                    $TimeoutSec -eq 30 -and
                    $Headers['X-Custom'] -eq 'value' -and
                    $Headers['Authorization'] -eq 'Bearer tok'
                }
            }

            It 'Does not allow AdditionalHeaders to override the Authorization header' {
                Mock -ModuleName Utility Invoke-RestMethod { return [pscustomobject]@{ result = 'ok' } }
                $null = Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' `
                    -AdditionalHeaders @{ 'Authorization' = 'Bearer spoofed' } -WarningAction SilentlyContinue
                Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
                    $Headers['Authorization'] -eq 'Bearer tok'
                }
            }
        }

        Context 'Parameter validation' {
            It 'Rejects a negative MaxRetries value' {
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' -MaxRetries -1 } | Should -Throw
            }

            It 'Rejects a negative RetryDelaySeconds value' {
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' -RetryDelaySeconds -1 } | Should -Throw
            }

            It 'Rejects a MaxDelaySeconds value of <Value>' -ForEach @(
                @{ Value = 0 }
                @{ Value = -1 }
                @{ Value = 3601 }
            ) {
                { Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' -MaxDelaySeconds $Value } | Should -Throw
            }

            It 'Accepts a MaxDelaySeconds value of <Value>' -ForEach @(
                @{ Value = 1 }
                @{ Value = 120 }
                @{ Value = 3600 }
            ) {
                Mock -ModuleName Utility Invoke-RestMethod { return [pscustomobject]@{ result = 'ok' } }
                (Invoke-ScubaRestMethod -BaseUrl 'https://example.com' -AccessToken 'tok' -Endpoint '/x' -MaxDelaySeconds $Value).result | Should -Be 'ok'
            }
        }
    }
}

$TenantId = '11111111-2222-3333-4444-555555555555'

$restApiCases = @(
    @{ Function = 'Get-SPOTenantRest'; Product = 'sharepoint'; Method = 'GET'; Path = '/_api/SPO.Tenant' },
    @{ Function = 'Get-PowerPlatformTenantSettingsRest'; Product = 'powerplatform'; Method = 'POST'; Path = '/providers/Microsoft.BusinessAppPlatform/listTenantSettings?api-version=2023-06-01' },
    @{ Function = 'Get-PowerPlatformEnvironmentsRest'; Product = 'powerplatform'; Method = 'GET'; Path = '/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01' },
    @{ Function = 'Get-PowerPlatformDlpPoliciesRest'; Product = 'powerplatform'; Method = 'GET'; Path = '/providers/Microsoft.BusinessAppPlatform/scopes/admin/apiPolicies?api-version=2016-11-01' },
    @{ Function = 'Get-PowerPlatformTenantIsolationRest'; Product = 'powerplatform'; Method = 'GET'; Path = "/providers/PowerPlatform.Governance/v1/tenants/$TenantId/tenantIsolationPolicy?api-version=2020-06-01" },
    @{ Function = 'Get-TeamsMeetingPolicyRest'; Product = 'teams'; Method = 'GET'; Path = '/Skype.Policy/configurations/TeamsMeetingPolicy' },
    @{ Function = 'Get-TeamsTenantFederationConfigurationRest'; Product = 'teams'; Method = 'GET'; Path = '/Skype.Policy/configurations/TenantFederationSettings' },
    @{ Function = 'Get-TeamsClientConfigurationRest'; Product = 'teams'; Method = 'GET'; Path = '/Skype.Policy/configurations/TeamsClientConfiguration' },
    @{ Function = 'Get-TeamsAppPermissionPolicyRest'; Product = 'teams'; Method = 'GET'; Path = '/Skype.Policy/configurations/TeamsAppPermissionPolicy' },
    @{ Function = 'Get-TeamsMeetingBroadcastPolicyRest'; Product = 'teams'; Method = 'GET'; Path = '/Skype.Policy/configurations/TeamsMeetingBroadcastPolicy' },
    @{ Function = 'Get-TeamsM365UnifiedTenantSettingsRest'; Product = 'teamsunified'; Method = 'GET'; Path = '/AdminAppCatalog/ps/v2/admin/unifiedApp/settings' },
    @{ Function = 'Get-PowerBITenantSettingsRest'; Product = 'powerbi'; Method = 'GET'; Path = '/v1/admin/tenantsettings' },
    # EXO and Security & Compliance post to the default (non-redirected) InvokeCommand endpoint.
    @{ Function = 'Invoke-EXORestMethod'; Product = 'exo'; Method = 'POST'; Path = "/adminapi/beta/$TenantId/InvokeCommand" },
    @{ Function = 'Invoke-EXORestMethod'; Product = 'securitysuite'; Method = 'POST'; Path = "/adminapi/beta/$TenantId/InvokeCommand" }
)

# SharePoint URLs use 'contoso' for the {domain} placeholder.
$serviceBaseUrls = @{
    sharepoint    = [ordered]@{ commercial = 'https://contoso-admin.sharepoint.com'; gcc = 'https://contoso-admin.sharepoint.com'; gcchigh = 'https://contoso-admin.sharepoint.us'; dod = 'https://contoso-admin.sharepoint-mil.us' }
    powerplatform = [ordered]@{ commercial = 'https://api.bap.microsoft.com'; gcc = 'https://gov.api.bap.microsoft.us'; gcchigh = 'https://high.api.bap.microsoft.us'; dod = 'https://api.appsplatform.us' }
    teams         = [ordered]@{ commercial = 'https://api.interfaces.records.teams.microsoft.com'; gcc = 'https://api.interfaces.records.teams.microsoft.com'; gcchigh = 'https://api.interfaces.records.gov.teams.microsoft.us'; dod = 'https://api.interfaces.records.gov.teams.microsoft.us' }
    teamsunified  = [ordered]@{ commercial = 'https://substrate.office.com'; gcc = 'https://substrate.office.com' }
    powerbi       = [ordered]@{ commercial = 'https://api.powerbi.com'; gcc = 'https://api.powerbigov.us'; gcchigh = 'https://api.high.powerbigov.us'; dod = 'https://api.mil.powerbigov.us' }
    exo           = [ordered]@{ commercial = 'https://outlook.office365.com'; gcc = 'https://outlook.office365.com'; gcchigh = 'https://outlook.office365.us'; dod = 'https://outlook-dod.office365.us' }
    securitysuite = [ordered]@{ commercial = 'https://ps.compliance.protection.outlook.com'; gcc = 'https://ps.compliance.protection.outlook.com'; gcchigh = 'https://ps.compliance.protection.office365.us'; dod = 'https://ps.compliance.protection.office365.us' }
}

# Build a case for each API in every environment its product supports
$combinedRestCases = [System.Collections.ArrayList]::new()
foreach ($testCase in $restApiCases) {
    foreach ($env in $serviceBaseUrls[$testCase.Product].GetEnumerator()) {
        $null = $combinedRestCases.Add(@{
            EnvName        = $env.Key
            Function       = $testCase.Function
            Product        = $testCase.Product
            ExpectedMethod = $testCase.Method
            ExpectedUri    = "$($env.Value)$($testCase.Path)"
            TenantId       = $TenantId
        })
    }
}

$coverageCase = @{ Covered = @($combinedRestCases | ForEach-Object { "$($_.Function)|$($_.EnvName)" }) }
$servicePrincipalRestCases = @(
    @{
        Function = 'Set-PowerPlatformAppRegistration'
        PathParameters = @{ AppID = '11111111-1111-1111-1111-111111111111' }
        ExpectedEndpoint = '/providers/Microsoft.BusinessAppPlatform/adminApplications/11111111-1111-1111-1111-111111111111?api-version=2020-10-01'
    },
    @{
        Function = 'Test-PowerPlatformAppRegistration'
        PathParameters = @{}
        ExpectedEndpoint = '/providers/Microsoft.BusinessAppPlatform/adminApplications?api-version=2020-10-01'
    }
)

Describe -Tag 'Utility' -Name 'Invoke-ScubaRestMethod API endpoints' {
    BeforeAll {
        # This Describe sits outside InModuleScope on purpose. InModuleScope binds to the Utility copy that existed at
        # discovery, and other test files remove that copy in AfterAll. The REST helpers then load a new copy, so a mock
        # applied to the old one never reaches them and the tests send real requests. Load Utility here so the helpers
        # and the mock below share the same loaded copy.
        Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../../../Modules/Utility/Utility.psm1') -Function Get-ScubaGearServiceEndpoint, Get-ScubaGearCatalog, Get-ScubaGearRestEndpoint -Force
        $HelperPath = Join-Path -Path $PSScriptRoot -ChildPath '../../../../Modules/Providers/ProviderHelpers'
        foreach ($Helper in 'SPORestHelper', 'PowerPlatformRestHelper', 'TeamsRestHelper', 'PowerBIRestHelper', 'EXORestHelper') {
            Import-Module (Join-Path -Path $HelperPath -ChildPath "$Helper.psm1") -Force
        }
        Mock -ModuleName Utility Invoke-RestMethod { return [pscustomobject]@{ value = @(); d = [pscustomobject]@{} } }

        # These tests use real service URLs and a fake token, so prove the mock is wired in before any of them run.
        # The .invalid host can never resolve, so a bypassed mock fails here instead of calling a live endpoint.
        $null = Get-SPOTenantRest -AdminUrl 'https://mock-wiring-check.invalid' -AccessToken 'tok'
        Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -eq 'https://mock-wiring-check.invalid/_api/SPO.Tenant'
        }
    }

    # Tests that each REST helper sends the expected URL and method. The base URL and path come from ScubaGearApiCatalog.json.
    It 'calls <ExpectedUri> with <ExpectedMethod> for <Function> in <EnvName>' -TestCases $combinedRestCases {
        param($EnvName, $Function, $Product, $ExpectedMethod, $ExpectedUri, $TenantId)

        # ExpectedMethod and ExpectedUri are only read inside the -ParameterFilter below, which PSScriptAnalyzer cannot see.
        $null = $ExpectedMethod, $ExpectedUri

        $BaseUrl = Get-ScubaGearServiceEndpoint -Product $Product -Environment $EnvName -Domain 'contoso'
        $Params = @{ AccessToken = 'tok' }
        switch ($Function) {
            'Get-SPOTenantRest' { $Params.AdminUrl = $BaseUrl }
            'Get-PowerPlatformTenantIsolationRest' { $Params.BaseUrl = $BaseUrl; $Params.TenantId = $TenantId }
            'Invoke-EXORestMethod' { $Params.ApiEndpoint = "$BaseUrl/adminapi/beta/$TenantId/InvokeCommand"; $Params.CmdletName = 'Get-OrganizationConfig' }
            default { $Params.BaseUrl = $BaseUrl }
        }

        $null = & $Function @Params

        Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -eq $ExpectedUri -and $Method -eq $ExpectedMethod -and $Headers['Authorization'] -eq 'Bearer tok'
        }
    }

    It 'resolves the catalog endpoint for <Function>' -TestCases $servicePrincipalRestCases {
        param($Function, $PathParameters, $ExpectedEndpoint)

        Get-ScubaGearRestEndpoint -FunctionName $Function -PathParameters $PathParameters |
            Should -Be $ExpectedEndpoint
    }

    It 'covers every provider REST helper in the catalog for each supported environment' -TestCases @($coverageCase) {
        param($Covered)

        # ServicePrincipal's registration calls have dedicated endpoint contract tests above and in its support tests.
        $Missing = Get-ScubaGearCatalog | Where-Object {
            $_.entryType -eq 'restHelper' -and
            $_.functionName -notin @('Set-PowerPlatformAppRegistration', 'Test-PowerPlatformAppRegistration')
        } | ForEach-Object {
            $Entry = $_
            $Entry.supportedEnv | ForEach-Object { "$($Entry.functionName)|$_" }
        } | Where-Object { $_ -notin $Covered }

        $Missing | Should -BeNullOrEmpty -Because 'each provider REST helper and environment should have an expected URL above'
    }

    Context 'Retry when throttled' {
        BeforeAll {
            function New-RestHelperParams {
                param($Function, $BaseUrl, $TenantId)
                $Params = @{ AccessToken = 'tok' }
                switch ($Function) {
                    'Get-SPOTenantRest' { $Params.AdminUrl = $BaseUrl }
                    'Get-PowerPlatformTenantIsolationRest' { $Params.BaseUrl = $BaseUrl; $Params.TenantId = $TenantId }
                    'Invoke-EXORestMethod' { $Params.ApiEndpoint = "$BaseUrl/adminapi/beta/$TenantId/InvokeCommand"; $Params.CmdletName = 'Get-OrganizationConfig' }
                    default { $Params.BaseUrl = $BaseUrl }
                }
                return $Params
            }
        }

        # Every provider REST helper must hold off and retry on HTTP 429 instead of failing the check on the first throttle.
        # The first response asks for an enormous wait, which must be shortened to the helper's cap before the retry.
        # Exchange Online keeps its original settings (default 3600 second cap); the other helpers cap waits at 120 seconds.
        $RetryCases = @($combinedRestCases | Where-Object { $_.EnvName -eq 'commercial' } | ForEach-Object {
                $Case = $_.Clone()
                $Case.ExpectedWait = if ($Case.Function -eq 'Invoke-EXORestMethod') { 3600 } else { 120 }
                $Case
            })

        It 'retries once after an HTTP 429 and waits at most <ExpectedWait> seconds for <Function> (<Product>)' -TestCases $RetryCases {
            $BaseUrl = Get-ScubaGearServiceEndpoint -Product $Product -Environment 'commercial' -Domain 'contoso'
            $Params = New-RestHelperParams -Function $Function -BaseUrl $BaseUrl -TenantId $TenantId

            $script:ThrottledCalls = 0
            Mock -ModuleName Utility Invoke-RestMethod {
                $script:ThrottledCalls++
                if ($script:ThrottledCalls -eq 1) {
                    $Headers = [System.Net.WebHeaderCollection]::new()
                    $Headers.Add('Retry-After', '999999999')
                    $FakeResponse = [PSCustomObject]@{
                        StatusCode        = 429
                        StatusDescription = 'Status 429'
                        ContentType       = 'application/json'
                        ContentLength     = 0
                        Headers           = $Headers
                    }
                    $FakeResponse | Add-Member -MemberType ScriptMethod -Name GetResponseStream -Value { return $null }
                    $Failure = New-Object System.Exception 'Simulated HTTP 429'
                    $Failure | Add-Member -NotePropertyName Response -NotePropertyValue $FakeResponse -Force
                    throw $Failure
                }
                return [pscustomobject]@{ value = @(); d = [pscustomobject]@{} }
            }
            Mock -ModuleName Utility Start-Sleep { }

            $null = & $Function @Params -WarningAction SilentlyContinue

            Should -Invoke -ModuleName Utility Invoke-RestMethod -Times 2 -Exactly
            Should -Invoke -ModuleName Utility Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq $ExpectedWait }
        }
    }
}

AfterAll {
    Remove-Module SPORestHelper, PowerPlatformRestHelper, TeamsRestHelper, PowerBIRestHelper, EXORestHelper -Force -ErrorAction SilentlyContinue
}
