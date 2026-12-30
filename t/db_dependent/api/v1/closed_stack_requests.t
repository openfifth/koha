#!/usr/bin/env perl

# This file is part of Koha.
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
use Test::Mojo;
use Mojo::JSON qw( encode_json );
use Mojo::URL;

use Koha::Database;
use t::lib::Mocks;
use t::lib::TestBuilder;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

$schema->storage->txn_begin;

my $indexer = Test::MockModule->new('Koha::SearchEngine::Indexer');
$indexer->mock( index_records => sub { return; } );
t::lib::Mocks::mock_preference( 'RESTBasicAuth',            1 );
t::lib::Mocks::mock_preference( 'IndependentBranches',      0 );
t::lib::Mocks::mock_preference( 'AllowHoldsOnDamagedItems', 0 );

my $staff    = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 64 } } );
my $password = 'thePassword123';
$staff->set_password( { password => $password, skip_validation => 1 } );
my $userid = $staff->userid;
my $t      = Test::Mojo->new('Koha::REST::V1');

my $biblio = $builder->build_sample_biblio;
my @holds;
for my $closed_stack ( 1, 0 ) {
    my $item = $builder->build_sample_item(
        {
            biblionumber    => $biblio->id,
            library         => $staff->branchcode,
            is_closed_stack => $closed_stack,
            itemlost        => 0, withdrawn => 0, damaged => 0, notforloan => 0, onloan => undef,
        }
    );
    push @holds, $builder->build_object(
        {
            class => 'Koha::Holds',
            value => {
                biblionumber    => $biblio->id,        itemnumber    => $item->id,
                borrowernumber  => $staff->id,         branchcode    => $staff->branchcode,
                priority        => scalar(@holds) + 1, suspend       => 0, found => undef,
                item_level_hold => 1,                  hold_group_id => undef,
            },
        }
    );
}
my $old_hold = $builder->build_object(
    {
        class => 'Koha::Old::Holds',
        value => {
            biblionumber   => $biblio->id, itemnumber => $holds[0]->itemnumber,
            borrowernumber => $staff->id,  branchcode => $staff->branchcode,
        },
    }
);

my $url = Mojo::URL->new("//$userid:$password\@/api/v1/holds");

subtest 'A stack request says so wherever the hold is reported' => sub {
    t::lib::Mocks::mock_preference( 'RESTBasicAuth', 1 );
    t::lib::Mocks::mock_preference( 'HoldsAutoFill', 0 );
    my $t     = Test::Mojo->new('Koha::REST::V1');
    my $lib   = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );
    my $staff = $builder->build_object( { class => 'Koha::Patrons',   value => { flags           => 1 } } );
    $staff->set_password( { password => 'thePassword123', skip_validation => 1 } );
    my $auth   = '//' . $staff->userid . ':thePassword123@';
    my $patron = $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $lib->id } } );

    for my $case ( [ 1, 1, 'request' ], [ 1, 0, 'plain hold' ], [ 0, 1, 'request, preference off' ] ) {
        my ( $enabled, $request, $name ) = @$case;
        t::lib::Mocks::mock_preference( 'EnableClosedStackRequests', $enabled );
        my $item = $builder->build_sample_item( { library => $lib->id } );
        my $hold = $builder->build_object(
            {
                class => 'Koha::Holds',
                value => {
                    biblionumber  => $item->biblionumber, itemnumber  => $item->id,    borrowernumber  => $patron->id,
                    branchcode    => $lib->id,            found       => undef,        priority        => 1,
                    suspend       => 0,                   reservedate => '2000-01-01', item_level_hold => 1,
                    suspend_until => undef,               itemtype    => undef,        item_group_id   => undef,
                    hold_group_id => undef,               closed_stack_request => $request,
                }
            }
        );
        my $expected = $enabled && $request ? 1 : 0;

        $t->get_ok( "$auth/api/v1/holds?q="
                . Mojo::URL->new->query( q => encode_json( { 'me.hold_id' => $hold->id } ) )->query->param('q') )
            ->status_is(200);
        is( $t->tx->res->json->[0]{closed_stack_request} ? 1 : 0, $expected, "Hold object, $name" );
    }
};

$schema->storage->txn_rollback;
had_no_warnings;
done_testing;
