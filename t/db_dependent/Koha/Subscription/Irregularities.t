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

use Test::More tests => 3;
use Test::NoWarnings;
use t::lib::TestBuilder;

use C4::Serials;

use Koha::Database;
use Koha::Subscriptions;

BEGIN {
    use_ok('Koha::Subscriptions');
}

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

$schema->storage->txn_begin;

my $biblio = $builder->build(
    {
        source => 'Biblio',
    }
);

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

my $number_pattern = $builder->build(
    {
        source => 'SubscriptionNumberpattern',
        value  => {
            numberingmethod => 'No.{X}',
            add1            => 1,
            every1          => 1,
            whenmorethan1   => 99999,
            setto1          => 1
        }
    }
);

my $subscription = $builder->build(
    {
        source => 'Subscription',
        value  => {
            biblionumber           => $biblio->{biblionumber},
            startdate              => '2018-05-07',
            weeklength             => 0,
            monthlength            => 0,
            numberlength           => 7,
            periodicity            => $frequency->{id},
            countissuesperunit     => 1,
            status                 => 1,
            lastvalue1             => 5,
            lastvalue2             => 0,
            innerloop1             => 0,
            innerloop2             => 0,
            innerloop3             => 0,
            lastvalue3             => 0,
            firstacquidate         => '2018-05-07',
            irregularity           => '3;4',
            permanent_irregularity => '3;4',
            numberpattern          => $number_pattern->{id},
            enddate                => '2018-05-13',
            closed                 => 0
        }
    }
);

$builder->build(
    {
        source => 'Serial',
        value  => {
            biblionumber   => $biblio->{biblionumber},
            subscriptionid => $subscription->{subscriptionid},
            serialseq      => 'No.1',
            serialseq_x    => 1,
            status         => 2,
            planneddate    => '2018-05-07',
            publisheddate  => '2018-05-07',
        }
    }
);

$builder->build(
    {
        source => 'Serial',
        value  => {
            biblionumber   => $biblio->{biblionumber},
            subscriptionid => $subscription->{subscriptionid},
            serialseq      => 'No.2',
            serialseq_x    => 2,
            status         => 2,
            planneddate    => '2018-05-08',
            publisheddate  => '2018-05-08',
        }
    }
);

$builder->build(
    {
        source => 'Serial',
        value  => {
            biblionumber   => $biblio->{biblionumber},
            subscriptionid => $subscription->{subscriptionid},
            serialseq      => 'No.3',
            serialseq_x    => 3,
            status         => 2,
            planneddate    => '2018-05-11',
            publisheddate  => '2018-05-11',
        }
    }
);

$builder->build(
    {
        source => 'Serial',
        value  => {
            biblionumber   => $biblio->{biblionumber},
            subscriptionid => $subscription->{subscriptionid},
            serialseq      => 'No.4',
            serialseq_x    => 4,
            status         => 2,
            planneddate    => '2018-05-12',
            publisheddate  => '2018-05-12',
        }
    }
);

$builder->build(
    {
        source => 'Serial',
        value  => {
            biblionumber   => $biblio->{biblionumber},
            subscriptionid => $subscription->{subscriptionid},
            serialseq      => 'No.5',
            serialseq_x    => 5,
            status         => 2,
            planneddate    => '2018-05-13',
            publisheddate  => '2018-05-13',
        }
    }
);

$builder->build(
    {
        source => 'Serial',
        value  => {
            biblionumber   => $biblio->{biblionumber},
            subscriptionid => $subscription->{subscriptionid},
            serialseq      => 'No.6',
            serialseq_x    => 6,
            status         => 1,
            planneddate    => '2018-05-14',
            publisheddate  => '2018-05-14',
        }
    }
);

C4::Serials::ReNewSubscription(
    {
        subscriptionid => $subscription->{subscriptionid},
        user           => undef,
        startdate      => $subscription->{enddate},
        numberlength   => $subscription->{numberlength},
        weeklength     => $subscription->{weeklength},
        monthlength    => $subscription->{monthlength},
    }
);

my $s              = Koha::Subscriptions->find( $subscription->{subscriptionid} );
my $irregularities = join( ';', $s->guess_irregularities );
is( $irregularities, '10;11', 'Irregularities have been updated' );

$schema->storage->txn_rollback;
