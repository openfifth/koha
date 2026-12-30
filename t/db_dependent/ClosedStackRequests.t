#!/usr/bin/perl

# Copyright 2026 Koha Development team
#
# This file is part of Koha
#
# Koha is free software; you can redistribute it and/or modify it
# under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 3 of the License, or
# (at your option) any later version.
#
# Koha is distributed in the hope that it will be useful, but
# WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Koha; if not, see <https://www.gnu.org/licenses>.

use Modern::Perl;
use Test::More;
use Test::NoWarnings 'had_no_warnings';
use Test::MockModule;
use Storable qw( dclone );
use FindBin  qw( $Bin );
use CGI;
use C4::Auth;
use C4::Circulation qw( AddIssue AddReturn );
use C4::HoldsQueue  ();

use C4::Reserves qw( AddReserve CheckReserves IsAvailableForItemLevelRequest ModReserveAffect SuspendAll );
use Koha::Cache::Memory::Lite;
use Koha::CirculationRules;
use Koha::Database;
use Koha::DateUtils qw( dt_from_string );
use Koha::Holds;
use Koha::Items;
use Koha::BackgroundJobs;
use Koha::Biblios;
use Koha::BackgroundJob::BatchUpdateItem;
use t::lib::Mocks;
use t::lib::TestBuilder;

# Run only against a disposable test database. All fixtures are rolled back.
my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;
$schema->storage->txn_begin;

my $indexer = Test::MockModule->new('Koha::SearchEngine::Indexer');
$indexer->mock( index_records => sub { return; } );    # Fixtures never reach an external search index.

t::lib::Mocks::mock_preference( 'IndependentBranches',           0 );
t::lib::Mocks::mock_preference( 'AllowHoldsOnDamagedItems',      0 );
t::lib::Mocks::mock_preference( 'item-level_itypes',             1 );
t::lib::Mocks::mock_preference( 'SkipHoldTrapOnNotForLoanValue', '' );
t::lib::Mocks::mock_preference( 'TrapHoldsOnOrder',              0 );
t::lib::Mocks::mock_preference( 'LocalHoldsPriority',            'None' );
t::lib::Mocks::mock_preference( 'LocalHoldsExclusivityPeriod',   0 );
t::lib::Mocks::mock_preference( 'UseBranchTransferLimits',       0 );
t::lib::Mocks::mock_preference( 'ReservesControlBranch',         'ItemHomeLibrary' );
t::lib::Mocks::mock_preference( 'AgeRestrictionMarker',          '' );
t::lib::Mocks::mock_preference( 'RealTimeHoldsQueue',            0 );

my $library = $builder->build_object( { class => 'Koha::Libraries' } );
my $patron  = $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
t::lib::Mocks::mock_userenv( { patron => $patron, branchcode => $library->branchcode } );
my $itemtype = $builder->build_object( { class => 'Koha::ItemTypes', value => { notforloan => 0 } } );
Koha::CirculationRules->set_rules(
    {
        branchcode => undef, itemtype => $itemtype->itemtype,
        rules      => { holdallowed => 'from_any_library', hold_fulfillment_policy => 'any' },
    }
);

sub new_item {
    my ($values) = @_;
    my $biblioitem = $builder->build_object(
        { class => 'Koha::Biblioitems', value => { itemtype => $itemtype->itemtype, agerestriction => undef } } );
    return $builder->build_object(
        {
            class => 'Koha::Items',
            value => {
                biblionumber       => $biblioitem->biblionumber, biblioitemnumber => $biblioitem->biblioitemnumber,
                homebranch         => $library->branchcode,      holdingbranch    => $library->branchcode,
                itype              => $itemtype->itemtype,       is_closed_stack  => 1,
                itemlost           => 0, withdrawn => 0, damaged => 0, notforloan => 0, onloan => undef,
                more_subfields_xml => undef,
                %{ $values // {} },
            },
        }
    )->get_from_storage;
}

sub new_hold {
    my ( $item, $values ) = @_;
    return $builder->build_object(
        {
            class => 'Koha::Holds',
            value => {
                biblionumber         => $item->biblionumber,     itemnumber => $item->itemnumber,
                borrowernumber       => $patron->borrowernumber, branchcode => $library->branchcode,
                priority             => 1,     suspend      => 0,     found => undef, reservedate => '2000-01-01',
                expirationdate       => undef, waitingdate  => undef, cancellationdate => undef,
                suspend_until        => undef, itemtype     => undef, item_group_id    => undef, item_level_hold => 1,
                hold_group_id        => undef, non_priority => 0,     lowestPriority   => 0,
                closed_stack_request => 0,
                %{ $values // {} },
            },
        }
    )->get_from_storage;
}

sub new_transfer {
    my ($item) = @_;
    return $builder->build_object(
        {
            class => 'Koha::Item::Transfers',
            value => {
                itemnumber  => $item->itemnumber,    frombranch    => $library->branchcode,
                tobranch    => $library->branchcode, daterequested => \'NOW()', datesent => \'NOW()',
                datearrived => undef,                datecancelled => undef,
            },
        }
    );
}

subtest 'Direct queue entry points reject requests while disabled' => sub {
    my $item = new_item();
    my $hold = new_hold($item);
    my $auth = Test::MockModule->new('C4::Auth');
    $auth->mock( get_template_and_user => sub { die "CSR queue reached authentication\n"; } );
    my $cgi_mock = Test::MockModule->new('CGI');
    $cgi_mock->mock( redirect => sub { die "CSR queue disabled\n"; } );

    # Stop at the real controller's redirect or authentication boundary, before
    # rendering or mutating a hold. No test-only API is needed on the baseline.
    for my $op ( '', 'cud-print_slip', 'cud-cancel_reserve' ) {
        my $cgi = CGI->new( { op => $op, reserve_id => $hold->id } );
        $cgi_mock->mock( new => sub { return $cgi; } );
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            do "$Bin/../../circ/closed-stack-requests.pl";
            is(
                $@, $enabled ? "CSR queue reached authentication\n" : "CSR queue disabled\n",
                "Direct queue op '$op' follows preference=$enabled"
            );
            is( $hold->get_from_storage->found, undef, 'Entry check preserves the hold state' );
            ok( $hold->get_from_storage, 'Entry check preserves pending hold' );
        }
        $cgi_mock->unmock('new');
    }
};

subtest 'Item flags, forcing and OPAC cancellation' => sub {
    for my $flag ( 0, 1 ) {
        my $item   = new_item( { is_closed_stack => $flag } );
        my $biblio = $item->biblio;
        Koha::CirculationRules->set_rules(
            {
                branchcode => $library->branchcode, categorycode => $patron->categorycode,
                itemtype   => $itemtype->itemtype,  rules        => { opacitemholds => 'Y' },
            }
        );
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            is( $item->get_from_storage->is_closed_stack, $flag, 'Stored flag survives preference changes' );
            is(
                $item->can_be_stack_requested, $enabled && $flag ? 1 : 0,
                'Free item request availability'
            );
            $item->notforloan(1)->store;
            is(
                IsAvailableForItemLevelRequest( $item, $patron ), $enabled && $flag ? 1 : 0,
                'Positive notforloan bypass needs both enabled preference and flagged item'
            );
            $item->notforloan(0)->store;
            is(
                Koha::CirculationRules->get_opacitemholds_policy( { item => $item, patron => $patron } ),
                $enabled && $flag ? 'F' : 'Y', 'Normal item-level rule remains effective when disabled'
            );
        }
        my $hold = new_hold( $item, { closed_stack_request => 1 } );
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            is(
                $hold->is_cancelable_from_opac, $enabled ? 0 : 1,
                'Pending request cancellation follows the hold, not the item flag'
            );
            is(
                $item->can_be_stack_requested, 0,
                'Existing hold prevents another closed stack request'
            );
            is(
                $item->holds->forced_hold_level, $enabled ? undef : 'item',
                'A request forces no hold level; as an ordinary hold it does'
            );
            for my $found ( 'W', 'T', 'P' ) {
                $hold->found($found)->store;
                is( $hold->is_cancelable_from_opac, 0, "Found hold $found cannot be cancelled" );
            }
            $hold->found(undef)->store;
        }
    }
};

subtest 'Normal item query and filling holds' => sub {
    for my $item_level ( 0, 1 ) {
        t::lib::Mocks::mock_preference( 'item-level_itypes', $item_level );
        my $item     = new_item();
        my $ordinary = new_item( { is_closed_stack => 0 } );
        my $items    = Koha::Items->search( { 'me.itemnumber' => [ $item->id, $ordinary->id ] } );
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            is( $items->filter_by_for_hold->count,     2, 'A free closed stack item is holdable through Place hold' );
            is( $items->filter_by_closed_stack->count, $enabled ? 1 : 0, 'Closed stack count is zero OFF' );
        }
        my $hold = new_hold($item);
        new_hold( $item, { priority => 2 } );
        new_hold($ordinary);
        new_hold( $ordinary, { priority => 2 } );
        my $loan     = new_item( { onloan => '2099-01-01' } );
        my $checkout = $builder->build_object(
            {
                class => 'Koha::Checkouts',
                value => {
                    itemnumber => $loan->id,            borrowernumber  => $patron->id,
                    branchcode => $library->branchcode, date_due        => '2099-01-01',
                    issuedate  => '2000-01-01',         onsite_checkout => 0, auto_renew => 0,
                },
            }
        );
        $items = Koha::Items->search( { 'me.itemnumber' => [ $item->id, $ordinary->id, $loan->id ] } );
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            is(
                $item->holds->get_items_that_can_fill->count, $enabled ? 0 : 1,
                'OFF permits flagged item to fill ordinary holds without duplicate join rows'
            );
            my $filtered = $items->filter_by_for_hold;
            is( $filtered->count, 3, "Each held or loaned item is counted once, enabled=$enabled" );
            my @matches = $filtered->as_list;
            is( scalar @matches, 3, "Iteration has no duplicate hold joins, enabled=$enabled" );
            is_deeply(
                [ sort { $a <=> $b } map { $_->id } @matches ],
                [ sort { $a <=> $b } ( $item->id, $ordinary->id, $loan->id ) ],
                "Exact item identities include held flagged, ordinary and loaned controls, enabled=$enabled"
            );
            is(
                $filtered->search( { 'me.itemnumber' => $ordinary->id } )->count, 1,
                "Caller item filter preserves the ordinary control, enabled=$enabled"
            );
        }
        my $other_library = $builder->build_object( { class => 'Koha::Libraries' } );
        my $remote        = new_item( { is_closed_stack => 0, homebranch => $other_library->branchcode } );
        my $branch_items  = Koha::Items->search( { 'me.itemnumber' => [ $ordinary->id, $remote->id ] } );
        t::lib::Mocks::mock_userenv( { patron => $patron, branchcode => $library->branchcode, flags => 2 } );
        t::lib::Mocks::mock_preference( 'IndependentBranches', 1 );
        ok( C4::Context->only_my_library, 'Branch restriction is active for the query control' );
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            is_deeply(
                [ map { $_->id } $branch_items->filter_by_for_hold->as_list ], [ $ordinary->id ],
                "Only-my-library and caller item scope are preserved, enabled=$enabled"
            );
        }
        t::lib::Mocks::mock_preference( 'IndependentBranches', 0 );
        t::lib::Mocks::mock_userenv( { patron => $patron, branchcode => $library->branchcode } );
        $item->itemlost(1)->store;
        t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 0 );
        is( $item->holds->get_items_that_can_fill->count, 0, 'Normal lost policy still blocks filling OFF' );
        $item->itemlost(0)->onloan('2099-01-01')->store;
        is( $item->holds->get_items_that_can_fill->count, 0, 'Normal checkout policy still blocks filling OFF' );
        $item->onloan(undef)->store;
        new_transfer($item);
        is( $item->holds->get_items_that_can_fill->count, 0, 'Normal transfer policy still blocks filling OFF' );
    }
    t::lib::Mocks::mock_preference( 'item-level_itypes', 1 );
    my $item = new_item();
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    ok( $item->can_be_stack_requested, 'Free flagged item is requestable ON' );
    my $checkout = $builder->build_object(
        { class => 'Koha::Checkouts', value => { itemnumber => $item->id, borrowernumber => $patron->id } } );
    is( $item->can_be_stack_requested, 0, 'Checkout blocks a closed stack request' );
    $checkout->delete;
    new_transfer($item);
    is( $item->can_be_stack_requested, 0, 'Transfer blocks a closed stack request' );
};

subtest 'Item-level request and hold trapping policies' => sub {
    my $item = new_item();
    Koha::CirculationRules->set_rules(
        {
            branchcode => $library->branchcode, categorycode => $patron->categorycode,
            itemtype   => $itemtype->itemtype,
            rules      => { reservesallowed => 1000, holds_per_record => 100, holds_per_day => 1000 },
        }
    );
    Koha::CirculationRules->set_rule(
        {
            branchcode => $library->branchcode, categorycode => $patron->categorycode,
            rule_name  => 'max_holds',          rule_value   => 1000
        }
    );
    for my $onshelf ( 0, 1, 2 ) {
        Koha::CirculationRules->set_rules(
            {
                branchcode => $library->branchcode, categorycode => $patron->categorycode,
                itemtype   => $itemtype->itemtype,  rules        => { onshelfholds => $onshelf },
            }
        );
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            Koha::Cache::Memory::Lite->get_instance->clear_from_cache(
                sprintf 'ItemsAnyAvailableAndNotRestricted:%s:%s', $patron->id, $item->biblionumber );
            is(
                !!IsAvailableForItemLevelRequest( $item, $patron ), $enabled || $onshelf == 1 ? 1 : '',
                "Free flagged item uses normal onshelf=$onshelf policy OFF"
            );
        }
    }
    my $hold = new_hold($item);
    for my $notforloan ( -1, 0, 1 ) {
        $item->notforloan($notforloan)->store;
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            my ($status) = CheckReserves($item);
            is(
                $status, $enabled || $notforloan == 0 ? 'Reserved' : undef,
                "Hold trapping respects notforloan=$notforloan OFF"
            );
        }
    }
    $item->notforloan(1)->store;
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 0 );
    is( IsAvailableForItemLevelRequest( $item, $patron ), 0, 'Positive item notforloan blocks request OFF' );
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    is( IsAvailableForItemLevelRequest( $item, $patron ), 1, 'Flagged item bypasses notforloan ON' );
    $item->notforloan(0)->store;
    $itemtype->notforloan(1)->store;

    for my $enabled ( 0, 1 ) {
        t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
        is( IsAvailableForItemLevelRequest( $item, $patron ), $enabled, 'Itemtype notforloan bypass only ON' );
        my ($status) = CheckReserves($item);
        is( $status, $enabled ? 'Reserved' : undef, 'Itemtype notforloan trapping bypass only ON' );
    }
    $itemtype->notforloan(0)->store;
    for my $field ( 'itemlost', 'withdrawn', 'damaged' ) {
        $item->$field(1)->store;
        for my $enabled ( 0, 1 ) {
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            is( IsAvailableForItemLevelRequest( $item, $patron ), 0, "$field still blocks request, enabled=$enabled" );
        }
        $item->$field(0)->store;
    }
};

subtest 'Checking in a closed stack item does not fill an ordinary title hold' => sub {
    my $borrower =
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
    for my $enabled ( 1, 0 ) {
        t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
        my $closed   = new_item();
        my $ordinary = new_item(
            {
                biblionumber    => $closed->biblionumber, biblioitemnumber => $closed->biblioitemnumber,
                is_closed_stack => 0,
            }
        );
        AddIssue( $borrower, $closed->barcode,   dt_from_string()->add( days => 7 ) );
        AddIssue( $borrower, $ordinary->barcode, dt_from_string()->add( days => 7 ) );
        my $title_hold = new_hold( $closed, { itemnumber => undef, item_level_hold => 0 } );

        my ( $returned, $messages ) = AddReturn( $closed->barcode, $library->branchcode );
        ok( $returned && $messages->{WasReturned}, "Checked-out flagged item is returned, enabled=$enabled" );
        is(
            $messages->{ResFound}{reserve_id}, $enabled ? undef : $title_hold->id,
            "Checked-in flagged item only traps a title hold when the feature is disabled, enabled=$enabled"
        );
        is( $title_hold->get_from_storage->found,      undef, 'The hold is still pending' );
        is( $title_hold->get_from_storage->itemnumber, undef, 'The hold is still for a title' );

        ( $returned, $messages ) = AddReturn( $ordinary->barcode, $library->branchcode );
        ok( $returned && $messages->{WasReturned}, "Checked-out ordinary item is returned, enabled=$enabled" );
        is( $messages->{ResFound}{reserve_id}, $title_hold->id, 'The ordinary item is offered for the title hold' );
    }
};

subtest 'A queue target cannot take a closed stack item away from its direct request' => sub {
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    t::lib::Mocks::mock_preference( 'ReservesNeedReturns',       1 );

    my $item       = new_item( { notforloan => 1 } );
    my $title_hold = new_hold( $item, { itemnumber => undef, item_level_hold => 0 } );
    C4::HoldsQueue::AddToHoldTargetMap(
        {
            $item->id => {
                borrowernumber => $title_hold->borrowernumber, biblionumber => $item->biblionumber,
                holdingbranch  => $item->holdingbranch, item_level => 0, reserve_id => $title_hold->id,
            },
        }
    );
    my ($status) = CheckReserves($item);
    is( $status, '', 'An unfilled title hold is ineligible even when targeted by the queue' );
    ok( $item->can_be_stack_requested, 'The item is available for a direct closed stack request' );

    my $requester =
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
    my $direct_id = AddReserve(
        {
            branchcode => $library->branchcode, borrowernumber => $requester->id, biblionumber => $item->biblionumber,
            itemnumber => $item->id,            priority       => 2,
        }
    );
    my ( undef, $messages ) = AddReturn( $item->barcode, $library->branchcode );
    is( $messages->{ResFound}{reserve_id}, $direct_id, 'Scanning the retrieved item finds the direct request' );
    ModReserveAffect( $item->id, $requester->id, 0, $direct_id );
    is( Koha::Holds->find($direct_id)->found, 'W',   'The direct request becomes waiting' );
    is( $title_hold->get_from_storage->found, undef, 'The ordinary title hold stays pending' );

    my $waiting_item = new_item();
    my $waiting_hold = new_hold( $waiting_item, { item_level_hold => 0, found => 'W', priority => 0 } );
    my ( $waiting_status, $matched_hold ) = CheckReserves($waiting_item);
    is( $waiting_status,             'Waiting',         'A hold already waiting on this item remains recognized' );
    is( $matched_hold->{reserve_id}, $waiting_hold->id, 'The existing allocation is preserved' );
};

subtest 'Queued batch edits use the execution preference without changing the payload' => sub {
    my $jobs = Test::MockModule->new('Koha::BackgroundJob');
    $jobs->mock( connect => sub { return; } );    # No external message broker.

    for my $case (
        [ 'direct set',  0, 1, 0 ], [ 'direct clear',        1, 0, 0 ],
        [ 'regex clear', 1, 0, 1 ], [ 'regex set from zero', 0, 1, 1 ],
        )
    {
        my ( $name, $stored_flag, $requested_flag, $regex ) = @$case;
        for my $enabled ( 0, 1 ) {
            my $item =
                new_item( { is_closed_stack => $stored_flag, itemnotes => 'old note', copynumber => 'old copy' } );
            my $outside = new_item( { is_closed_stack => $stored_flag, itemnotes => 'outside' } );
            $item->biblio->frameworkcode('')->store;
            my $args = {
                record_ids => [ $item->id ],
                new_values => { itemnotes  => 'new note' },
                regex_mod  => { copynumber => { search => 'old', replace => 'new', modifiers => '' } },
            };
            if ($regex) {
                $args->{regex_mod}->{is_closed_stack} = {
                    search => "$stored_flag", replace => "$requested_flag", modifiers => '',
                };
            } else {
                $args->{new_values}->{is_closed_stack} = $requested_flag;
            }
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
            my $job_id         = Koha::BackgroundJob::BatchUpdateItem->new->enqueue($args);
            my $job            = Koha::BackgroundJobs->find($job_id)->_derived_class;
            my $queued         = dclone( $job->decoded_data );
            my $execution_args = dclone($queued);
            t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
            $job->process($execution_args);

            # Existing regex handling skips false old values, including flag 0.
            my $expected_flag = $enabled && !( $regex && !$stored_flag ) ? $requested_flag : $stored_flag;
            my $stored        = $item->get_from_storage;
            is( $stored->is_closed_stack,              $expected_flag, "$name honors execution preference=$enabled" );
            is( $stored->itemnotes,                    'new note',     'Ordinary direct update still runs' );
            is( $stored->copynumber,                   'new copy',     'Ordinary regex update still runs' );
            is( $outside->get_from_storage->itemnotes, 'outside',      'Frozen job IDs exclude other items' );
            is_deeply( $execution_args, $queued, 'Execution argument hashes are untouched' );
            my $finished = $job->get_from_storage->decoded_data;
            is_deeply( $finished->{new_values}, $queued->{new_values}, 'Stored direct payload survives execution' );
            is_deeply( $finished->{regex_mod},  $queued->{regex_mod},  'Stored regex payload survives execution' );
            is_deeply( $finished->{record_ids}, $queued->{record_ids}, 'Stored target IDs survive execution' );
            is_deeply( $finished->{report}->{errors}, [],              'No batch errors' );
            is_deeply(
                $finished->{report}->{modified_itemnumbers}, [ $item->id ],
                'Report names only the modified target'
            );
            is( $finished->{report}->{total_records}, 1, 'Job size remains unchanged' );
            is(
                $finished->{report}->{modified_fields}, 2 + ( $stored_flag != $expected_flag ? 1 : 0 ),
                'Report counts only effective ordinary and enabled flag changes'
            );
        }
    }
};

subtest 'Placing a local hold does not skip closed stack retrieval' => sub {
    t::lib::Mocks::mock_preference( 'ReservesNeedReturns',            0 );
    t::lib::Mocks::mock_preference( 'HoldsNeedProcessingSIP',         0 );
    t::lib::Mocks::mock_preference( 'AllowHoldDateInFuture',          0 );
    t::lib::Mocks::mock_preference( 'HoldFeeMode',                    'any_time_is_collected' );
    t::lib::Mocks::mock_preference( 'emailLibrarianWhenHoldIsPlaced', 0 );
    t::lib::Mocks::mock_preference( 'EmailPatronWhenHoldIsPlaced',    0 );
    for my $enabled ( 0, 1 ) {
        t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
        for my $flagged ( 0, 1 ) {
            my $item = new_item( { is_closed_stack => $flagged } );
            my $id   = AddReserve(
                {
                    branchcode      => $library->branchcode, borrowernumber => $patron->id,
                    biblionumber    => $item->biblionumber,  itemnumber     => $item->id,
                    priority        => 1,     found                         => undef, reservation_date => '2000-01-01',
                    expiration_date => undef, patron_expiration_date        => undef, non_priority     => 0,
                }
            );
            my $hold   = Koha::Holds->find($id);
            my $queued = $enabled && $flagged;
            is( $hold->found,    $queued ? undef : 'W', "Placement found state: enabled=$enabled flagged=$flagged" );
            is( $hold->priority, $queued ? 1     : 0,   "Placement priority: enabled=$enabled flagged=$flagged" );
            is(
                $hold->is_pending_stack_request, $queued ? 1 : 0,
                "Placement queue membership: enabled=$enabled flagged=$flagged"
            );
            if ($queued) {
                ModReserveAffect( $item->id, $patron->id, 0, $id );
                $hold = $hold->get_from_storage;
                is( $hold->found,                    'W', 'Retrieval sets the request waiting' );
                is( $hold->priority,                 0,   'Retrieval clears queue priority' );
                is( $hold->is_pending_stack_request, 0,   'Retrieved request leaves the retrieval queue' );
            }
        }
    }
};

subtest 'Bulk suspension protects the current retrieval queue and resumes legacy holds' => sub {
    for my $enabled ( 0, 1 ) {
        t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
        my $borrower =
            $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
        my $ordinary = new_hold( new_item( { is_closed_stack => 0 } ), { borrowernumber => $borrower->id } );
        my $request  = new_hold( new_item(), { borrowernumber => $borrower->id, closed_stack_request => 1 } );
        my $legacy =
            new_hold( new_item(), { borrowernumber => $borrower->id, suspend => 1, suspend_until => '2099-01-01' } );
        my $waiting = new_hold(
            new_item( { is_closed_stack => 0 } ),
            { borrowernumber => $borrower->id, found => 'W', priority => 0, waitingdate => '2000-01-01' }
        );
        my $outside = new_hold( new_item( { is_closed_stack => 0 } ) );
        is( $request->is_pending_stack_request, $enabled, "Request is classified before suspension, enabled=$enabled" );
        SuspendAll( borrowernumber => $borrower->id, suspend => 1, suspend_until => '2099-12-31' );
        $request = $request->get_from_storage;
        is( $ordinary->get_from_storage->suspend, 1,                'Ordinary hold is suspended' );
        is( $request->suspend,                    $enabled ? 0 : 1, 'Only the enabled retrieval queue is protected' );
        is(
            $request->suspend_until, $enabled ? undef : '2099-12-31 00:00:00',
            'Protected request has no suspension date'
        );
        is( $legacy->get_from_storage->suspend,  1,   'Existing suspended flagged hold remains suspended' );
        is( $waiting->get_from_storage->suspend, 0,   'Found control remains unchanged' );
        is( $waiting->found,                     'W', 'Found control keeps its status' );
        is( $outside->get_from_storage->suspend, 0,   'Another patron is unchanged' );

        $request->suspend(1)->suspend_until('2099-01-01')->store;
        SuspendAll( borrowernumber => $borrower->id, suspend => 0 );
        for my $hold ( $ordinary, $request, $legacy ) {
            $hold = $hold->get_from_storage;
            is( $hold->suspend,       0,     'Bulk resume includes ordinary and legacy flagged holds' );
            is( $hold->suspend_until, undef, 'Bulk resume clears the suspension date' );
        }
        is( $waiting->get_from_storage->found,   'W', 'Resume preserves found control' );
        is( $outside->get_from_storage->suspend, 0,   'Resume preserves another patron' );
    }
};

subtest 'The request type is stored when a hold is placed' => sub {
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    t::lib::Mocks::mock_preference( 'ReservesNeedReturns',       1 );

    my $place = sub {
        my ( $biblionumber, $itemnumber, $borrower ) = @_;
        my $id = AddReserve(
            {
                branchcode   => $library->branchcode, borrowernumber => $borrower->borrowernumber,
                biblionumber => $biblionumber,        itemnumber     => $itemnumber,
                priority     => Koha::Holds->search( { biblionumber => $biblionumber } )->count + 1,
            }
        );
        return Koha::Holds->find($id);
    };
    my $new_patron = sub {
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
    };

    is( new_item( { itemlost  => 1 } )->can_be_stack_requested, 0, 'Lost item cannot be requested' );
    is( new_item( { withdrawn => 1 } )->can_be_stack_requested, 0, 'Withdrawn item cannot be requested' );
    is( new_item( { damaged   => 1 } )->can_be_stack_requested, 0, 'Damaged item cannot be requested' );

    my $item  = new_item();
    my $title = $place->( $item->biblionumber, undef, $new_patron->() );
    my $other = $place->( $item->biblionumber, undef, $new_patron->() );
    my $first = $new_patron->();
    my $hold  = $place->( $item->biblionumber, $item->itemnumber, $first );

    is( $hold->closed_stack_request,       1, 'Hold on an available stack item is a request' );
    is( $title->closed_stack_request,      0, 'Title hold is not a request' );
    is( $hold->get_from_storage->priority, 1, 'Request goes ahead of queued title holds' );
    is_deeply(
        [ map { $_->get_from_storage->priority } $title, $other ],
        [ 2,                                             3 ],
        'Title holds keep their order'
    );

    my $second = $place->( $item->biblionumber, $item->itemnumber, $new_patron->() );
    is( $second->closed_stack_request, 0, 'Next hold on the same item is ordinary' );

    C4::Reserves::AlterPriority( 'top',    $second->reserve_id );
    C4::Reserves::AlterPriority( 'bottom', $hold->reserve_id );
    is( $hold->get_from_storage->priority, 1, 'A pending request cannot be moved, nor overtaken' );
    my ( undef, $captured ) = CheckReserves($item);
    is( $captured->{reserve_id}, $hold->reserve_id, 'The requester captures the item' );

    is( $hold->is_pending_stack_request, 1, 'Request is pending' );
    is( $hold->is_cancelable_from_opac,  0, 'Patron cannot cancel a pending request' );
    my $suspended = eval { $hold->suspend_hold; 1 };
    ok( !$suspended && ref $@ eq 'Koha::Exceptions::Hold::CannotSuspendStackRequest', 'Cannot be suspended' );

    my $elsewhere = new_item( { is_closed_stack => 0 } );
    my $ordinary  = $place->( $elsewhere->biblionumber, $elsewhere->itemnumber, $first );
    SuspendAll( borrowernumber => $first->borrowernumber );
    is( $ordinary->get_from_storage->suspend, 1, 'Suspend all suspends ordinary holds' );
    is( $hold->get_from_storage->suspend,     0, 'and leaves the pending request' );
    is(
        $first->holds->search( { 'me.biblionumber' => $item->biblionumber } )->forced_hold_level, undef,
        'A request does not force the hold level'
    );

    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 0 );
    is( $hold->is_pending_stack_request, 0, 'Preference off: no longer pending' );
    is( $hold->is_cancelable_from_opac,  1, 'Preference off: patron can cancel' );
    my $off_item = new_item();
    is(
        $place->( $off_item->biblionumber, $off_item->itemnumber, $first )->closed_stack_request, 0,
        'Preference off: nothing is stored as a request'
    );

    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    my $held  = new_item();
    my $plain = new_hold( $held, { closed_stack_request => 0 } );
    is( $plain->get_from_storage->closed_stack_request, 0, 'Flagging a held item changes nothing' );
};

subtest 'A title hold needs a copy that is not in the stacks' => sub {
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests',      1 );
    t::lib::Mocks::mock_preference( 'AllowHoldsOnPatronsPossessions', 1 );
    t::lib::Mocks::mock_preference( 'maxreserves',                    0 );
    my $borrower =
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
    $library->pickup_location(1)->store;
    my $can = sub {
        my ( $item, $params ) = @_;
        Koha::Cache::Memory::Lite->get_instance->flush;
        return C4::Reserves::CanBookBeReserved(
            $borrower->borrowernumber, $item->biblionumber, $library->branchcode,
            $params
        )->{status};
    };

    my $stack_only = new_item();
    isnt( $can->( $stack_only, { title_level => 1 } ), 'OK', 'No title hold on a stack-only record' );
    is( $can->($stack_only), 'OK', 'The record can still be requested' );

    my $on_loan = new_item(
        {
            biblionumber    => $stack_only->biblionumber, biblioitemnumber => $stack_only->biblioitemnumber,
            is_closed_stack => 0,                         onloan           => '2000-01-01',
        }
    );
    is( $can->( $stack_only, { title_level => 1 } ), 'OK', 'An open copy on loan is enough' );
};

subtest 'Stack copies and stack requests are not queued' => sub {
    t::lib::Mocks::mock_preference( 'StaticHoldsQueueWeight',    '' );
    t::lib::Mocks::mock_preference( 'RandomizeHoldsQueueWeight', 0 );
    t::lib::Mocks::mock_preference( 'HoldsQueueSkipClosed',      0 );
    t::lib::Mocks::mock_preference( 'UseTransportCostMatrix',    0 );
    $library->pickup_location(1)->store;

    my $queued = sub {
        my ($biblionumber) = @_;
        C4::HoldsQueue::CreateQueue( { unallocated => 0 } );
        return [ map { $_->get_column('itemnumber') }
                $schema->resultset('TmpHoldsqueue')->search( { biblionumber => $biblionumber } ) ];
    };
    my $title_hold = sub {
        my ($item) = @_;
        new_hold( $item, { itemnumber => undef, item_level_hold => 0, reservedate => '2000-01-01' } );
    };

    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    my $stack = new_item();
    my $open  = new_item(
        { biblionumber => $stack->biblionumber, biblioitemnumber => $stack->biblioitemnumber, is_closed_stack => 0 } );
    $title_hold->($stack);
    is_deeply( $queued->( $stack->biblionumber ), [ $open->itemnumber ], 'Title hold is sent to the open copy' );

    my $alone = new_item();
    $title_hold->($alone);
    is_deeply( $queued->( $alone->biblionumber ), [], 'Nothing to pull for a stack-only record' );

    my $requested = new_item();
    new_hold( $requested, { closed_stack_request => 1 } );
    is_deeply( $queued->( $requested->biblionumber ), [], 'A stack request is not queued' );

    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 0 );
    is_deeply( $queued->( $alone->biblionumber ), [ $alone->itemnumber ], 'Preference off: queued as usual' );
};

subtest 'One button says what placing will do' => sub {
    my $copy = sub {
        my ( $first, $values ) = @_;
        return new_item(
            {
                biblionumber => $first->biblionumber, biblioitemnumber => $first->biblioitemnumber,
                %{$values}
            }
        );
    };
    my $action = sub { Koha::Biblios->find( $_[0]->biblionumber )->hold_action };

    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    my $stack = new_item();
    is( $action->($stack),                                 'stack_request', 'Only stack copies' );
    is( $action->( new_item( { is_closed_stack => 0 } ) ), 'hold',          'No stack copy' );

    my $mixed = new_item();
    $copy->( $mixed, { is_closed_stack => 0 } );
    is( $action->($mixed), 'mixed', 'Both kinds' );

    my $out = new_item( { onloan => '2000-01-01' } );
    $builder->build_object(
        {
            class => 'Koha::Checkouts',
            value => { itemnumber => $out->itemnumber, borrowernumber => $patron->borrowernumber }
        }
    );
    is( $action->($out), 'hold', 'Every stack copy out: it can only be held' );
    $copy->( $out, {} );
    is( $action->($out), 'mixed', 'One stack copy free, one out' );

    $copy->( $stack, { is_closed_stack => 0, itemlost => 1 } );
    is( $action->($stack), 'stack_request', 'Lost copies are ignored' );

    my $reference = new_item( { notforloan => 1 } );
    my $record    = Koha::Biblios->find( $reference->biblionumber );
    is( $record->items->filter_by_for_hold->count, 1, 'A not for loan stack copy can be placed on' );

    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 0 );
    is( $action->($reference),                     'hold', 'Preference off' );
    is( $record->items->filter_by_for_hold->count, 0,      'Preference off: not for loan stays unavailable' );
};

subtest 'Review fixes' => sub {
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    t::lib::Mocks::mock_preference( 'ReservesNeedReturns',       1 );
    $library->pickup_location(1)->store;

    my $new_patron = sub {
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
    };
    my $place = sub {
        my ( $item, $borrower, $branch ) = @_;
        my $id = AddReserve(
            {
                branchcode   => $branch // $library->branchcode, borrowernumber => $borrower->borrowernumber,
                biblionumber => $item->biblionumber,             itemnumber     => $item->itemnumber,
                priority     => Koha::Holds->search( { biblionumber => $item->biblionumber } )->count + 1,
            }
        );
        return Koha::Holds->find($id);
    };

    # Checking out to the requester
    my $item = $builder->build_sample_item( { library => $library->branchcode, itype => $itemtype->itemtype } );
    $item->is_closed_stack(1)->store;
    my $requester = $new_patron->();
    my $request   = $place->( $item, $requester );
    $request->set_waiting;
    my ( undef, $confirm ) = C4::Circulation::CanBookBeIssued( $requester, $item->barcode );
    ok( !$confirm->{resstackrequest}, 'The requester collects without a confirmation' );
    ( undef, $confirm ) = C4::Circulation::CanBookBeIssued( $new_patron->(), $item->barcode );
    ok( $confirm->{resstackrequest}, 'Anyone else is warned it was requested from the stacks' );

    # Staff controls on a pending request
    $item      = new_item();
    $requester = $new_patron->();
    $request   = $place->( $item, $requester );
    my $second = $place->( $item, $new_patron->() );

    C4::Reserves::ToggleLowestPriority( $request->reserve_id );
    $request = $request->get_from_storage;
    is( $request->priority,       1, 'Lowest priority cannot push a pending request down' );
    is( $request->lowestPriority, 0, 'and is not set on it' );

    C4::Reserves::ModReserve(
        {
            reserve_id => $request->reserve_id, rank => 1, branchcode => $library->branchcode,
            itemnumber => undef, item_level_hold => 0
        }
    );
    $request = $request->get_from_storage;
    is( $request->itemnumber,      $item->itemnumber, 'A pending request keeps its item' );
    is( $request->item_level_hold, 1,                 'and stays an item level hold' );
    $request->change_type;
    is( $request->get_from_storage->itemnumber, $item->itemnumber, 'Changing hold type leaves it alone' );
    is( $request->move_hold( { new_itemnumber => new_item()->itemnumber } )->{success}, 0, 'It cannot be moved' );

    # A local hold does not jump a pending request
    t::lib::Mocks::mock_preference( 'LocalHoldsPriority',              'GiveLibrary' );
    t::lib::Mocks::mock_preference( 'LocalHoldsPriorityScope',         'capture_and_queue' );
    t::lib::Mocks::mock_preference( 'LocalHoldsPriorityPatronControl', 'PickupLibrary' );
    t::lib::Mocks::mock_preference( 'LocalHoldsPriorityItemControl',   'homebranch' );
    my $away = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );
    $item = new_item( { exclude_from_local_holds_priority => 0 } );
    my $local_patron = sub {
        my $borrower = $new_patron->();
        $borrower->category->exclude_from_local_holds_priority(0)->store;
        return $borrower;
    };
    $request = $place->( $item, $local_patron->(), $away->branchcode );
    $place->( $item, $local_patron->() );
    my ( undef, $captured ) = CheckReserves($item);
    is( $captured->{reserve_id}, $request->reserve_id, 'The requester still captures the item' );
    t::lib::Mocks::mock_preference( 'LocalHoldsPriority', 'None' );

    # The hold slip says what it is
    my $sample = $schema->storage->dbh->selectrow_array(
        q{SELECT content FROM letter WHERE module='circulation' AND code='HOLD_SLIP' LIMIT 1});
    $schema->storage->dbh->do(
        q{UPDATE letter SET content = '[% IF hold.is_stack_request %]STACK REQUEST[% ELSE %]ITEM ON HOLD[% END %]'
          WHERE module='circulation' AND code='HOLD_SLIP'}
    );
    my $slip = C4::Reserves::ReserveSlip( { branchcode => $library->branchcode, reserve_id => $request->reserve_id } );
    like( $slip->{content}, qr/STACK REQUEST/, 'The slip can tell a stack request' );

    # One rule, asked for many copies at once
    my $first = new_item();
    new_item( { biblionumber => $first->biblionumber, biblioitemnumber => $first->biblioitemnumber } ) for 1 .. 4;
    my $record  = Koha::Biblios->find( $first->biblionumber );
    my $queries = 0;
    $schema->storage->debug(1);
    $schema->storage->debugcb( sub { $queries++ } );
    is( $record->hold_action, 'stack_request', 'Every copy is free' );
    $schema->storage->debug(0);
    $schema->storage->debugcb(undef);
    cmp_ok( $queries, '<=', 3, 'Wording costs a fixed number of queries, whatever the copies' );
    is( $record->items->filter_by_stack_requestable->count, 5, 'The same rule filters a set' );
};

subtest 'A request for a later date does not take the copy today' => sub {
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    t::lib::Mocks::mock_preference( 'AllowHoldDateInFuture',     1 );

    my $item   = new_item();
    my $later  = dt_from_string->add( days => 10 )->ymd;
    my $future = new_hold( $item, { closed_stack_request => 1, reservedate => $later } );

    is( $item->can_be_stack_requested, 1, 'Someone who wants it today can still request it' );
    $future->reservedate( dt_from_string->ymd )->store;
    is( $item->can_be_stack_requested, 0, 'Once the date arrives the copy is taken' );
};

subtest 'A stack request has its own ready notice' => sub {
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    $library->pickup_location(1)->store;
    my $dbh = $schema->storage->dbh;
    $dbh->do(q{DELETE FROM letter WHERE code IN ('HOLD', 'STACK_REQUEST_READY') AND module = 'reserves'});
    my $add =
        q{INSERT INTO letter (module, code, branchcode, name, is_html, title, content, message_transport_type, lang)
        VALUES ('reserves', ?, '', ?, 0, ?, ?, 'print', 'default')};
    $dbh->do( $add, undef, 'HOLD', 'Hold', 'Hold filled', 'plain' );

    my $sent = sub {
        my ($request) = @_;
        my $borrower =
            $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );
        $borrower->set( { email => undef, emailpro => undef, B_email => undef } )->store;
        my $item = new_item();
        my $hold = new_hold( $item, { borrowernumber => $borrower->borrowernumber, closed_stack_request => $request } );
        C4::Reserves::_koha_notify_reserve( $hold->reserve_id );
        return $dbh->selectcol_arrayref(
            q{SELECT letter_code FROM message_queue WHERE borrowernumber = ?}, undef,
            $borrower->borrowernumber
        );
    };

    my $preferences = Test::MockModule->new('C4::Members::Messaging');
    $preferences->mock( GetMessagingPreferences => sub { return { transports => { email => 'HOLD' } } } );

    is_deeply( $sent->(1), ['HOLD'], 'Without the notice, the usual hold notice is sent' );
    $dbh->do( $add, undef, 'STACK_REQUEST_READY', 'Ready', 'Ready', 'ready' );
    is_deeply( $sent->(1), ['STACK_REQUEST_READY'], 'A stack request uses its own notice' );
    is_deeply( $sent->(0), ['HOLD'],                'An ordinary hold does not' );
};

subtest 'Lending copies in the stacks may fill title holds, as a last resort' => sub {
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    t::lib::Mocks::mock_preference( 'StaticHoldsQueueWeight',    '' );
    t::lib::Mocks::mock_preference( 'RandomizeHoldsQueueWeight', 0 );
    t::lib::Mocks::mock_preference( 'HoldsQueueSkipClosed',      0 );
    t::lib::Mocks::mock_preference( 'UseTransportCostMatrix',    0 );
    $library->pickup_location(1)->store;
    my $borrower =
        $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $library->branchcode } } );

    my $copy = sub {
        my ( $first, $values ) = @_;
        return new_item(
            { biblionumber => $first->biblionumber, biblioitemnumber => $first->biblioitemnumber, %$values } );
    };
    my $title_hold = sub {
        my ($item) = @_;
        return new_hold( $item, { itemnumber => undef, item_level_hold => 0 } );
    };
    my $queued = sub {
        my ($biblionumber) = @_;
        C4::HoldsQueue::CreateQueue( { unallocated => 0 } );
        return [ map { $_->get_column('itemnumber') }
                $schema->resultset('TmpHoldsqueue')->search( { biblionumber => $biblionumber } ) ];
    };
    my $pullable = sub {
        my ($hold) = @_;
        return [ sort { $a <=> $b }
                Koha::Holds->search( { 'me.reserve_id' => $hold->reserve_id } )
                ->get_items_that_can_fill->get_column('itemnumber') ];
    };
    my $title_status = sub {
        my ($item) = @_;
        Koha::Cache::Memory::Lite->get_instance->flush;
        return C4::Reserves::CanBookBeReserved(
            $borrower->borrowernumber, $item->biblionumber, $library->branchcode,
            { title_level => 1 }
        )->{status};
    };

    t::lib::Mocks::mock_preference( 'ClosedStackCopiesFillTitleHolds', 0 );
    my $alone   = new_item();
    my $hold    = $title_hold->($alone);
    my ($found) = CheckReserves($alone);
    ok( !$found, 'Preference off: check-in does not offer the stack copy' );
    is_deeply( $queued->( $alone->biblionumber ), [], 'nor does the holds queue' );
    isnt( $title_status->($alone), 'OK', 'and no title hold can be placed' );

    t::lib::Mocks::mock_preference( 'ClosedStackCopiesFillTitleHolds', 1 );
    ($found) = CheckReserves($alone);
    is( $found, 'Reserved', 'Check-in offers a lending stack copy to a title hold' );
    is_deeply( $queued->( $alone->biblionumber ), [ $alone->itemnumber ], 'The queue uses it when there is no other' );
    is_deeply( $pullable->($hold),                [ $alone->itemnumber ], 'and it is on the holds to pull' );
    is( $title_status->($alone), 'OK', 'A title hold can be placed' );

    my $stack = new_item();
    my $open  = $copy->( $stack, { is_closed_stack => 0 } );
    $hold = $title_hold->($stack);
    is_deeply( $queued->( $stack->biblionumber ), [ $open->itemnumber ], 'An open copy is used first' );
    is_deeply( $pullable->($hold),                [ $open->itemnumber ], 'and is the only one to pull' );
    ($found) = CheckReserves($stack);
    ok( !$found, 'Check-in of the stack copy leaves the hold for the open copy' );

    my $backup = new_item();
    my $out    = $copy->( $backup, { is_closed_stack => 0, onloan => '2000-01-01' } );
    $title_hold->($backup);
    is_deeply( $queued->( $backup->biblionumber ), [ $backup->itemnumber ], 'Open copy out: the stack copy serves' );

    my $reference = new_item( { notforloan => 1 } );
    $title_hold->($reference);
    ($found) = CheckReserves($reference);
    ok( !$found, 'A not for loan stack copy never fills a title hold' );
    is_deeply( $queued->( $reference->biblionumber ), [], 'and is never queued' );
};

subtest 'A requested not for loan copy is lent to its requester for use on site' => sub {
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
    t::lib::Mocks::mock_preference( 'AllowNotForLoanOverride',   0 );
    t::lib::Mocks::mock_preference( 'checkprevcheckout',         'hardno' );
    my $interface = C4::Context->interface;
    C4::Context->interface('intranet');

    my $requester = $builder->build_object(
        { class => 'Koha::Patrons', value => { branchcode => $library->branchcode, dateexpiry => '2099-01-01' } } );
    my $other = $builder->build_object(
        { class => 'Koha::Patrons', value => { branchcode => $library->branchcode, dateexpiry => '2099-01-01' } } );
    my $copy = sub {
        my ($values) = @_;
        my $biblio = $builder->build_sample_biblio;      # Check-out reads the record itself
        return new_item(
            {
                biblionumber     => $biblio->biblionumber,
                biblioitemnumber => $biblio->biblioitem->biblioitemnumber,
                %{ $values // {} },
            }
        );
    };
    my $request = sub {
        my ($item) = @_;
        return new_hold(
            $item,
            { borrowernumber => $requester->borrowernumber, closed_stack_request => 1, found => 'P' }
        );
    };
    my $refused = sub {
        my ( $patron, $item ) = @_;
        my ($impossible) = C4::Circulation::CanBookBeIssued( $patron, $item->barcode );
        return $impossible->{NOT_FOR_LOAN} ? 1 : 0;
    };

    my $reference = $copy->( { notforloan => 1 } );
    $request->($reference);
    ok( !$refused->( $requester, $reference ), 'The requester may take it' );
    ok( $refused->( $other,      $reference ), 'Nobody else may' );

    C4::Context->interface('opac');
    ok( $refused->( $requester, $reference ), 'Not from self check-out' );
    C4::Context->interface('intranet');

    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 0 );
    ok( $refused->( $requester, $reference ), 'Not with closed stack requests disabled' );
    t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );

    my $issue = AddIssue( $requester, $reference->barcode );
    is( $issue->onsite_checkout, 1, 'It is an on-site checkout' );
    is(
        dt_from_string( $issue->date_due )->strftime('%F %H:%M'),
        dt_from_string()->strftime('%F') . ' 23:59', 'due back the same day'
    );

    my $type    = $builder->build_object( { class => 'Koha::ItemTypes', value => { notforloan => 1 } } );
    my $by_type = $copy->( { itype => $type->itemtype } );
    $request->($by_type);
    ok( !$refused->( $requester, $by_type ), 'The same for a not for loan item type' );
    is( AddIssue( $requester, $by_type->barcode )->onsite_checkout, 1, 'and also on site' );

    my $lending = $copy->();
    $request->($lending);
    is( AddIssue( $requester, $lending->barcode )->onsite_checkout, 0, 'A lending copy is checked out normally' );

    C4::Context->interface($interface);
};

$schema->storage->txn_rollback;
had_no_warnings;
done_testing;
