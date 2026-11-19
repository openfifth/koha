use Modern::Perl;
use Koha::Installer::Output qw(say_warning say_success say_info);

return {
    bug_number  => "43695",
    description => "Add system preferences ISO18626SupplyingAgencyId and ISO18626SupplyingAgencyIdType",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        $dbh->do(
            q{
                INSERT IGNORE INTO systempreferences (variable, value)
                VALUES ('ISO18626SupplyingAgencyId', ''), ('ISO18626SupplyingAgencyIdType', 'ISIL')
            }
        );

        say $out "Added new system preference 'ISO18626SupplyingAgencyId'";
        say $out "Added new system preference 'ISO18626SupplyingAgencyIdType'";
    },
};
