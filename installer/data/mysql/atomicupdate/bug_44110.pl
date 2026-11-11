use Modern::Perl;
use Koha::Installer::Output qw(say_success);

return {
    bug_number  => "44110",
    description => "Add ill_type_disclaimers table",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        unless ( TableExists('ill_type_disclaimers') ) {
            $dbh->do(
                q{
                CREATE TABLE IF NOT EXISTS ill_type_disclaimers (
                  `illrequest_id` bigint(20) unsigned NOT NULL COMMENT 'ILL request this disclaimer prompt is for',
                  `code` varchar(200) NOT NULL COMMENT 'unique code identifying this disclaimer question',
                  `text` mediumtext NULL COMMENT 'question text for this disclaimer',
                  `value` mediumtext NOT NULL COMMENT 'response text for this disclaimer',
                  `date` mediumtext NOT NULL COMMENT 'date this disclaimer was filled out',
                  PRIMARY KEY (`illrequest_id`, `code`),
                  UNIQUE KEY `ill_type_disclaimer_code_uniq` (`illrequest_id`,`code`),
                  CONSTRAINT `ill_type_disclaimers_fk_illrequest_id` FOREIGN KEY (`illrequest_id`) REFERENCES `illrequests` (`illrequest_id`) ON DELETE CASCADE ON UPDATE CASCADE
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
            }
            );
            say_success( $out, 'Created ill_type_disclaimers table' );

            # We do not delete the old ILL request attributes in case of migration issues
            $dbh->do(
                q{
INSERT INTO ill_type_disclaimers (illrequest_id, code, value, date)
SELECT r1.illrequest_id, 'unlabelled', r1.value, r2.value FROM illrequestattributes r1 INNER JOIN illrequestattributes r2 ON r1.illrequest_id = r2.illrequest_id AND r2.type = 'type_disclaimer_date' WHERE r1.type = 'type_disclaimer_value'
}
            );

            say_success( $out, 'Migrated existing type disclaimers' );
        }
    },
};
