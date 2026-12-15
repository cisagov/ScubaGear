package aad_test
import rego.v1
import data.aad
import data.utils.report.NotCheckedDetails
import data.utils.key.TestResult


#
# Policy MS.AAD.8.1v1
#--
test_GuestUserRoleId_Correct_V1 if {
    Output := aad.tests with input.authorization_policies as [AuthorizationPolicies]

    ReportDetailString := "Permission level set to \"Restricted access\" (authorizationPolicy)"
    TestResult("MS.AAD.8.1v1", Output, ReportDetailString, true) == true
}

test_GuestUserRoleId_Correct_V2 if {
    Policies := json.patch(AuthorizationPolicies,
                [{"op": "add", "path": "GuestUserRoleId", "value": "10dae51f-b6af-4016-8d66-8c2a99b929b3"}])

    Output := aad.tests with input.authorization_policies as [Policies]

    ReportDetailString := "Permission level set to \"Limited access\" (authorizationPolicy)"
    TestResult("MS.AAD.8.1v1", Output, ReportDetailString, true) == true
}

test_GuestUserRoleId_Incorrect_V1 if {
    Policies := json.patch(AuthorizationPolicies,
                [{"op": "add", "path": "GuestUserRoleId", "value": "a0b1b346-4d3e-4e8b-98f8-753987be4970"}])

    Output := aad.tests with input.authorization_policies as [Policies]

    ReportDetailString := "Permission level set to \"Same as member users\" (authorizationPolicy)"
    TestResult("MS.AAD.8.1v1", Output, ReportDetailString, false) == true
}

test_GuestUserRoleId_Incorrect_V2 if {
    Policies := json.patch(AuthorizationPolicies, [{"op": "add", "path": "GuestUserRoleId", "value": "Hello World"}])

    Output := aad.tests with input.authorization_policies as [Policies]

    ReportDetailString := "Permission level set to \"Unknown\" (authorizationPolicy)"
    TestResult("MS.AAD.8.1v1", Output, ReportDetailString, false) == true
}

test_GuestUserRoleId_Incorrect_V3 if {
    Policies := json.patch(AuthorizationPolicies,
                [{"op": "add", "path": "GuestUserRoleId", "value": "Hello World"},
                {"op": "add", "path": "Id", "value": "policy 1"}])

    Output := aad.tests with input.authorization_policies as [Policies, AuthorizationPolicies]

    ReportDetailString := "Permission level set to \"Restricted access\" (authorizationPolicy), \"Unknown\" (policy 1)"
    TestResult("MS.AAD.8.1v1", Output, ReportDetailString, false) == true
}
#--

#
# Policy MS.AAD.8.2v1
#--
test_AllowInvitesFrom_Correct if {
    Output := aad.tests with input.authorization_policies as [AuthorizationPolicies]

    ReportDetailString := "Permission level set to \"adminsAndGuestInviters\" (authorizationPolicy)"
    TestResult("MS.AAD.8.2v1", Output, ReportDetailString, true) == true
}

test_AllowInvitesFrom_Incorrect if {
    Policies := json.patch(AuthorizationPolicies, [{"op": "add", "path": "AllowInvitesFrom", "value": "Bad value"}])

    Output := aad.tests with input.authorization_policies as [Policies]

    ReportDetailString := "Permission level set to \"Bad value\" (authorizationPolicy)"
    TestResult("MS.AAD.8.2v1", Output, ReportDetailString, false) == true
}
#--

#
# Policy MS.AAD.8.3v1
#--
test_B2BAllowList_Correct if {
    Output := aad.tests with input.b2b_management_policy as [B2BManagementPolicy]
        with input.scuba_config.M365Environment as "gcc"
    Details := "Guest invitations are restricted to these domains: partner.example. Verify that each domain is authorized by the agency for legitimate business purposes."
    TestResult("MS.AAD.8.3v1", Output, Details, true)
    Results := [Result | some Result in Output; Result.PolicyId == "MS.AAD.8.3v1"]
    count(Results) == 1
    Results[0].Commandlet == ["Get-AADB2BManagementPolicy"]
    Results[0].ActualValue == B2BManagementPolicy
}

test_B2BBlockList_Incorrect if {
    Policy := object.union(B2BManagementPolicy, {
        "Mode": "BlockList",
        "AllowedDomains": [],
        "BlockedDomains": ["blocked.example"],
    })
    Output := aad.tests with input.b2b_management_policy as [Policy]
        with input.scuba_config.M365Environment as "commercial"
    Details := "Guest invitations use a block list, which permits other domains. Configure an allow list of agency-authorized domains."
    TestResult("MS.AAD.8.3v1", Output, Details, false)
    Results := [Result | some Result in Output; Result.PolicyId == "MS.AAD.8.3v1"]
    count(Results) == 1
    Results[0].Criticality == "Should"
}

test_B2BInvalidData_NeverPasses if {
    every Policies in [
        [],
        [B2BManagementPolicy, B2BManagementPolicy],
        [{"Mode": "AllowList", "AllowedDomains": [], "BlockedDomains": []}],
        [{"Mode": "AllowList", "AllowedDomains": ["*"], "BlockedDomains": []}],
        [{"Mode": "AllowList", "AllowedDomains": ["partner.example"], "BlockedDomains": ["blocked.example"]}],
        [{"Mode": "AllowList", "AllowedDomains": "partner.example", "BlockedDomains": []}],
        [{"Mode": "Unknown", "AllowedDomains": ["partner.example"], "BlockedDomains": []}],
        [{"Mode": "Unrestricted", "AllowedDomains": ["partner.example"], "BlockedDomains": []}],
    ] {
        Output := aad.tests with input.b2b_management_policy as Policies
            with input.scuba_config.M365Environment as "commercial"
        Results := [Result | some Result in Output; Result.PolicyId == "MS.AAD.8.3v1"]
        count(Results) == 1
        Results[0].RequirementMet == false
        Results[0].Criticality == "Should/Not-Implemented"
        Results[0].Commandlet == ["Get-AADB2BManagementPolicy"]
    }
}

test_B2BMissingData_RetainsCollectionDependency if {
    Output := aad.tests with input as {}
    Results := [Result | some Result in Output; Result.PolicyId == "MS.AAD.8.3v1"]
    count(Results) == 1
    Results[0].RequirementMet == false
    Results[0].Commandlet == ["Get-AADB2BManagementPolicy"]
}

test_B2BUnsupportedCloud_Manual if {
    PolicyId := "MS.AAD.8.3v1"

    every Environment in ["dod"] {
        Output := aad.tests with input.b2b_management_policy as [B2BManagementPolicy]
            with input.scuba_config.M365Environment as Environment
        TestResult(PolicyId, Output, NotCheckedDetails(PolicyId), false)
        Results := [Result | some Result in Output; Result.PolicyId == PolicyId]
        count(Results) == 1
        Results[0].Commandlet == []
        Results[0].Criticality == "Should/Not-Implemented"
    }

}

test_B2BUnrestricted_Incorrect if {
    Policy := {"PolicyId": null, "Mode": "Unrestricted", "AllowedDomains": [], "BlockedDomains": []}
    every Environment in ["commercial", "gcc", "gcchigh"] {
        Output := aad.tests with input.b2b_management_policy as [Policy]
            with input.scuba_config.M365Environment as Environment
        Details := "Guest invitations are allowed to any domain. Configure an allow list of agency-authorized domains."
        TestResult("MS.AAD.8.3v1", Output, Details, false)
        Results := [Result | some Result in Output; Result.PolicyId == "MS.AAD.8.3v1"]
        count(Results) == 1
        Results[0].Criticality == "Should"
        Results[0].Commandlet == ["Get-AADB2BManagementPolicy"]
        Results[0].ActualValue == Policy
    }
}

test_B2BGccHighNonemptyPolicy_MatchesOtherClouds if {
    every Policy in [
        B2BManagementPolicy,
        {"Mode": "BlockList", "AllowedDomains": [], "BlockedDomains": ["blocked.example"]},
    ] {
        GccHighOutput := aad.tests with input.b2b_management_policy as [Policy]
            with input.scuba_config.M365Environment as "gcchigh"
        GccHighResults := [Result | some Result in GccHighOutput; Result.PolicyId == "MS.AAD.8.3v1"]
        count(GccHighResults) == 1
        GccHighResults[0].RequirementMet == (Policy.Mode == "AllowList")
        GccHighResults[0].Criticality == "Should"
        GccHighResults[0].Commandlet == ["Get-AADB2BManagementPolicy"]
        every Environment in ["commercial", "gcc"] {
            Output := aad.tests with input.b2b_management_policy as [Policy]
                with input.scuba_config.M365Environment as Environment
            Results := [Result | some Result in Output; Result.PolicyId == "MS.AAD.8.3v1"]
            Results == GccHighResults
        }
    }
}

test_B2BGccHighCollectionFailure_NotUnrestricted if {
    Output := aad.tests with input.b2b_management_policy as []
        with input.scuba_config.M365Environment as "gcchigh"
    Results := [Result | some Result in Output; Result.PolicyId == "MS.AAD.8.3v1"]
    count(Results) == 1
    Results[0].RequirementMet == false
    Results[0].Criticality == "Should/Not-Implemented"
    Results[0].Commandlet == ["Get-AADB2BManagementPolicy"]
}
#--