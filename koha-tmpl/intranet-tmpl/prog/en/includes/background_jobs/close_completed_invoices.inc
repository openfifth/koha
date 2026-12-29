[% BLOCK report %]
    [% SET report = job.report %]
    [% IF report %]
        <div class="alert alert-info">
            <p>[% report.total_closed | html %] of [% report.total_invoices | html %] open invoice(s) closed.</p>
        </div>

        [% IF report.items_stamped %]
            <div class="alert alert-info">
                <p>[% tx("Items with a checkout marked as received: {count}", { count = report.items_stamped.checkout }) | html %]</p>
                <p>[% tx("Items without a checkout marked as received: {count}", { count = report.items_stamped.status }) | html %]</p>
            </div>
        [% END %]
        [% IF report.items_failed %]
            <div class="alert alert-warning">[% tx("Items which could not be marked as received: {count}. See the logs for details.", { count = report.items_failed }) | html %]</div>
        [% END %]

        [% SET error_count = 0 %]
        [% FOREACH r IN report.results %][% IF r.status == 'error' %][% SET error_count = error_count + 1 %][% END %][% END %]
        [% IF error_count %]
            <div class="alert alert-warning"> [% error_count | html %] invoice(s) could not be checked due to an error - see the logs for details. </div>
        [% END %]

        [% IF report.results.size %]
            <table class="table table-bordered table-striped">
                <thead>
                    <tr>
                        <th>Invoice ID</th>
                        <th>Invoice number</th>
                        <th>Result</th>
                    </tr>
                </thead>
                <tbody>
                    [% FOREACH r IN report.results %]
                        <tr>
                            <td>
                                <a href="/cgi-bin/koha/acqui/invoice.pl?invoiceid=[% r.invoiceid | uri %]">[% r.invoiceid | html %]</a>
                            </td>
                            <td>[% r.invoicenumber | html %]</td>
                            <td>
                                [% SWITCH r.status %]
                                [% CASE 'closed' %]
                                    <span class="text-success">Closed</span>
                                [% CASE 'not_ready' %]
                                    <span class="text-muted">Still open (items outstanding)</span>
                                [% CASE 'error' %]
                                    <span class="text-danger">Error - see logs</span>
                                [% END %]
                            </td>
                        </tr>
                    [% END %]
                </tbody>
            </table>
        [% END %]

        [% IF job.status == 'cancelled' %]
            <div class="alert alert-warning">
                <span>The job has been cancelled before it finished.</span>
            </div>
        [% END %]
    [% END %]
[% END %]

[% BLOCK detail %]
[% END %]

[% BLOCK js %]
[% END %]
