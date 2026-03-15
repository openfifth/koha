use Modern::Perl;
use Koha::Installer::Output qw(say_warning say_success say_info);

return {
    bug_number  => "17656",
    description => "Store permanent_irregularity for serials in the subscription table",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        if ( !column_exists( 'subscription', 'permanent_irregularity' ) ) {

            $dbh->do(
                q{
                ALTER TABLE `subscription`
                ADD permanent_irregularity MEDIUMTEXT COMMENT 'permanent irregularities for renewal'
                AFTER irregularity
            }
            );

            say_success( $out, "Added column 'subscription.permanent_irregularity'" );

        } else {
            say_info( $out, "Column 'subscription.permanent_irregularity' already exists!" );
        }
    },
};
