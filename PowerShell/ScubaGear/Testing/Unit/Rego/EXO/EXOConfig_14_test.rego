package exo_test
import rego.v1
import data.exo
import data.utils.key.TestResult
import data.utils.key.FAIL
import data.utils.key.PASS


#
# Policy MS.EXO.14.1v3
#--
test_RejectDirectSend_Correct if {
    Output := exo.tests with input.org_config as [OrgConfig]

    TestResult("MS.EXO.14.1v3", Output, PASS, true) == true
}

test_RejectDirectSend_Incorrect if {
    OrgConfig1 := json.patch(OrgConfig, [{"op": "add", "path": "RejectDirectSend", "value": false}])

    Output := exo.tests with input.org_config as [OrgConfig1]

    TestResult("MS.EXO.14.1v3", Output, FAIL, false) == true
}

test_RejectDirectSend_Missing if {
    OrgConfig1 := json.remove(OrgConfig, ["RejectDirectSend"])

    Output := exo.tests with input.org_config as [OrgConfig1]

    TestResult("MS.EXO.14.1v3", Output, FAIL, false) == true
}
#--
