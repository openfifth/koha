#!/usr/bin/perl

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

use Test::More tests => 16;
use Test::NoWarnings;
use t::lib::TestBuilder;

use Koha::Database;
use Koha::Subscriptions;

BEGIN {
    use_ok('Koha::Subscriptions');
}

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

$schema->storage->txn_begin;

my $frequency = $builder->build(
    {
        source => 'SubscriptionFrequency',
        value  => {
            unit          => 'day',
            unitsperissue => 1,
            issuesperunit => 1
        }
    }
);

my $subscription = $builder->build(
    {
        source => 'Subscription',
        value  => {
            startdate    => '2018-01-01',
            weeklength   => 0,
            monthlength  => 0,
            numberlength => 7,
            periodicity  => $frequency->{id},
        }
    }
);

$subscription = Koha::Subscriptions->find( $subscription->{subscriptionid} );
$frequency    = $schema->resultset('SubscriptionFrequency')->find( $frequency->{id} );
is( $subscription->guess_enddate, '2018-01-08' );

$frequency->update(
    {
        unit          => 'day',
        unitsperissue => 2,
        issuesperunit => 1
    }
);
is( $subscription->guess_enddate, '2018-01-15' );

$frequency->update(
    {
        unit          => 'day',
        unitsperissue => 1,
        issuesperunit => 2
    }
);
is( $subscription->guess_enddate, '2018-01-04' );

$frequency->update(
    {
        unit          => 'week',
        unitsperissue => 1,
        issuesperunit => 1
    }
);
is( $subscription->guess_enddate, '2018-02-19' );

$frequency->update(
    {
        unit          => 'week',
        unitsperissue => 2,
        issuesperunit => 1
    }
);
is( $subscription->guess_enddate, '2018-04-09' );

$frequency->update(
    {
        unit          => 'week',
        unitsperissue => 1,
        issuesperunit => 2
    }
);
is( $subscription->guess_enddate, '2018-01-25' );

$frequency->update(
    {
        unit          => 'month',
        unitsperissue => 1,
        issuesperunit => 1
    }
);
is( $subscription->guess_enddate, '2018-08-01' );

$frequency->update(
    {
        unit          => 'month',
        unitsperissue => 2,
        issuesperunit => 1
    }
);
is( $subscription->guess_enddate, '2019-03-01' );

$frequency->update(
    {
        unit          => 'month',
        unitsperissue => 1,
        issuesperunit => 2
    }
);
is( $subscription->guess_enddate, '2018-04-01' );

$frequency->update(
    {
        unit          => 'year',
        unitsperissue => 1,
        issuesperunit => 1
    }
);
is( $subscription->guess_enddate, '2025-01-01' );

$frequency->update(
    {
        unit          => 'year',
        unitsperissue => 2,
        issuesperunit => 1
    }
);
is( $subscription->guess_enddate, '2032-01-01' );

$frequency->update(
    {
        unit          => 'year',
        unitsperissue => 1,
        issuesperunit => 2
    }
);
is( $subscription->guess_enddate, '2021-01-01' );

$subscription->numberlength(0);
$subscription->weeklength(2);
$subscription->store;
is( $subscription->guess_enddate, '2018-01-15' );

$subscription->weeklength(0);
$subscription->monthlength(1);
$subscription->store;
is( $subscription->guess_enddate, '2018-02-01' );

$schema->storage->txn_rollback;
