#!/usr/bin/perl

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
use utf8;

use CGI;
use Encode qw( encode_utf8 );
use JSON   qw( decode_json from_json );

use Test::NoWarnings;
use Test::More tests => 3;
use Test::MockModule;

use t::lib::Mocks;
use t::lib::TestBuilder;

use Koha::AuthorisedValueCategories;
use Koha::AuthorisedValues;
use Koha::Database;
use Koha::FrameworkPlugin;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

my $category = 'INVENTORY_SPACING';

sub add_value {
    my ( $code, $description ) = @_;
    return Koha::AuthorisedValue->new( { category => $category, authorised_value => $code, lib => $description } )
        ->store;
}

sub setup {
    Koha::AuthorisedValueCategory->new( { category_name => $category } )->store
        unless Koha::AuthorisedValueCategories->find($category);
    Koha::AuthorisedValues->search( { category => $category } )->delete;

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );

    return $library;
}

subtest 'builder' => sub {
    plan tests => 5;

    $schema->storage->txn_begin;

    my $library       = setup();
    my $other_library = $builder->build_object( { class => 'Koha::Libraries' } );

    add_value(q{ZZZ});
    add_value(q{x</script><script>alert(1)</script>});
    add_value(q{12" shelf});
    add_value(q{MINE})->library_limits( [ $library->branchcode ] );
    add_value(q{THEIRS})->library_limits( [ $other_library->branchcode ] );

    my $plugin = Koha::FrameworkPlugin->new('stocknumberAV_spacing.pl');
    $plugin->build( { id => 'tag_952_subfield_i_1' } );
    my $javascript = $plugin->javascript;

    unlike( $javascript, qr{</script><script>alert}, 'A code cannot close the script element' );

    my ($json) = $javascript =~ /const codes = (\[.*\]);/;
    is_deeply(
        from_json($json),
        [ q{12" shelf}, q{MINE}, q{x</script><script>alert(1)</script>}, q{ZZZ} ],
        'Codes survive encoding, are sorted, and are limited to the library'
    );

    like( $javascript, qr/registerFrameworkPluginHandler\("stocknumberAV_spacing\.pl", "click"/, 'Button handled' );
    unlike( $javascript, qr/"(?:change|focus|blur)"/, 'No other event handlers registered' );
    unlike( $javascript, qr/replaceChild/,            'The button is not replaced' );

    $schema->storage->txn_rollback;
};

subtest 'launcher' => sub {
    plan tests => 10;

    $schema->storage->txn_begin;

    setup();
    my $other_library = $builder->build_object( { class => 'Koha::Libraries' } );

    add_value( q{ABC},   undef );
    add_value( q{MNO 1}, 500 );
    add_value( q{A&"B},  undef );
    my $text = add_value( q{TEXT}, 'not a number' );
    add_value( 'Réserve', undef );
    add_value( q{THEIRS}, 1 )->library_limits( [ $other_library->branchcode ] );

    my $response;
    my $auth = Test::MockModule->new('C4::Auth');
    $auth->mock( 'get_template_and_user', sub { return ( undef, undef, undef ) } );
    my $output = Test::MockModule->new('C4::Output');
    $output->mock( 'output_with_http_headers', sub { $response = decode_json( $_[2] ) } );

    my $launch = sub {
        my ( $code, $method, $op ) = @_;
        local $ENV{REQUEST_METHOD} = $method // 'POST';
        my $cgi = CGI->new('');
        $cgi->param( 'op',   $op // 'cud-increment' );
        $cgi->param( 'code', encode_utf8($code) );
        Koha::FrameworkPlugin->new('stocknumberAV_spacing.pl')->launch( { cgi => $cgi } );
        return $response;
    };

    is_deeply( $launch->('ABC'),     { value => 'ABC 1' },     'Empty description starts at 1' );
    is_deeply( $launch->('ABC'),     { value => 'ABC 2' },     'Then increments' );
    is_deeply( $launch->('MNO 1'),   { value => 'MNO 1 501' }, 'Description gives the starting number' );
    is_deeply( $launch->('A&"B'),    { value => 'A&"B 1' },    'Special characters are not HTML encoded' );
    is_deeply( $launch->("Réserve"), { value => "Réserve 1" }, 'Non-ASCII codes are UTF-8 encoded' );
    ok( exists $launch->('TEXT')->{error}, 'A description that is not a number is refused' );
    is( $text->discard_changes->lib, 'not a number', 'and left as it was' );
    ok(
        exists $launch->( 'ABC', 'GET' )->{error} && exists $launch->( 'ABC', 'POST', '' )->{error},
        'Only a cud- POST uses up a number'
    );
    ok( exists $launch->('THEIRS')->{error}, 'A code limited to another library is refused' );
    ok( exists $launch->('NOPE')->{error},   'An unknown code is refused' );

    $schema->storage->txn_rollback;
};
