#!/usr/bin/perl

use Modern::Perl;

use t::lib::TestBuilder;
use Test::More tests => 7;
use Test::NoWarnings;
use Koha::Database;

use_ok('Koha::Subscription');

my $schema = Koha::Database->new->schema;
$schema->storage->txn_begin;

my $builder = t::lib::TestBuilder->new();

my $subscription = $builder->build(
    {
        source => 'Subscription',
        value  => {
            irregularity           => '2;4;7',
            permanent_irregularity => '1;2'
        },
    }
);

my $subscription_o = Koha::Subscriptions->find( $subscription->{subscriptionid} );
my @irreg          = $subscription_o->irregularities;
is( $irreg[0], 2, 'First element of irregularities is 2' );
is( $irreg[1], 4, 'Second element of irregularities is 4' );
is( $irreg[2], 7, 'Third element of irregularities is 7' );

my @permanent_irreg = $subscription_o->permanent_irregularities;
is( $permanent_irreg[0], 1, 'First element of permanent_irregularities is 1' );
is( $permanent_irreg[1], 2, 'Second element of permanent_irregularities is 2' );

$schema->storage->txn_rollback;
