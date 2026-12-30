#!/usr/bin/perl

# Copyright 2026 Koha Development team
# This file is part of Koha.
# Koha is free software; you can redistribute it and/or modify it under the
# terms of the GNU General Public License as published by the Free Software
# Foundation; either version 3 of the License, or (at your option) any later
# version. See <https://www.gnu.org/licenses/>.

use Modern::Perl;
use Test::More;
use Test::NoWarnings 'had_no_warnings';
use Test::MockModule;
use Test::MockObject;
use FindBin qw( $Bin );
use CGI;

use C4::Auth;
use C4::Output;
use Koha::Database;
use Koha::Holds;
use t::lib::Mocks;
use t::lib::TestBuilder;

# All fixtures and state changes use the same disposable transaction.
my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;
$schema->storage->txn_begin;

my $indexer = Test::MockModule->new('Koha::SearchEngine::Indexer');
$indexer->mock( index_records => sub { return; } );
t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', 1 );
t::lib::Mocks::mock_preference( 'IndependentBranches',       1 );
t::lib::Mocks::mock_preference( 'AllowHoldsOnDamagedItems',  0 );
t::lib::Mocks::mock_preference( 'RealTimeHoldsQueue',        0 );
t::lib::Mocks::mock_preference( 'HoldsLog',                  0 );

my $home  = $builder->build_object( { class => 'Koha::Libraries' } );
my $other = $builder->build_object( { class => 'Koha::Libraries' } );
my $actor = $builder->build_object( { class => 'Koha::Patrons',   value => { branchcode => $home->id, flags => 0 } } );
my $itype = $builder->build_object( { class => 'Koha::ItemTypes', value => { notforloan => 0 } } );
t::lib::Mocks::mock_userenv( { patron => $actor, branchcode => $home->id } );
ok( C4::Context->only_my_library, 'The non-superlibrarian has an active library restriction' );

my $auth     = Test::MockModule->new('C4::Auth');
my $output   = Test::MockModule->new('C4::Output');
my $letters  = Test::MockModule->new('C4::Letters');
my $cgi_mock = Test::MockModule->new('CGI');
my $i18n     = Test::MockModule->new('Koha::I18N');
$i18n->mock( '__' => sub { return $_[0]; } );
my ( $response, $letter_calls );
my $template = Test::MockObject->new;
my %params;
$template->mock( param  => sub { shift; my %new = @_; @params{ keys %new } = values %new; return; } );
$template->mock( output => sub { return 'Rendered CSR response'; } );
$auth->mock( get_template_and_user => sub { return ( $template, $actor->id, undef ); } );
$output->mock( output_error                  => sub { $response = $_[1]; die "CSR response boundary\n"; } );
$output->mock( output_html_with_http_headers => sub { $response = 200;   die "CSR response boundary\n"; } );
my $notice_exists = 1;
$letters->mock(
    GetPreparedLetter => sub {
        $letter_calls++;
        return $notice_exists ? { content => 'Closed stack retrieval slip', is_html => 0 } : undef;
    }
);

sub make_hold {
    my ( $values, $item_values ) = @_;
    my $bib  = $builder->build_object( { class => 'Koha::Biblioitems', value => { itemtype => $itype->id } } );
    my $item = $builder->build_object(
        {
            class => 'Koha::Items',
            value => {
                biblionumber    => $bib->biblionumber, biblioitemnumber => $bib->biblioitemnumber,
                homebranch      => $home->id,          holdingbranch    => $home->id, itype     => $itype->id,
                is_closed_stack => 1,                  itemlost         => 0,         withdrawn => 0, damaged => 0,
                notforloan      => 0,                  onloan           => undef,     more_subfields_xml => undef,
                %{ $item_values // {} },
            },
        }
    );
    return $builder->build_object(
        {
            class => 'Koha::Holds',
            value => {
                biblionumber   => $item->biblionumber, itemnumber => $item->id,
                borrowernumber => $actor->id,          branchcode => $home->id,
                priority       => 1,     found                => undef, suspend => 0,
                suspend_until  => undef, reservedate          => '2026-01-01',
                expirationdate => undef, waitingdate          => undef, cancellationdate => undef,
                itemtype       => undef, item_group_id        => undef, item_level_hold  => 1,
                hold_group_id  => undef, closed_stack_request => 1,
                %{ $values // {} },
            },
        }
    );
}

sub request {
    my ( $op, $hold ) = @_;
    my $cgi = CGI->new( { op => $op, reserve_id => $hold ? $hold->id : 0 } );
    $cgi_mock->mock( new => sub { return $cgi; } );
    ( $response, $letter_calls ) = ( undef, 0 );
    %params = ();
    do "$Bin/../../circ/closed-stack-requests.pl";
    $cgi_mock->unmock('new');
    return $response;
}

subtest 'Printing the slip starts the retrieval' => sub {
    my $hold = make_hold();
    is( request( 'cud-print_slip', $hold ),    200, 'Slip is produced' );
    is( Koha::Holds->find( $hold->id )->found, 'P', 'Request is in processing' );
    is( request( 'cud-print_slip', $hold ),    200, 'It can be printed again' );
    is( Koha::Holds->find( $hold->id )->found, 'P', 'and stays in processing' );

    my $elsewhere = make_hold( { branchcode => $other->id } );
    is( request( 'cud-print_slip', $elsewhere ), 200, 'Held here for pickup elsewhere: ours to fetch' );

    $notice_exists = 0;
    my $unprinted = make_hold();
    request( 'cud-print_slip', $unprinted );
    is( Koha::Holds->find( $unprinted->id )->found, undef, 'No notice: nothing is marked' );
    is_deeply( [ map { $_->{code} } @{ $params{messages} // [] } ], ['no_notice'], 'and staff are told why' );
    $notice_exists = 1;
};

for my $op ( 'cud-print_slip', 'cud-cancel_reserve' ) {
    subtest "$op only acts on stack requests for this library's items" => sub {
        my %refused = (
            'ordinary hold'        => make_hold( { closed_stack_request => 0 } ),
            'another library item' => make_hold( {}, { holdingbranch => $other->id, homebranch => $other->id } ),
            'waiting request'      => make_hold( { found => 'W', waitingdate => '2026-01-02' } ),
            'missing hold'         => undef,
        );
        for my $name ( sort keys %refused ) {
            is( request( $op, $refused{$name} ), 404, "$name is refused" );
            is( $letter_calls,                   0,   "$name prepares no slip" );
        }
    };
}

subtest 'A request can be cancelled from the list' => sub {
    my $hold = make_hold();
    is( request( 'cud-cancel_reserve', $hold ), 200, 'Cancellation succeeds' );
    ok( !Koha::Holds->find( $hold->id ), 'The hold is gone' );
};

$schema->storage->txn_rollback;
had_no_warnings;
done_testing;
