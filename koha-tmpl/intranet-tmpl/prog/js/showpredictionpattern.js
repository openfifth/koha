function Check_boxes(dow) {
    if ($(":checkbox[data-dow='" + dow + "']:first").is(":checked")) {
        $("#predictionst :checkbox[data-dow='" + dow + "']").each(function () {
            $(this).prop("checked", true);
        });
    } else {
        $("#predictionst :checkbox[data-dow='" + dow + "']").each(function () {
            $(this).prop("checked", false);
        });
    }
    return false;
}
function Check_permanent_irregularities() {
    nothing_checked = 1;
    $("input[name='irregularity']").each(function () {
        if ($(this).is(":checked")) {
            nothing_checked = 0;
        }
    });

    // No day/month/week are checked, could be after a renewal.
    // So check them according to permanent irregularity
    if (nothing_checked) {
        $(".skip").each(function () {
            if ($(this).is(":checked")) {
                Check_boxes($(this).data("dow"));
            }
        });
    }
}
$(document).ready(function () {
    $("#displayexample").on("change", ".skip", function (e) {
        Check_boxes($(this).data("dow"));
    });
});
