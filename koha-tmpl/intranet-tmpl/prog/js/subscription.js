var advancedpatternlocked;

function testPredictionPattern() {
    var frequencyid = $("#frequency").val();
    var acquidate;
    var error = 0;
    var error_msg = "";
    if (frequencyid == undefined || frequencyid == "") {
        error_msg += "- " + MSG_FREQUENCY_UNDEFINED + "\n";
        error++;
    }
    acquidate = $("#acqui_date").val();
    if (acquidate == undefined || acquidate == "") {
        error_msg += "-" + MSG_PUB_DATE_UNDEFINED + "\n";
        error++;
    }
    if (more_than_one_serial !== "") {
        var nextacquidate = $("#nextacquidate").val();
        if (nextacquidate == undefined || nextacquidate == "") {
            error_msg += "-" + MSG_NEXT_ISSUE_UNDEFINED + "\n";
            error++;
        }
    }

    if (error) {
        alert(MSG_PATTERN_TEST_FAILED.format(error_msg));
        return false;
    }

    var custompattern = 0;
    if (advancedpatternlocked == 0) {
        custompattern = 1;
    }

    var ajaxData = {
        custompattern: custompattern,
        firstacquidate: acquidate,
    };

    if (subscriptionid !== "") {
        ajaxData.subscriptionid = subscriptionid;
    }
    if (more_than_one_serial !== "") {
        ajaxData.nextacquidate = nextacquidate;
    }

    var ajaxParams = [
        "to",
        "subtype",
        "sublength",
        "frequency",
        "numberingmethod",
        "lastvalue1",
        "lastvalue2",
        "lastvalue3",
        "add1",
        "add2",
        "add3",
        "every1",
        "every2",
        "every3",
        "innerloop1",
        "innerloop2",
        "innerloop3",
        "setto1",
        "setto2",
        "setto3",
        "numbering1",
        "numbering2",
        "numbering3",
        "whenmorethan1",
        "whenmorethan2",
        "whenmorethan3",
        "locale",
        "sfdescription",
        "unitsperissue",
        "issuesperunit",
        "unit",
    ];
    for (i in ajaxParams) {
        var param = ajaxParams[i];
        var value = $("#" + param).val();
        if (value && value.length > 0) ajaxData[param] = value;
    }

    $.ajax({
        url: "/cgi-bin/koha/serials/showpredictionpattern.pl",
        data: ajaxData,
        success: function (data) {
            showPredictionPatternTest(data);
            patternneedtobetested = 0;
        },
    });
}

function showPredictionPatternTest(data) {
    $("#displayexample").html(data).show();
    $("#page_2 > div").attr("class", "col-xs-6");
    // Only the add and edit form can bring the preview back
    if (!$("#testpatternbutton").length) {
        $("#hidepredictionpattern").closest("fieldset").remove();
    }
}
