using module '..\ScubaConfig\ScubaConfig.psm1'

Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath "..\Utility")

function Get-RegoResult {
    <#
    .Description
    Given the Rego output for a specific test, determine the result (e.g. "Pass"/"Fail").
    .Functionality
    Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [object]
        $Test,

        [Parameter(Mandatory=$true)]
        [AllowNull()]
        [array]
        $MissingCommands,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [object]
        $Control
    )

    $Result = @{}
    if ($Control.MalformedDescription) {
        $Result.DisplayString = "Error"
        $Result.SummaryKey = "Errors"
        $Result.Details = "Report issue on <a href=`"$ScubaGitHubUrl/issues`" target=`"_blank`">GitHub</a>"
    }
    elseif ($Control.Deleted) {
        $Result.DisplayString = "-"
        $Result.SummaryKey = "-"
        $Result.Details = "-"
    }
    elseif ($MissingCommands.Count -gt 0) {
        $Result.DisplayString = "Error"
        $Result.SummaryKey = "Errors"
        # The Rego can supply ErrorDetails to explain a known failure and how to fix it
        if (-not [string]::IsNullOrEmpty($Test.ErrorDetails)) {
            $Result.Details = $Test.ErrorDetails
        }
        else {
            $MissingString = $MissingCommands -Join ", "
            $Result.Details = "This test depends on the following command(s) which did not execute successfully: $($MissingString). See terminal output for more details."
        }
    }
    elseif ($Test.RequirementMet) {
        $Result.DisplayString = "Pass"
        $Result.SummaryKey = "Passes"
        $Result.Details = $Test.ReportDetails
    }
    elseif ($Test.Criticality -eq "Should") {
        $Result.DisplayString = "Warning"
        $Result.SummaryKey = "Warnings"
        $Result.Details = $Test.ReportDetails
    }
    elseif ($Test.Criticality.EndsWith('3rd Party') -or $Test.Criticality.EndsWith('Not-Implemented')) {
        $Result.DisplayString = "N/A"
        $Result.SummaryKey = "Manual"
        $Result.Details = $Test.ReportDetails
    }
    else {
        $Result.DisplayString = "Fail"
        $Result.SummaryKey = "Failures"
        $Result.Details = $Test.ReportDetails
    }

    # Rego report details mark emphasis with markdown bold, which the HTML report does not render
    if (-not [string]::IsNullOrEmpty($Result.Details) -and $Result.Details.Contains('**')) {
        $Result.Details = Resolve-HTMLMarkdown -OriginalString $Result.Details -HTMLReplace "bold"
    }
    $Result
}

function Add-Annotation {
    <#
    .Description
    Adds the annotation provided by the user in the config file to the result details if applicable.
    .Functionality
    Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [hashtable]
        $Result,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [PSCustomObject]
        $Config,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ControlId
    )

    $Details = $Result.Details

    $UserComment = $Config.AnnotatePolicy.$ControlId.Comment
    $RemediationDateStr = $Config.AnnotatePolicy.$ControlId.RemediationDate
    $IncorrectResult = Get-IncorrectResult $Config $ControlId

    if ($IncorrectResult -and ($Result.DisplayString -eq "Fail" -or $Result.DisplayString -eq "Warning" -or $Result.DisplayString -eq "Pass")) {
        if ([string]::IsNullOrEmpty($UserComment)) {
            # Result marked incorrect, comment not provided
            Write-Warning "Config file marks the result for $($ControlId) as incorrect, but no justification provided."
            $Details = "Test result marked incorrect by user. <span class='comment-heading'>User justification not provided</span>"
        }
        else {
            # Result marked incorrect, comment provided
            $Details = "Test result marked incorrect by user. <span class='comment-heading'>User justification</span>`"$UserComment`""
        }
    }
    elseif (-not [string]::IsNullOrEmpty($UserComment)) {
        # Not incorrect, just regular case, add comment if provided
        $Details = $Result.Details + "<span class='comment-heading'>User comment</span>`"$UserComment`""
        if (-not [string]::IsNullOrEmpty($RemediationDateStr)) {
            $Details = $Details + "<span class='comment-heading'>Anticipated remediation date</span>`"$RemediationDateStr`""
            # Warn if the remediation date is passed and it's still not passing
            $Now = Get-Date
            try {
                $RemediationDate = Get-Date -Date $RemediationDateStr
                if ($RemediationDate -lt $Now -and ($Result.DisplayString -eq "Fail" -or $Result.DisplayString -eq "Warning")) {
                    $Warning = "Anticipated remediation date for $($ControlId), $RemediationDateStr, has passed."
                    Write-Warning $Warning
                }
            }
            catch {
                $Warning = "Error parsing the remediation date for $($ControlId), $RemediationDateStr. "
                $Warning += "The expected format is yyyy-mm-dd."
                Write-Warning $Warning
            }
        }
    }
    else {
        # In all other cases return the details unchanged
        $Details = $Result.Details
    }

    $Details
}

function New-Report {
     <#
    .Description
    This function creates the individual HTML/json reports using the RegoOutput.json.
    Output will be stored as HTML/json files in the InvidualReports folder in the OutPath Folder.
    The report Home page and link tree will be named BaselineReports.html
    .Functionality
    Internal
    .Notes
    The BaselineName default values are pulled from the ScubaConfig schema.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [ValidateScript({ $_ -cin [ScubaConfig]::GetProductBaselineNames() })]
        [string]
        $BaselineName,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $FullName,

        # The location to save the html report in.
        [Parameter(Mandatory=$true)]
        [ValidateScript({Test-Path -LiteralPath $_ -PathType Container})]
        [ValidateNotNullOrEmpty()]
        [string]
        $IndividualReportPath,

        # The location to save the html report in.
        [Parameter(Mandatory=$true)]
        [ValidateScript({Test-Path -LiteralPath $_ -PathType Container})]
        [ValidateScript({Test-Path -IsValid $_})]
        [string]
        $OutPath,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OutProviderFileName,

        [Parameter(Mandatory=$true)]
        [ValidateScript({Test-Path -IsValid $_})]
        [string]
        $OutRegoFileName,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [switch]
        $DarkMode,

        [Parameter(Mandatory=$true)]
        [ValidateNotNull()]
        [object]
        $SecureBaselines
    )
    # Retrieve the Scuba GitHub URL from the configuration schema
    $ScubaGitHubUrl = [ScubaConfig]::GetScubaGitHubUrl()

    $ProductSecureBaseline = $SecureBaselines.$BaselineName

    $FileName = Join-Path -Path $OutPath -ChildPath "$($OutProviderFileName).json"
    if (-not (Test-Path -LiteralPath $FileName -PathType Leaf)) {
        throw "Provider settings file not found at '$FileName'. Verify the output path is accessible and does not contain issues (e.g., Some paths with spaces may require specifying an explicit -OutPath)."
    }
    $SettingsExport =  Get-Utf8NoBom -FilePath $FileName | ConvertFrom-Json

    $FileName = Join-Path -Path $OutPath -ChildPath "$($OutRegoFileName).json"
    if (-not (Test-Path -LiteralPath $FileName -PathType Leaf)) {
        throw "Rego output file not found at '$FileName'. The OPA evaluation may have failed for all products. If the module is installed in a folder with spaces in the path, try specifying an explicit -OutPath to a local directory without spaces."
    }
    $RegoOutput =  Get-Utf8NoBom -FilePath $FileName | ConvertFrom-Json

    $Fragments = @()

    # Track which indicator types are used in this report for dynamic legend generation
    $UsedIndicatorTypes = @{}

    $MetaData += [pscustomobject]@{
        "Tenant Display Name" = $SettingsExport.tenant_details.DisplayName;
        "Tenant Domain Name" = $SettingsExport.tenant_details.DomainName;
        "Report Date" = $SettingsExport.date;
        "Baseline Version" = $SettingsExport.baseline_version;
        "Module Version" = $SettingsExport.module_version
    }

    # Json version of the product-specific report
    $ReportJson = @{
        "MetaData" = $MetaData
        "Results" = @()
    };

    $MetaDataTable = $MetaData | ConvertTo-HTML -Fragment
    # Join into single string to ensure it stays as one element in $Fragments
    $MetaDataTable = ($MetaDataTable -join "`n") -replace '^(.*?)<table>','<table id="tenant-data" style = "text-align:center;">'
    $Fragments += $MetaDataTable
    $ReportSummary = @{
        "Warnings" = 0;
        "Failures" = 0;
        "Passes" = 0;
        "Omits" = 0;
        "IncorrectResults" = 0;
        "Manual" = 0;
        "Errors" = 0;
        "Date" = $SettingsExport.date;
        "AnnotatedFailedPolicies" = @{};
    }

    foreach ($BaselineGroup in $ProductSecureBaseline) {
        $Fragment = @()

        foreach ($Control in $BaselineGroup.Controls){

            $Test = $RegoOutput | Where-Object -Property PolicyId -eq $Control.Id

            # Generate indicator HTML for this control and track which types are used
            $IndicatorHtml = Get-IndicatorHtml -Indicators $Control.Indicators -BaselineName $BaselineName -ModuleVersion $SettingsExport.module_version
            $RequirementWithIndicators = $Control.Value + $IndicatorHtml

            # Track indicator types for legend generation
            foreach ($Indicator in $Control.Indicators) {
                if (-not [string]::IsNullOrEmpty($Indicator.Type)) {
                    $UsedIndicatorTypes[$Indicator.Type] = $true
                }
            }

            if ($null -ne $Test){
                $MissingCommands = $Test.Commandlet | Where-Object {$SettingsExport."$($BaselineName)_successful_commands" -notcontains $_}

                $Result = Get-RegoResult -Test $Test -MissingCommands $MissingCommands -Control $Control

                $Config = $SettingsExport.scuba_config

                # Save the original result details before any annotations are added. (Add-Annotation below modifies the contents of the details field)
                $OriginalDetails = $Result.Details

                # Add annotation if applicable
                $Result.Details = Add-Annotation -Result $Result -Config $Config -ControlId $Control.Id

                # Point failing controls at the table showing the policies they were evaluated against
                $Result.Details += Get-PolicyTableLinkHtml -BaselineName $BaselineName -Test $Test -DisplayString $Result.DisplayString

                # Declare annotation fields at the top level. If they exist, these fields need to be included
                # in the control object regardless if the control is omitted, incorrect, or normal
                $PolicyComment = $Config.AnnotatePolicy.$($Control.Id).Comment
                $RemediationDate = $Config.AnnotatePolicy.$($Control.Id).RemediationDate

                $Comments = @()
                if (-not [string]::IsNullOrEmpty($PolicyComment)) { $Comments += $PolicyComment }

                # Check if the config file indicates the control should be omitted
                $Omit = Get-OmissionState $Config $Control.Id
                if ($Omit) {
                    $ReportSummary.Omits += 1
                    $OmitRationale = $Config.OmitPolicy.$($Control.Id).Rationale
                    $OmitExpiration = $Config.OmitPolicy.$($Control.Id).Expiration

                    if(-not [string]::IsNullOrEmpty($OmitRationale)) { $Comments += $OmitRationale }

                    if ([string]::IsNullOrEmpty($OmitRationale)) {
                        Write-Warning "Config file indicates omitting $($Control.Id), but no rationale provided."
                        $Details = "Test omitted by user. <span class='comment-heading'>User justification not provided</span>"
                    }
                    else {
                        $Details = "Test omitted by user. <span class='comment-heading'>User justification</span>`"$OmitRationale`""
                    }
                    $Fragment += [pscustomobject]@{
                        "Control ID"=$Control.Id
                        "Requirement"=$RequirementWithIndicators
                        "Result"= "Omitted"
                        "Criticality"= $Test.Criticality
                        "Details"= $Details
                        "NearMisses"=@($Test.NearMisses)
                        "OmittedEvaluationResult"=$Result.DisplayString
                        "OmittedEvaluationDetails"=$Result.Details
                        "IncorrectResult"="N/A"
                        "IncorrectDetails"="N/A"
                        "OriginalResult"=$Result.DisplayString
                        "OriginalDetails"=$OriginalDetails
                        "Comments"=$Comments
                        # Use null to clearly indicate absence of a date rather than the string "N/A"
                        "ResolutionDate"= if ([string]::IsNullOrEmpty($OmitExpiration)) {$null} else {$OmitExpiration}
                    }
                    continue
                }

                # If the user commented on a failed control, save the comment to the failed control to comment mapping
                $IncorrectResult = Get-IncorrectResult $Config $Control.Id
                if ($Result.DisplayString -eq "Fail") {
                    $ReportSummary["AnnotatedFailedPolicies"][$Control.Id] = @{}
                    $ReportSummary["AnnotatedFailedPolicies"][$Control.Id].IncorrectResult = $IncorrectResult
                    $ReportSummary["AnnotatedFailedPolicies"][$Control.Id].Comment = $PolicyComment
                    $ReportSummary["AnnotatedFailedPolicies"][$Control.Id].RemediationDate = $RemediationDate
                }

                # Handle incorrect result
                if ($IncorrectResult -and ($Result.DisplayString -eq "Fail" -or $Result.DisplayString -eq "Warning" -or $Result.DisplayString -eq "Pass")) {
                    $ReportSummary.IncorrectResults += 1
                    $Fragment += [pscustomobject]@{
                        "Control ID"=$Control.Id
                        "Requirement"=$RequirementWithIndicators
                        "Result"= "Incorrect result"
                        "Criticality"= $Test.Criticality
                        "Details"= $Result.Details
                        "NearMisses"=@($Test.NearMisses)
                        "OmittedEvaluationResult"="N/A"
                        "OmittedEvaluationDetails"="N/A"
                        "IncorrectResult"=$Result.DisplayString
                        "IncorrectDetails"=$OriginalDetails
                        "OriginalResult"=$Result.DisplayString
                        "OriginalDetails"=$OriginalDetails
                        "Comments"=$Comments
                        # Use null to clearly indicate absence of a date rather than the string "N/A"
                        "ResolutionDate"= if ([string]::IsNullOrEmpty($RemediationDate)) {$null} else {$RemediationDate}
                    }
                    continue
                }

                # This is the typical case, the test result is not missing, omitted, or incorrect
                $ReportSummary[$Result.SummaryKey] += 1
                $Fragment += [pscustomobject]@{
                    "Control ID"=$Control.Id
                    "Requirement"=$RequirementWithIndicators
                    "Result"= $Result.DisplayString
                    "Criticality"=if ($Control.Deleted -or $Control.MalformedDescription) {"-"} else {$Test.Criticality}
                    "Details"= $Result.Details
                    "NearMisses"=@($Test.NearMisses)
                    "OmittedEvaluationResult"="N/A"
                    "OmittedEvaluationDetails"="N/A"
                    "IncorrectResult"="N/A"
                    "IncorrectResultDetails"="N/A"
                    "OriginalResult"=$Result.DisplayString
                    "OriginalDetails"=$OriginalDetails
                    "Comments"=$Comments
                    # Use null to clearly indicate absence of a date rather than the string "N/A"
                    "ResolutionDate"= if ([string]::IsNullOrEmpty($RemediationDate)) {$null} else {$RemediationDate}
                }
            }
            else {
                # The test result is missing
                $ReportSummary.Errors += 1
                $ControlResult = "Error - Test results missing"
                $ControlDetails = "Report issue on <a href=`"$ScubaGitHubUrl/issues`" target=`"_blank`">GitHub</a>"
                $Fragment += [pscustomobject]@{
                    "Control ID"=$Control.Id
                    "Requirement"=$RequirementWithIndicators
                    "Result"= $ControlResult
                    "Criticality"= "-"
                    "Details"= $ControlDetails
                    "OmittedEvaluationResult"="N/A"
                    "OmittedEvaluationDetails"="N/A"
                    "IncorrectResult"="N/A"
                    "IncorrectResultDetails"="N/A"
                    "OriginalResult"=$ControlResult
                    "OriginalDetails"=$ControlDetails
                    "Comments"=$Comments
                    "ResolutionDate"= if ([string]::IsNullOrEmpty($RemediationDate)) {$null} else {$RemediationDate}
                }
                Write-Warning -Message "WARNING: No test results found for Control Id $($Control.Id)"
            }
        }

        # Build the markdown links for each policy table, append as a child inside header tags
        # Example: "AAD-1 Legacy Authentication"
        $Number = $BaselineName.ToUpper() + '-' + $BaselineGroup.GroupNumber
        $Name = $BaselineGroup.GroupName
        $GroupAnchor = New-MarkdownAnchor -GroupNumber $BaselineGroup.GroupNumber -GroupName $BaselineGroup.GroupName
        $GroupReferenceURL = "$($ScubaGitHubUrl)/blob/v$($SettingsExport.module_version)/PowerShell/ScubaGear/baselines/$($BaselineName.ToLower()).md$GroupAnchor"
        $MarkdownLink = "<a class='control_group' href=`"$($GroupReferenceURL)`" target=`"_blank`">$Name</a>"
        # Create a version of the object without the omitted evaluation keys, otherwise they
        # would show up as columns on the HTML report.
        $FragmentWithoutOmitted = $Fragment | ForEach-Object -Process {[pscustomobject]@{
            "Control ID" = $_."Control ID";
            "Requirement" = $_."Requirement";
            "Result" = $_."Result";
            "Criticality" = $_."Criticality";
            "Details" = $_."Details";
        }}
        $Fragments += $FragmentWithoutOmitted | ConvertTo-Html -PreContent "<h2>$Number $MarkdownLink</h2>" -Fragment

        # Package Assessment Report into Report JSON by Policy Group
        $ReportJson.Results += [pscustomobject]@{
            GroupName = $BaselineGroup.GroupName;
            GroupNumber = $BaselineGroup.GroupNumber;
            GroupReferenceURL = $GroupReferenceURL;
            Controls = $Fragment;
        }

        # Regex will filter out any <table> tags without an id attribute (replace new fragments only, not <table> tags which have already been modified)
        $Fragments = $Fragments -replace ".*(<table(?![^>]+id)*>)", "<table class='policy-data' id='$Number'>"
    }

    # Craft the json report
    $ReportJson.ReportSummary = $ReportSummary
    $JsonFileName = Join-Path -Path $IndividualReportPath -ChildPath "$($BaselineName)Report.json"
    $ReportJson = ConvertTo-Json @($ReportJson) -Depth 10

    # ConvertTo-Json for some reason converts the <, >, and ' characters into unicode escape sequences.
    # Convert those back to ASCII.
    $ReportJson = $ReportJson.replace("\u003c", "<")
    $ReportJson = $ReportJson.replace("\u003e", ">")
    $ReportJson = $ReportJson.replace("\u0027", "'")
    $ReportJson | Out-File -LiteralPath $JsonFileName

    # Finish building the html report
    $Title = "$($FullName) Baseline Report"
    $AADWarning = "The ScubaGear configuration file provides the capability to exclude specific users or groups from some of the Entra ID policy checks.
    Exclusions must only be used if they are approved within an organization's security risk acceptance process.
    See <a href=`"$($ScubaGitHubUrl)/blob/v$($SettingsExport.module_version)/docs/configuration/configuration.md#entra-id-configuration`" target=`"_blank`">this section in the product documentation</a>
    for a list of the policies that accept exclusions and the instructions for setting up exclusions in the configuration file.
    <i>Exclusions can introduce grave risks to your system and must be managed carefully.</i>"
    $NoWarning = "<br/>"
    Add-Type -AssemblyName System.Web

    $ReporterPath = $PSScriptRoot
    $ReportHTMLPath = Join-Path -Path $ReporterPath -ChildPath "IndividualReport"
    $ReportHTML = (Get-Content $(Join-Path -Path $ReportHTMLPath -ChildPath "IndividualReport.html")) -Join "`n"
    $ReportHTML = $ReportHTML.Replace("{TITLE}", $Title)
    $BaselineURL = "<a href=`"$($ScubaGitHubUrl)/blob/v$($SettingsExport.module_version)/PowerShell/ScubaGear/baselines/$($BaselineName.ToLower()).md`" target=`"_blank`"><h3 style=`"width: 100px;`">Baseline Documents</h3></a>"
    $ReportHTML = $ReportHTML.Replace("{BASELINE_URL}", $BaselineURL)

    # Generate the indicator legend dynamically based on indicators used in this report
    # BOD 25-01 is listed first, then the rest are in alphabetical order
    $IndicatorDefinitions = @{
        "bod" = @{
            Name = "BOD 25-01 Requirement"
            Description = "Required by CISA BOD 25-01"
            Order = 0  # BOD always first
        }
        "automated" = @{
            Name = "Automated Check"
            Description = "Automatically verified by ScubaGear"
            Order = 1
        }
        "configurable" = @{
            Name = "Configurable"
            Description = "Customizable via config file"
            Order = 2
        }
        "manual" = @{
            Name = "Manual"
            Description = "Requires manual verification"
            Order = 3
        }
        "requires-config" = @{
            Name = "Requires Configuration"
            Description = "Config file required for check"
            Order = 4
        }
    }

    # Build the legend HTML only with indicators that are used in this report
    $IndicatorLegendItems = ""
    if ($UsedIndicatorTypes.Count -gt 0) {
        # Sort: BOD first (order 0), then rest alphabetically by name
        $SortedTypes = $UsedIndicatorTypes.Keys | Sort-Object {
            $def = $IndicatorDefinitions[$_]
            if ($def.Order -eq 0) { "0" } else { $def.Name }
        }

        foreach ($Type in $SortedTypes) {
            $Def = $IndicatorDefinitions[$Type]
            if ($null -ne $Def) {
                $IndicatorLegendItems += @"

    <div class="indicator-legend-item">
        <span class="indicator indicator-$Type">$($Def.Name)</span>
        <span>$($Def.Description)</span>
    </div>
"@
            }
        }
    }

    # Only show legend if there are indicators to display
    # Insert the legend into $Fragments right after the metadata table (index 0)
    if ($IndicatorLegendItems -ne "") {
        $IndicatorLegend = @"
<div class="indicator-legend">
    <span class="indicator-legend-title">Policy Indicators:</span>$IndicatorLegendItems
</div>
"@
        # Insert legend after the first element (metadata table)
        $Fragments = @($Fragments[0]) + @($IndicatorLegend) + @($Fragments[1..($Fragments.Length-1)])
    }

    # Handle AAD-specific reporting
    if ($BaselineName -eq "aad") {
        # The template HTML files contain embedded expressions (e.g., {AADWARNING}) which act as placeholders for where dynamic content is inserted.
        # This allows us to dynamically inject generated HTML sections into the final report output.
        $BaselineSectionUrl = "$($ScubaGitHubUrl)/blob/v$($SettingsExport.module_version)/PowerShell/ScubaGear/baselines/aad.md#2-risk-based-policies"
        $P2CoverageWarning = Get-P2LicenseCoverageWarning -SettingsExport $SettingsExport -BaselineUrl $BaselineSectionUrl
        if ($P2CoverageWarning) {
            $AADWarning += "<br/><br/>$P2CoverageWarning"
        }
        $ReportHTML = $ReportHTML.Replace("{AADWARNING}", $AADWarning)

        # Only the AAD baseline will contain CAP data, otherwise $CapJson is set to null.
        # Provider exports created by older versions of ScubaGear may lack these keys. ConvertTo-Json
        # cannot serialize $null in PowerShell 5.1; it writes an error and leaves the variable empty,
        # which produces an empty JSON data island that breaks the report's JavaScript. Fall back to
        # the JSON literal "null", which the report scripts already handle.
        $CapJson = if ($null -ne $SettingsExport.cap_table_data) {
            ConvertTo-Json $SettingsExport.cap_table_data
        }
        else { "null" }

        # Same for risky applications, third-party service principals, and severity score weights
        $RiskyAppsJson = if ($null -ne $SettingsExport.risky_applications) {
            ConvertTo-Json $SettingsExport.risky_applications -Depth 5
        }
        else { "null" }
        $RiskyThirdPartySPJson = if ($null -ne $SettingsExport.risky_third_party_service_principals) {
            ConvertTo-Json $SettingsExport.risky_third_party_service_principals -Depth 5
        }
        else { "null" }
        $SeverityScoreWeightsJson = if ($null -ne $SettingsExport.severity_score_weights) {
            ConvertTo-Json $SettingsExport.severity_score_weights -Depth 5
        }
        else { "null" }

        # Load the CSV file
        $csvPath = Join-Path -Path $PSScriptRoot -ChildPath "MicrosoftLicenseToProductNameMappings.csv"
        $csvData = Import-Csv -Path $csvPath

        $LicenseInfoArray = $SettingsExport.license_information | ForEach-Object {

            $SkuID = $_.SkuId
            # Find the corresponding product name
            $matchingRow = $csvData | Where-Object { $_.GUID -eq $SkuID } | Select-Object -First 1
            $productName = "Unknown SKU Name"
            if ($matchingRow) {
                $productName = $matchingRow.'Product_Display_Name'
            }
            # Create a custom object with relevant properties
            [pscustomobject]@{
                "Product Name" = $productName
                "License SKU Identifier" = $_.SkuPartNumber
                "Licenses in Use" = $_.ConsumedUnits
                "Total Licenses" = $_.PrepaidUnits.Enabled
            }
        }
        # Convert the custom objects to an HTML table
        $LicenseTable = $LicenseInfoArray | ConvertTo-Html -As Table -Fragment
        $LicenseTable = $LicenseTable -replace '^(.*?)<table>','<table id="license-info" style = "text-align:center;">'

        # Create a section header for the licensing information
        $LicensingHTML = "<h2>Tenant Licensing Information</h2>" + $LicenseTable
        $ReportHTML = $ReportHTML.Replace("{LICENSING_INFO}", $LicensingHTML)

        if ($null -ne $SettingsExport -and $null -ne $SettingsExport.privileged_service_principals) {

            # Create a section for privileged service principals
            $privilegedServicePrincipalsTable = $SettingsExport.privileged_service_principals.psobject.properties | ForEach-Object {
                $principal = $_.Value
                [pscustomobject]@{
                    "Display Name" = $principal.DisplayName
                    "Service Principal ID" = $principal.ServicePrincipalId
                    "Roles" = ($principal.roles -join ", ")
                    "App ID" = $principal.AppId

                }
            } | ConvertTo-Html -Fragment

            $privilegedServicePrincipalsTable = $privilegedServicePrincipalsTable -replace '^(.*?)<table>', '<table id="privileged-service-principals" style="text-align:center;">'

            # Create a section header for the service principal information
            $privilegedServicePrincipalsTableHTML = "<h2>Service Principals with Privileged Role Assignments</h2>" + $privilegedServicePrincipalsTable
            $ReportHTML = $ReportHTML.Replace("{SERVICE_PRINCIPAL}", $privilegedServicePrincipalsTableHTML)
        }
        else {
            $ReportHTML = $ReportHTML.Replace("{SERVICE_PRINCIPAL}", "")
        }

        if ($null -ne $SettingsExport -and $null -ne $SettingsExport.privileged_users) {

            # Create a section for users with privileged roles
            $privilegedUsersTable = $SettingsExport.privileged_users.psobject.properties |
                ForEach-Object { $_.Value } |
                Sort-Object @{
                    Expression = { 'Global Administrator' -notin $_.roles }
                }, DisplayName |
                ForEach-Object {
                    $user = $_
                    [pscustomobject]@{
                        "Display Name" = $user.DisplayName
                        "Object ID" = $user.id
                        "Roles" = ($user.roles -join ", ")
                        "On-Prem Immutable ID" = $user.OnPremisesImmutableId
                    }
                } | ConvertTo-Html -Fragment

            $privilegedUsersTable = $privilegedUsersTable -replace '^(.*?)<table>', '<table id="privileged-users" style="text-align:center;">'

            # Create a section header for the privileged user information
            $privilegedUsersTableHTML = "<h2>Users with Privileged Roles</h2>" + $privilegedUsersTable
            $ReportHTML = $ReportHTML.Replace("{PRIVILEGED_USERS}", $privilegedUsersTableHTML)
        }
        else {
            $ReportHTML = $ReportHTML.Replace("{PRIVILEGED_USERS}", "")
        }
    }
    else {
        $ReportHTML = $ReportHTML.Replace("{AADWARNING}", $NoWarning)
        $ReportHTML = $ReportHTML.Replace("{LICENSING_INFO}", "")
        $ReportHTML = $ReportHTML.Replace("{SERVICE_PRINCIPAL}", "")
        $ReportHTML = $ReportHTML.Replace("{PRIVILEGED_USERS}", "")
        $CapJson = "null"
        $RiskyAppsJson = "null"
        $RiskyThirdPartySPJson = "null"
        $SeverityScoreWeightsJson = "null"
    }

    # Handle SecuritySuite-specific reporting
    if ($BaselineName -eq "securitysuite") {
        $SecuritySuiteConfig = $SettingsExport.scuba_config.SecuritySuite
        $SensitiveUserConfig = $SecuritySuiteConfig.'MS.SECURITYSUITE.2.1v1'
        $PartnerDomainConfig = $SecuritySuiteConfig.'MS.SECURITYSUITE.2.3v1'
        $SensitiveUsers = @()
        if ($null -ne $SensitiveUserConfig -and $null -ne $SensitiveUserConfig.SensitiveUsers) {
            $SensitiveUsers = @($SensitiveUserConfig.SensitiveUsers)
        }

        $PartnerDomains = @()
        if ($null -ne $PartnerDomainConfig -and $null -ne $PartnerDomainConfig.PartnerDomains) {
            $PartnerDomains = @($PartnerDomainConfig.PartnerDomains)
        }

        $SensitiveUsersJson = ConvertTo-Json @($SensitiveUsers)
        $PartnerDomainsJson = ConvertTo-Json @($PartnerDomains)
        $AntiPhishPoliciesJson = ConvertTo-Json @($SettingsExport.anti_phish_policies) -Depth 5
        $AntiPhishRulesJson = ConvertTo-Json @($SettingsExport.anti_phish_rules) -Depth 5
        $AntiSpamPoliciesJson = ConvertTo-Json @($SettingsExport.hosted_content_filter_policies) -Depth 5
        $AntiSpamRulesJson = ConvertTo-Json @($SettingsExport.hosted_content_filter_rules) -Depth 5
        $OutboundSpamPoliciesJson = ConvertTo-Json @($SettingsExport.outbound_spam_policies) -Depth 5
        $OutboundSpamRulesJson = ConvertTo-Json @($SettingsExport.outbound_spam_rules) -Depth 5
        $AntiMalwarePoliciesJson = ConvertTo-Json @($SettingsExport.anti_malware_policies) -Depth 5
        $AntiMalwareRulesJson = ConvertTo-Json @($SettingsExport.anti_malware_rules) -Depth 5
        $ProtectionPolicyRulesJson = ConvertTo-Json @($SettingsExport.protection_policy_rules) -Depth 5
        $AcceptedDomainsJson = ConvertTo-Json @($SettingsExport.accepted_domains) -Depth 5
    }
    else {
        $SensitiveUsersJson = "null"
        $PartnerDomainsJson = "null"
        $AntiPhishPoliciesJson = "null"
        $AntiPhishRulesJson = "null"
        $AntiSpamPoliciesJson = "null"
        $AntiSpamRulesJson = "null"
        $OutboundSpamPoliciesJson = "null"
        $OutboundSpamRulesJson = "null"
        $AntiMalwarePoliciesJson = "null"
        $AntiMalwareRulesJson = "null"
        $ProtectionPolicyRulesJson = "null"
        $AcceptedDomainsJson = "null"
    }

    # Handle EXO-specific reporting
    if ($BaselineName -eq "exo") {
        $LogHtml = "<hr><h2 id=`"dns-logs`">DNS Logs</h2>"
        $LogHtml += "<p>DNS queries ScubaGear made while identifying SPF, DKIM, and `
        DMARC records. Note: if DNS queries unexepectedly return 0 txt records, it `
        may be a sign the system-default resolver is unable to resolve the domain `
        names (e.g., due to a split horizon setup).</p>"
        $LogTypes = @("SPF", "DKIM", "DMARC")
        foreach ($LogType in $LogTypes) {
            $LogHtml += "<div class='dns-logs'>"
            $LogHtml += "<h3>$LogType</h3>"
            $DnsLogs = @()
            foreach ($Domain in $SettingsExport."$($LogType.ToLower())_records") {
                foreach ($DnsQuery in $Domain.log) {
                    $TruncatedAnswers = @()
                    $Qname = $DnsQuery.query_name
                    # Inserting the &#8203; tells the browser it can break these "words"
                    # where ever it needs to. There are some really long domain names
                    # and one-word txt records (e.g., DKIM records) that would really
                    # skew the table otherwise
                    $Qname = $($Qname -split '(.)') -join "&#8203;"
                    foreach ($Answer in $DnsQuery.query_answers) {
                        $TruncatedAnswers += $($Answer -split '(.)') -join "&#8203;"
                    }
                    $Answers = $TruncatedAnswers -join "<br>"
                    $DnsLogs += [pscustomobject]@{
                        "Query Name"=$Qname;
                        "Query Method"=$DnsQuery.query_method;
                        "Summary"=$DnsQuery.query_result;
                        "Answers"=$Answers;
                    }
                }
            }
            $LogTable = $DnsLogs | ConvertTo-Html -As Table -Fragment
            # Add CSS class to get alternating row colors
            $LogTable = $LogTable.Replace("<table>", "<table class='alternating dns-table'>")
            $LogHtml += $LogTable
            $LogHtml += "</div>"
        }
        $ReportHTML = $ReportHTML.Replace("{DNS_LOGS}", $LogHTML)
    }
    else {
        $ReportHTML = $ReportHTML.Replace("{DNS_LOGS}", "")
    }

    # Inject CSS into individual HTML report template
    $CssPath = Join-Path -Path $ReporterPath -ChildPath "styles" -ErrorAction "Stop"
    $MainCSS = Get-Content (Join-Path -Path $CssPath -ChildPath "Main.css") -Raw
    $ReportHTML = $ReportHTML.Replace("{MAIN_CSS}", "<style>`n $($MainCSS) `n</style>")

    $JsonScriptTags = @(
        "<script type='application/json' id='dark-mode-flag'> $($DarkMode.ToString().ToLower()) </script>"
        "<script type='application/json' id='cap-json'> $($CapJson) </script>"
        "<script type='application/json' id='risky-apps-json'> $($RiskyAppsJson) </script>"
        "<script type='application/json' id='risky-third-party-sp-json'> $($RiskyThirdPartySPJson) </script>"
        "<script type='application/json' id='severity-score-weights-json'> $($SeverityScoreWeightsJson) </script>"
        "<script type='application/json' id='securitysuite-sensitive-users-json'> $($SensitiveUsersJson) </script>"
        "<script type='application/json' id='securitysuite-partner-domains-json'> $($PartnerDomainsJson) </script>"
        "<script type='application/json' id='securitysuite-anti-phish-policies-json'> $($AntiPhishPoliciesJson) </script>"
        "<script type='application/json' id='securitysuite-anti-phish-rules-json'> $($AntiPhishRulesJson) </script>"
        "<script type='application/json' id='securitysuite-anti-spam-policies-json'> $($AntiSpamPoliciesJson) </script>"
        "<script type='application/json' id='securitysuite-anti-spam-rules-json'> $($AntiSpamRulesJson) </script>"
        "<script type='application/json' id='securitysuite-outbound-spam-policies-json'> $($OutboundSpamPoliciesJson) </script>"
        "<script type='application/json' id='securitysuite-outbound-spam-rules-json'> $($OutboundSpamRulesJson) </script>"
        "<script type='application/json' id='securitysuite-anti-malware-policies-json'> $($AntiMalwarePoliciesJson) </script>"
        "<script type='application/json' id='securitysuite-anti-malware-rules-json'> $($AntiMalwareRulesJson) </script>"
        "<script type='application/json' id='securitysuite-protection-policy-rules-json'> $($ProtectionPolicyRulesJson) </script>"
        "<script type='application/json' id='securitysuite-accepted-domains-json'> $($AcceptedDomainsJson) </script>"
    ) -join "`n"
    $ReportHTML = $ReportHTML.Replace("{JSON_SCRIPT_TAGS}", $JsonScriptTags)

    # Load JS files
    $ScriptsPath = Join-Path -Path $ReporterPath -ChildPath "scripts" -ErrorAction "Stop"
    $IndividualReportJS = Get-Content (Join-Path -Path $ScriptsPath -ChildPath "IndividualReport.js") -Raw
    $UtilsJS = Get-Content (Join-Path -Path $ScriptsPath -ChildPath "Utils.js") -Raw
    $TableFunctionsJS = Get-Content (Join-Path -Path $ScriptsPath -ChildPath "TableFunctions.js") -Raw
    $EXOFunctionsJS = Get-Content (Join-Path -Path $ScriptsPath -ChildPath "EXOTableFunctions.js") -Raw
    $AADFunctionsJS = Get-Content (Join-Path -Path $ScriptsPath -ChildPath "AADTableFunctions.js") -Raw
    $SecuritySuiteFunctionsJS = Get-Content (Join-Path -Path $ScriptsPath -ChildPath "SecuritySuiteTableFunctions.js") -Raw
    $KeyValueListFunctionsJS = Get-Content (Join-Path -Path $ScriptsPath -ChildPath "KeyValueListFunctions.js") -Raw

    $JSFiles = @(
        $IndividualReportJS
        $UtilsJS
        $TableFunctionsJS
        $EXOFunctionsJS
        $AADFunctionsJS
        $SecuritySuiteFunctionsJS
        $KeyValueListFunctionsJS
    ) -join "`n"

    $ReportHTML = $ReportHTML.Replace("{JS_FILES}", "<script>`n $($JSFiles) `n</script>")
    $ReportHTML = $ReportHTML.Replace("{TABLES}", $Fragments)
    $FileName = Join-Path -Path $IndividualReportPath -ChildPath "$($BaselineName)Report.html"
    [System.Web.HttpUtility]::HtmlDecode($ReportHTML) | Out-File -LiteralPath $FileName

    $ReportSummary
}

function Get-OmissionState {
    <#
    .Description
    Determine if the supplied control was marked for omission in the config file.
    .Functionality
    Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [PSCustomObject]
        $Config,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ControlId
    )
    $Omit = $false
    if ($Config.psobject.properties.name -Contains "OmitPolicy") {
        if ($Config.OmitPolicy.psobject.properties.name -Contains $ControlId) {
            # The config indicates the control should be omitted
            if ($Config.OmitPolicy.$($ControlId).psobject.properties.name -Contains "Expiration") {
                # An expiration date for the omission expiration was provided. Evaluate the date
                # to see if the control should still be omitted.
                if ($Config.OmitPolicy.$($ControlId).Expiration -eq "") {
                    # If the Expiration date is an empty string, omit the policy
                    $Omit = $true
                }
                else {
                    # An expiration date was provided and it's not an empty string
                    $Now = Get-Date
                    $ExpirationString = $Config.OmitPolicy.$($ControlId).Expiration
                    try {
                        $ExpirationDate = Get-Date -Date $ExpirationString
                        if ($ExpirationDate -lt $Now) {
                            # The expiration date is passed, don't omit the policy
                            $Warning = "Config file indicates omitting $($ControlId), but the provided "
                            $Warning += "expiration date, $ExpirationString, has passed. Control will "
                            $Warning += "not be omitted."
                            Write-Warning $Warning
                        }
                        else {
                            # The expiration date is in the future, omit the policy
                            $Omit = $true
                        }
                    }
                    catch {
                        # Malformed date, don't omit the policy
                        $Warning = "Config file indicates omitting $($ControlId), but the provided "
                        $Warning += "expiration date, $ExpirationString, is malformed. The expected "
                        $Warning += "format is yyyy-mm-dd. Control will not be omitted."
                        Write-Warning $Warning
                    }
                }
            }
            else {
                # The expiration date was not provided, omit the policy
                $Omit = $true
            }
        }
    }
    $Omit
}

function Get-IncorrectResult {
    <#
    .Description
    Determine if the supplied control result was marked as incorrect in the config file.
    .Functionality
    Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [PSCustomObject]
        $Config,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ControlId
    )
    $IncorrectResult = $false
    if ($Config.psobject.properties.name -Contains "AnnotatePolicy") {
        if ($Config.AnnotatePolicy.psobject.properties.name -Contains $ControlId) {
            if ($Config.AnnotatePolicy.$($ControlId).IncorrectResult) {
                $IncorrectResult = $true
            }
        }
    }
    $IncorrectResult
}

function Import-SecureBaseline{
    <#
    .Description
    This function parses the secure baseline via each product markdown document to align policy with the
    software baseline.
    .Functionality
    Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [ValidateSet("teams", "exo", "securitysuite", "aad", "powerplatform", "sharepoint", 'powerbi', 'si', IgnoreCase = $false)]
        [string[]]
        $ProductNames,
        [Parameter(Mandatory = $false)]
        [ValidateScript({Test-Path -PathType Container $_})]
        [string]
        $BaselinePath = (Join-Path -Path $PSScriptRoot -ChildPath "..\..\baselines\")
    )
    $Output = @{}

    foreach ($Product in $ProductNames) {
        try {
            Write-Debug "Processing secure baseline markdown for $Product"
            $Output[$Product] = @()
            $ProductPath = Join-Path -Path $BaselinePath -ChildPath "$Product.md"
            $MdLines = Get-Content -Path $ProductPath

            # Select-String line numbers aren't 0-indexed, hence the "-1" on the next line
            $LineNumbers = Select-String "^## [0-9]+\." $ProductPath | ForEach-Object {$_."LineNumber"-1}
            $Groups = $LineNumbers | ForEach-Object {$MdLines[$_]}
            Write-Debug "Found $($Groups.Count) groups"

            foreach ($GroupName in $Groups) {
                $Group = @{}
                $Group.GroupNumber = $GroupName.Split(".")[0].SubString(3) # 3 to remove the "## "
                $Group.GroupName = $GroupName.Split(".")[1].Trim() # 1 to remove the leading space
                $Group.Controls = @()

                $IdRegex =  "#### MS\.[$($Product.ToUpper())]+\.$($Group.GroupNumber)\.\d+v\d+\s*$"
                # Select-String line numbers aren't 0-indexed, hence the "-1" on the next line
                $LineNumbers = Select-String $IdRegex $ProductPath | ForEach-Object {$_."LineNumber"-1}

                # Iterate over matched policy ids found
                foreach ($LineNumber in $LineNumbers) {
                    $Value = [System.Net.WebUtility]::HtmlEncode($Value)
                    $Id = [string]$MdLines[$LineNumber].Substring(5)

                    if ($Id.EndsWith("X")){
                        $Deleted = $true
                        $Id = $Id -Replace ".$"
                        $Value = "[DELETED] " + $Value
                    }
                    else {
                        $Deleted = $false
                    }

                    # This assumes that the value is on the immediate next line after the ID and ends in a period.
                    # A closing quote after that period (.") is still the end of the sentence.
                    $LineAdvance = 1;
                    $MaxLineSearch = 20;
                    $Value = ([string]$MdLines[$LineNumber+$LineAdvance]).Trim()
                    $IsMalformedDescription = $false
                    $IsList = $false
                    # Straight and curly quotes. Trimmed only to detect the terminator; $Value itself is unchanged.
                    $ClosingQuotes = [char[]]@(
                        '"',
                        "'",
                        [char]0x201D, # right double quote
                        [char]0x2019  # right single quote
                    )

                    try {
                        if ([string]::IsNullOrWhiteSpace($Value)){
                            $IsMalformedDescription = $true
                            $Value = "Error - The baseline policy text is malformed. Description should start immediately after Policy Id."
                            Write-Error "Expected description for $Id to start on line $($LineNumber+$LineAdvance)"
                        }

                        # Processing multiline description.
                        # TODO: Improve processing GitHub issue #526
                        while (-not $Value.TrimEnd($ClosingQuotes).EndsWith('.')){
                            $LineAdvance++

                            if ($Value -match [regex]::Escape("<!--")){
                                # Reached Criticality comment so policy description is complete.
                                break
                            }

                            # Policy description contains a list assuming list is denoted by a colon character.
                            if ($Value[-1] -eq ":") {
                                $isList = $true
                            }

                            if (-not [string]::IsNullOrWhiteSpace([string]$MdLines[$LineNumber+$LineAdvance])) {
                                # List case, use newline character between value text
                                if ($isList) {
                                    $Value += "`n" + ([string]$MdLines[$LineNumber+$LineAdvance]).Trim()
                                }
                                else { # Value ending with newline char, use whitespace character between value text
                                    $Value += " " + ([string]$MdLines[$LineNumber+$LineAdvance]).Trim()
                                }
                            }

                            if ($LineAdvance -gt $MaxLineSearch){
                                Write-Warning "Expected description for $id to end with period and be less than $MaxLineSearch lines"
                                break
                            }
                        }

                        # Description italics substitution
                        $Value = Resolve-HTMLMarkdown -OriginalString $Value -HTMLReplace "italic"

                        # Description bold substitution
                        $Value = Resolve-HTMLMarkdown -OriginalString $Value -HTMLReplace "bold"

                        # Parse indicator badges from the lines following the policy ID
                        # Search thoroughly from policy ID until we hit the <!--Policy: comment
                        $Indicators = @()
                        $MaxBadgeSearch = 50  # Increased to handle policies with long descriptions

                        # Look for badge lines between policy ID and criticality comment
                        for ($i = 1; $i -lt $MaxBadgeSearch; $i++) {
                            $BadgeLine = ([string]$MdLines[$LineNumber + $i]).Trim()

                            # Stop if we hit a comment line (criticality marker)
                            if ($BadgeLine -match "^<!--") {
                                break
                            }

                            # Match badge pattern: [![Badge Name](image_url)](link_url)
                            if ($BadgeLine -match '\[!\[([^\]]+)\]\([^\)]+\)\]\(([^\)]+)\)') {
                                $BadgeName = $Matches[1]
                                $BadgeLink = $Matches[2]

                                # Determine badge type based on name
                                $BadgeType = switch -Regex ($BadgeName) {
                                    "BOD.25-01" { "bod" }
                                    "Automated.Check" { "automated" }
                                    "Manual" { "manual" }
                                    "Configurable" { "configurable" }
                                    "Requires.Configuration" { "requires-config" }
                                    default { "other" }
                                }

                                $Indicators += @{
                                    "Name" = $BadgeName
                                    "Link" = $BadgeLink
                                    "Type" = $BadgeType
                                }
                            }
                            # Continue searching - don't break on non-badge content
                        }

                        $Group.Controls += @{
                            "Id"=$Id
                            "Value"=$Value
                            "Deleted"=$Deleted
                            "MalformedDescription"=$IsMalformedDescription
                            "Indicators"=$Indicators
                        }
                    }
                    catch {
                        Write-Error "Error parsing for policies in Group $($Group.GroupNumber). $($Group.GroupName)"
                    }
                }

                $Output[$Product] += $Group
            }
        }
        catch {
            Write-Error -RecommendedAction "Check validity of $Product secure baseline markdown at $ProductPath" `
                -Message "Failed to parse $ProductName secure baseline markdown."
        }
    }

    $Output
}

function New-MarkdownAnchor{
    <#
    .Description
    Creates a markdown anchor link from a baseline group number and name.
    .Functionality
    Internal
    #>
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $GroupNumber,
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $GroupName
    )
    [Int32]$OutNumber = $null

    if ($true -eq [Int32]::TryParse($GroupNumber, [ref]$OutNumber)){
        # Remove commas, parentheses, and other special characters, then replace spaces with hyphens
        $MangledName = $GroupName.ToLower().Trim() -replace '[,\(\)]', '' -replace '\s+', '-'
        return "#$GroupNumber-$MangledName"
    }
    else {
        $InvalidGroupNumber = New-Object System.ArgumentException "$GroupNumber is not valid"
        throw $InvalidGroupNumber
    }
}

function Resolve-HTMLMarkdown{
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $OriginalString,
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $HTMLReplace
    )

    # Replace markdown with italics substitution
    if ($HTMLReplace.ToLower() -match "italic") {
        $ResolvedString = $OriginalString -replace '(_)([^\v][^_]*[^\v])?(_)', '<i>${2}</i>'
        return $ResolvedString
    } elseif($HTMLReplace.ToLower() -match "bold") {
        $ResolvedString = $OriginalString -replace '(\*\*)(.*?)(\*\*)', '<b>${2}</b>'
        return $ResolvedString
    } else {
        $InvalidHTMLReplace = New-Object System.ArgumentException "$HTMLReplace is not valid"
        throw $InvalidHTMLReplace
        return $OriginalString
    }
}

function Get-PolicyTableLinkHtml {
    <#
    .Description
    Generates a link from a failing Security Suite control to the report table that
    shows the policies the control was evaluated against. The table is chosen by the
    cmdlet the control's test ran, so a control only links to a table built from the
    same policy objects.
    .Functionality
    Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $BaselineName,

        [Parameter(Mandatory=$false)]
        [object]
        $Test,

        [Parameter(Mandatory=$false)]
        [string]
        $DisplayString
    )

    if ($BaselineName -ne "SecuritySuite") { return "" }
    if ($DisplayString -notin @("Fail", "Warning")) { return "" }

    # The anchor is the table's CSS class, which SecuritySuiteTableFunctions.js also sets as
    # the id on the table heading, so the link and its target share one literal.
    $PolicyTables = [ordered]@{
        "Get-MalwareFilterPolicy"       = "anti-malware"
        "Get-AntiPhishPolicy"           = "anti-phish"
        "Get-HostedContentFilterPolicy" = "anti-spam"
        "Get-HostedOutboundSpamFilterPolicy" = "outbound-spam"
    }
    foreach ($Cmdlet in $PolicyTables.Keys) {
        if ($Test.Commandlet -contains $Cmdlet) {
            $Table = $PolicyTables[$Cmdlet]
            return "<br/><a href='#securitysuite-$Table-policies-table'>View all $Table policies</a>"
        }
    }
    return ""
}

function Get-IndicatorHtml {
    <#
    .Description
    Generates HTML for policy indicator badges.
    .Functionality
    Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$false)]
        [array]
        $Indicators,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $BaselineName,

        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ModuleVersion
    )

    if ($null -eq $Indicators -or $Indicators.Count -eq 0) {
        return ""
    }

    $ScubaGitHubUrl = [ScubaConfig]::GetScubaGitHubUrl()
    $IndicatorHtml = "<div class='policy-indicators'>"

    foreach ($Indicator in $Indicators) {
        $BadgeName = $Indicator.Name
        $BadgeLink = $Indicator.Link
        $BadgeType = $Indicator.Type

        # Resolve relative links to absolute GitHub URLs
        if ($BadgeLink.StartsWith("#")) {
            # Link to section within the same document
            $BadgeLink = "$ScubaGitHubUrl/blob/v$ModuleVersion/PowerShell/ScubaGear/baselines/$($BaselineName.ToLower()).md$BadgeLink"
        }
        elseif ($BadgeLink.StartsWith("../../../")) {
            # Relative path from baselines folder
            $RelativePath = $BadgeLink -replace '^\.\./\.\./\.\./', ''
            $BadgeLink = "$ScubaGitHubUrl/blob/v$ModuleVersion/$RelativePath"
        }
        elseif ($BadgeLink.StartsWith("./") -or (-not $BadgeLink.StartsWith("http"))) {
            # Other relative paths
            $BadgeLink = "$ScubaGitHubUrl/blob/v$ModuleVersion/PowerShell/ScubaGear/baselines/$BadgeLink"
        }

        $IndicatorHtml += "<a href='$BadgeLink' target='_blank' class='indicator indicator-$BadgeType' title='$BadgeName'>$BadgeName</a>"
    }

    $IndicatorHtml += "</div>"
    return $IndicatorHtml
}

function Get-P2LicenseCoverageWarning {
    <#
    .SYNOPSIS
    Returns an HTML warning when fewer enabled member users hold a Microsoft Entra ID P2 license than there are enabled member users.

    .DESCRIPTION
    The user risk and sign-in risk policy checks in section 2 of the Entra ID baseline only protect users who are
    assigned a P2 license. The provider exports the enabled member user count and how many of them hold P2. The
    warning follows the same rules as the Rego report details: it needs a tenant with P2, known counts, and a gap.
    An empty string is returned when no warning is needed, including for exports from older versions of ScubaGear.

    .PARAMETER SettingsExport
    The provider settings export, with the p2_license_coverage and service_plans properties.

    .PARAMETER BaselineUrl
    Link to the section of the Entra ID baseline that describes the license requirement.
    #>
    param (
        [Parameter(Mandatory = $true)]
        $SettingsExport,

        [Parameter(Mandatory = $true)]
        [string]
        $BaselineUrl
    )

    $Coverage = $SettingsExport.p2_license_coverage
    if ($null -eq $Coverage) {
        return ""
    }

    # The provider exports -1 when a count could not be read
    $Enabled = 0
    $Licensed = 0
    if (-not [int]::TryParse([string]$Coverage.EnabledMemberUsers, [ref]$Enabled) -or
        -not [int]::TryParse([string]$Coverage.P2LicensedEnabledMemberUsers, [ref]$Licensed)) {
        return ""
    }

    $TenantHasP2 = @($SettingsExport.service_plans | Where-Object { $_.ServicePlanName -eq "AAD_PREMIUM_P2" }).Count -gt 0
    if (-not $TenantHasP2 -or $Enabled -le 0 -or $Licensed -lt 0 -or $Licensed -ge $Enabled) {
        return ""
    }

    return "<b>License coverage:</b> Only $Licensed of $Enabled enabled member users are assigned a license that includes Microsoft Entra ID P2.
    Users without a P2 license are not evaluated by the user risk and sign-in risk policy checks (MS.AAD.2.x) and remain unprotected, even where those checks pass.
    Assign P2 licenses to all users who should be protected.
    See the <a href=`"$BaselineUrl`" target=`"_blank`">license requirements for the risk-based policies</a>."
}

Export-ModuleMember -Function @(
    'New-Report',
    'Import-SecureBaseline',
    'New-MarkdownAnchor'
)
