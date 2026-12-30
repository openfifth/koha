use Modern::Perl;
use Koha::Installer::Output qw(say_success say_info say_warning);

return {
    bug_number  => "38666",
    description => "Closed stack requests",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        my @columns = (
            [
                'items', 'is_closed_stack',
                "TINYINT(1) NOT NULL DEFAULT 0 COMMENT 'if true, special rules apply for holds on this item' AFTER `itype`"
            ],
            [
                'deleteditems', 'is_closed_stack',
                "TINYINT(1) NOT NULL DEFAULT 0 COMMENT 'if true, special rules apply for holds on this item' AFTER `itype`"
            ],
            [
                'reserves', 'closed_stack_request',
                "TINYINT(1) NOT NULL DEFAULT 0 COMMENT 'was this hold placed as a closed stack request' AFTER `hold_group_id`"
            ],
            [
                'old_reserves', 'closed_stack_request',
                "TINYINT(1) NOT NULL DEFAULT 0 COMMENT 'was this hold placed as a closed stack request' AFTER `hold_group_id`"
            ]
        );
        for my $column (@columns) {
            my ( $table, $name, $definition ) = @$column;
            if ( column_exists( $table, $name ) ) {
                say_info( $out, "Column $table.$name already exists" );
            } else {
                $dbh->do("ALTER TABLE `$table` ADD COLUMN `$name` $definition");
                say_success( $out, "Added column $table.$name" );
            }
        }

        $dbh->do(
            q{INSERT IGNORE INTO systempreferences (variable, value, options, explanation, type)
               VALUES ('EnableClosedStackRequests', '0', NULL,
                   'Enable closed stack requests in the staff interface and OPAC', 'YesNo')}
        );
        say_success( $out, "Added system preference EnableClosedStackRequests" );

        $dbh->do(
            q{INSERT IGNORE INTO systempreferences (variable, value, options, explanation, type)
               VALUES ('ClosedStackCopiesFillTitleHolds', '0', NULL,
                   'Allow closed stack copies which may be lent to fill title level holds when no open shelf copy can', 'YesNo')}
        );
        say_success( $out, "Added system preference ClosedStackCopiesFillTitleHolds" );

        my $slip = <<'SLIP';
[% USE GD.Barcode %][% USE KohaDates %]<h2>Closed stack request</h2>
<p>Title: [% biblio.title | html %]<br />
Call number: [% hold.item.itemcallnumber | html %]<br />
Barcode: [% hold.item.barcode | html %]<br />
Patron: [% borrower.firstname | html %] [% borrower.surname | html %]<br />
Pickup at: [% branch.branchname | html %]<br />
Requested: [% hold.reservedate | $KohaDates %]</p>
[% SET image = GD.Barcode.create_as_data_url('Code39', hold.item.barcode) %]
[% IF image %]<img src="[% image | html %]" alt="Item barcode" />[% END %]
SLIP
        $dbh->do(
            q{
                INSERT IGNORE INTO letter
                    (module, code, branchcode, name, is_html, title, content, message_transport_type, lang)
                VALUES
                    ('reserves', 'CLOSED_STACK_SLIP', '', 'Closed stack request slip', 1,
                     'Closed stack request', ?, 'print', 'default')
            }, undef, $slip
        );
        say_success( $out, "Added new letter 'CLOSED_STACK_SLIP' (print)" );

        my $ready = <<'READY';
[% USE KohaDates %]Dear [% borrower.firstname | html %] [% borrower.surname | html %],

The item you requested from the closed stacks is ready for collection.

Title: [% biblio.title | html %]
Collect at: [% branch.branchname | html %][% IF hold.desk %], [% hold.desk.desk_name | html %][% END %]
Collect by: [% hold.expirationdate | $KohaDates %]
READY
        for my $transport (qw( email print )) {
            $dbh->do(
                q{
                    INSERT IGNORE INTO letter
                        (module, code, branchcode, name, is_html, title, content, message_transport_type, lang)
                    VALUES
                        ('reserves', 'STACK_REQUEST_READY', '', 'Stack request ready for collection', 0,
                         'Your stack request is ready for collection', ?, ?, 'default')
                }, undef, $ready, $transport
            );
        }
        say_success( $out, "Added new letter 'STACK_REQUEST_READY' (email, print)" );

        # Map the item field so the item editor and batch modification offer it
        my ( $tag, $code ) =
            C4::Context->preference('marcflavour') eq 'UNIMARC' ? ( '995', 'd' ) : ( '952', 'k' );

        my ($mapped) = $dbh->selectrow_array(
            q{SELECT COUNT(*) FROM marc_subfield_structure WHERE kohafield = 'items.is_closed_stack'});
        my ($data) = $dbh->selectrow_array(
            q{SELECT COUNT(*) FROM items WHERE more_subfields_xml LIKE ?}, undef,
            qq{%code="$code"%}
        );
        my ($defined) = $dbh->selectrow_array(
            q{SELECT COUNT(*) FROM marc_subfield_structure WHERE tagfield = ? AND tagsubfield = ?},
            undef, $tag, $code
        );
        if ($mapped) {
            say_info( $out, "items.is_closed_stack is already mapped" );
        } elsif ( $defined || $data ) {
            say_warning(
                $out,
                "$tag\$$code is already in use: map items.is_closed_stack to a free subfield in your MARC frameworks"
            );
        } else {
            my $added = $dbh->do(
                q{
                    INSERT IGNORE INTO marc_subfield_structure
                        (frameworkcode, tagfield, tagsubfield, liblibrarian, libopac, repeatable, mandatory,
                         kohafield, tab, authorised_value, authtypecode, value_builder, seealso, hidden)
                    SELECT DISTINCT frameworkcode, ?, ?, 'Closed stack', 'Closed stack', 0, 0,
                        'items.is_closed_stack', 10, 'YES_NO', '', '', '', 0
                    FROM marc_subfield_structure WHERE tagfield = ?
                }, undef, $tag, $code, $tag
            );
            say_success( $out, "Mapped items.is_closed_stack to $tag\$$code in " . int($added) . " framework(s)" );
        }
    },
};
