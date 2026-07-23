#!/usr/bin/perl

use Modern::Perl;
use Test::More tests => 8;
use Test::NoWarnings;

use t::lib::TestBuilder;
use t::lib::Mocks;

use MARC::Field;
use Koha::Database;
use C4::Reserves qw( AddReserve );
use Koha::Biblio::Availability::Hold;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

subtest 'Patron ineligible blocks before item loop' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    my $patron = $builder->build_object( { class => 'Koha::Patrons', value => { gonenoaddress => 1 } } );
    my $biblio = $builder->build_sample_biblio;
    $builder->build_sample_item( { biblionumber => $biblio->biblionumber } );

    my $result = Koha::Biblio::Availability::Hold->check( { biblio => $biblio, patron => $patron } );

    ok( !$result->available,              'Not available when patron has bad address' );
    ok( $result->blockers->{bad_address}, 'bad_address blocker set' );

    $schema->storage->txn_rollback;
};

subtest 'Returns available when at least one item is holdable' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AllowHoldsOnDamagedItems', 0 );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );
    my $patron =
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
    my $biblio = $builder->build_sample_biblio;

    # One damaged, one good
    $builder->build_sample_item(
        { biblionumber => $biblio->biblionumber, damaged => 1, library => $library->branchcode } );
    my $good_item = $builder->build_sample_item(
        { biblionumber => $biblio->biblionumber, damaged => 0, library => $library->branchcode } );

    Koha::CirculationRules->set_rules(
        {
            categorycode => undef,
            branchcode   => undef,
            itemtype     => undef,
            rules        => { reservesallowed => 10, holds_per_record => 10 }
        }
    );

    my $result = Koha::Biblio::Availability::Hold->check( { biblio => $biblio, patron => $patron } );

    ok( $result->available, 'Available when at least one item is holdable' );
    is( $result->context->{available_item}->itemnumber, $good_item->itemnumber, 'Context has the available item' );

    $schema->storage->txn_rollback;
};

subtest 'no_item_available when all items blocked' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AllowHoldsOnDamagedItems', 0 );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );
    my $patron =
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
    my $biblio = $builder->build_sample_biblio;

    $builder->build_sample_item(
        { biblionumber => $biblio->biblionumber, damaged => 1, library => $library->branchcode } );
    $builder->build_sample_item(
        { biblionumber => $biblio->biblionumber, damaged => 1, library => $library->branchcode } );

    Koha::CirculationRules->set_rules(
        {
            categorycode => undef,
            branchcode   => undef,
            itemtype     => undef,
            rules        => { reservesallowed => 10, holds_per_record => 10 }
        }
    );

    my $result = Koha::Biblio::Availability::Hold->check( { biblio => $biblio, patron => $patron } );

    ok( !$result->available,                    'Not available when all items are damaged' );
    ok( $result->blockers->{no_item_available}, 'no_item_available blocker set' );

    $schema->storage->txn_rollback;
};

subtest 'Itemtype-specific hold limits apply to title-level holds' => sub {
    plan tests => 4;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'maxreserves',           0 );
    t::lib::Mocks::mock_preference( 'ReservesControlBranch', 'ItemHomeLibrary' );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );
    my $patron =
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
    my $itemtype = $builder->build_object( { class => 'Koha::ItemTypes' } );

    Koha::CirculationRules->delete;
    Koha::CirculationRules->set_rules(
        {
            categorycode => $patron->categorycode,
            branchcode   => $library->branchcode,
            itemtype     => $itemtype->itemtype,
            rules        => { reservesallowed => 1, holds_per_record => 99, holds_per_day => 99 },
        }
    );

    my @biblios = map {
        my $biblio = $builder->build_sample_biblio( { itemtype => $itemtype->itemtype } );
        $builder->build_sample_item(
            {
                biblionumber => $biblio->biblionumber,
                library      => $library->branchcode,
                itype        => $itemtype->itemtype,
            }
        );
        $biblio
    } 1 .. 2;

    my $result = Koha::Biblio::Availability::Hold->check( { biblio => $biblios[0], patron => $patron } );
    ok( $result->available, 'First title-level hold allowed' );

    C4::Reserves::AddReserve(
        {
            branchcode     => $library->branchcode,
            borrowernumber => $patron->borrowernumber,
            biblionumber   => $biblios[0]->biblionumber,
        }
    );

    $result = Koha::Biblio::Availability::Hold->check( { biblio => $biblios[1], patron => $patron } );
    ok( !$result->available,                    'Second title-level hold blocked by itemtype-specific limit' );
    ok( $result->blockers->{no_item_available}, 'no_item_available blocker set' );
    is(
        $result->context->{item_failures}->[0]->{blockers}->{too_many_reserves}, 1,
        'Item failure carries the too_many_reserves reason'
    );

    $schema->storage->txn_rollback;
};

subtest 'no_items when biblio has no items' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    my $patron = $builder->build_object( { class => 'Koha::Patrons' } );
    my $biblio = $builder->build_sample_biblio;

    my $result = Koha::Biblio::Availability::Hold->check( { biblio => $biblio, patron => $patron } );

    ok( !$result->available,           'Not available when biblio has no items' );
    ok( $result->blockers->{no_items}, 'no_items blocker set' );

    $schema->storage->txn_rollback;
};

subtest 'Host items (analytics) are considered' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'EasyAnalyticalRecords', 1 );
    t::lib::Mocks::mock_preference( 'marcflavour',           'MARC21' );

    my $library = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );
    my $patron =
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );

    # Biblio with no items of its own
    my $biblio = $builder->build_sample_biblio;

    # Host biblio with an item
    my $host_biblio = $builder->build_sample_biblio;
    my $host_item =
        $builder->build_sample_item( { biblionumber => $host_biblio->biblionumber, library => $library->branchcode } );

    # Add 773 field linking to host item
    my $record = $biblio->metadata->record;
    $record->append_fields(
        MARC::Field->new( '773', '0', ' ', '0' => $host_biblio->biblionumber, '9' => $host_item->itemnumber ) );
    $biblio->metadata->metadata( $record->as_xml_record('MARC21') )->store;

    Koha::CirculationRules->set_rules(
        {
            categorycode => undef,
            branchcode   => undef,
            itemtype     => undef,
            rules        => { reservesallowed => 10, holds_per_record => 10 }
        }
    );

    my $result = Koha::Biblio::Availability::Hold->check( { biblio => $biblio, patron => $patron } );

    ok( $result->available, 'Available via host item when biblio has no own items' );
    is( $result->context->{available_item}->itemnumber, $host_item->itemnumber, 'Host item found' );

    $schema->storage->txn_rollback;
};

subtest 'Query count stays flat as item count scales (bug 43124)' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    # Every item is already held by the patron, so each item's check reaches
    # (and is blocked by) item_already_on_hold - this, together with age
    # restriction, is precomputed once per biblio rather than queried per
    # item. If either regresses back to a per-item query, query count grows
    # with item count instead of staying flat.
    my $count_queries = sub {
        my ($n_items) = @_;

        my $library = $builder->build_object( { class => 'Koha::Libraries' } );
        my $patron =
            $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
        my $biblio = $builder->build_sample_biblio;

        for ( 1 .. $n_items ) {
            my $item = $builder->build_sample_item(
                { biblionumber => $biblio->biblionumber, library => $library->branchcode } );
            $builder->build_object(
                {
                    class => 'Koha::Holds',
                    value => {
                        itemnumber     => $item->itemnumber,
                        borrowernumber => $patron->borrowernumber,
                        biblionumber   => $biblio->biblionumber,
                    }
                }
            );
        }

        my $trace = q{};
        open my $fh, '>', \$trace or die $!;
        $schema->storage->debugfh($fh);
        $schema->storage->debug(1);

        my $result = Koha::Biblio::Availability::Hold->check( { biblio => $biblio, patron => $patron } );

        $schema->storage->debug(0);

        return ( $result, scalar( () = $trace =~ /^(?:SELECT|INSERT|UPDATE|DELETE)\b/mg ) );
    };

    my ( $result_10,  $queries_10 )  = $count_queries->(10);
    my ( $result_100, $queries_100 ) = $count_queries->(100);

    ok( !$result_10->available && !$result_100->available, 'Sanity: both runs correctly find no available item' )
        or diag("queries for 10 items: $queries_10, queries for 100 items: $queries_100");

    # A regression to per-item queries for either optimization would add
    # roughly 2 extra queries per extra item (90 extra items here) - a
    # generous absolute delta catches that while tolerating the couple of
    # genuinely per-item-type/branch queries (e.g. circulation rule lookups)
    # that are already cached elsewhere but not eliminated by this bug.
    cmp_ok( $queries_100 - $queries_10, '<', 20, 'Query count does not scale with item count (10 vs 100 items)' );

    $schema->storage->txn_rollback;
};
