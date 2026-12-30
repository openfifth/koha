use Modern::Perl;
use Koha::Installer::Output qw( say_success say_info );

use C4::Reserves ();

return {
    bug_number  => "38666",
    description => "Lyon only: move MT41895 closed stack requests to the Bug 38666 data model",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        # The old columns are renamed once their data has moved, so this runs once
        unless ( column_exists( 'reserves', 'closed_stack_request_slip_printed' ) ) {
            say_info( $out, "No MT41895 closed stack data to move" );
            return;
        }

        # MT41895 stored nothing when a request was placed: a request was the first
        # pending hold on a closed stack copy which was in and not moving
        my $pending = $dbh->do(
            q{
                UPDATE reserves r
                JOIN items i USING (itemnumber)
                JOIN (
                    SELECT itemnumber, MIN(priority) AS first_priority
                    FROM reserves WHERE itemnumber IS NOT NULL GROUP BY itemnumber
                ) f USING (itemnumber)
                SET r.closed_stack_request = 1
                WHERE r.found IS NULL AND r.priority > 0
                  AND (
                      r.closed_stack_request_slip_printed = 1
                      OR (
                          i.is_closed_stack = 1
                          AND r.suspend = 0
                          AND r.priority = f.first_priority
                          AND i.onloan IS NULL
                          AND i.itemnumber NOT IN (
                              SELECT itemnumber FROM branchtransfers
                              WHERE datearrived IS NULL AND datecancelled IS NULL
                          )
                      )
                  )
            }
        );
        say_success( $out, "Marked " . int($pending) . " pending hold(s) as stack requests" );

        # Requests already retrieved, and completed ones, keep their label
        my $retrieved = $dbh->do(
            q{
                UPDATE reserves r JOIN items i USING (itemnumber)
                SET r.closed_stack_request = 1
                WHERE r.found IS NOT NULL AND i.is_closed_stack = 1
            }
        );
        my $completed = $dbh->do(
            q{
                UPDATE old_reserves r LEFT JOIN items i USING (itemnumber)
                SET r.closed_stack_request = 1
                WHERE r.closed_stack_request_slip_printed = 1 OR i.is_closed_stack = 1
            }
        );
        say_success(
            $out,
            "Labelled " . int($retrieved) . " retrieved and " . int($completed) . " completed request(s)"
        );

        # The library already uses the feature
        C4::Context->set_preference( 'EnableClosedStackRequests', 1 );
        say_success( $out, "Enabled EnableClosedStackRequests" );

        # A printed slip now means the request is being processed
        my $printed = $dbh->selectall_arrayref(
            q{
                SELECT reserve_id, biblionumber FROM reserves
                WHERE found IS NULL AND closed_stack_request_slip_printed = 1
                  AND closed_stack_request = 1
            },
            { Slice => {} }
        );
        for my $request (@$printed) {
            $dbh->do(
                q{UPDATE reserves SET found = 'P', priority = 0 WHERE reserve_id = ?},
                undef, $request->{reserve_id}
            );
        }
        my %biblios = map { $_->{biblionumber} => 1 } @$printed;
        C4::Reserves::FixPriority( { biblionumber => $_ } ) for keys %biblios;
        say_success( $out, "Moved " . scalar(@$printed) . " request(s) with a printed slip to being retrieved" );

        for my $table (qw( reserves old_reserves )) {
            $dbh->do(
                "ALTER TABLE `$table` CHANGE `closed_stack_request_slip_printed` `mt41895_slip_printed` TINYINT(1) NOT NULL DEFAULT 0 COMMENT 'kept from MT41895, no longer used'"
            );
        }
        say_success( $out, "Kept the old slip flags as mt41895_slip_printed" );
    },
};
