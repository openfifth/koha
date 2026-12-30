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

use Test::More tests => 12;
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

subtest 'irregularities() and permanent_irregularities() handle NULL and empty values' => sub {
    plan tests => 6;

    my $sub_data = $builder->build(
        {
            source => 'Subscription',
            value  => {
                irregularity           => undef,
                permanent_irregularity => undef,
            }
        }
    );
    my $sub = Koha::Subscriptions->find( $sub_data->{subscriptionid} );

    my @irreg = $sub->irregularities;
    is_deeply( \@irreg, [], 'irregularities() returns empty list when column is NULL' );

    my @perm = $sub->permanent_irregularities;
    is_deeply( \@perm, [], 'permanent_irregularities() returns empty list when column is NULL' );

    $sub->irregularity('');
    @irreg = $sub->irregularities;
    is_deeply( \@irreg, [], 'irregularities() returns empty list when column is empty string' );

    $sub->permanent_irregularity('');
    @perm = $sub->permanent_irregularities;
    is_deeply( \@perm, [], 'permanent_irregularities() returns empty list when column is empty string' );

    $sub->irregularity('3;4;7');
    @irreg = $sub->irregularities;
    is_deeply( \@irreg, [ '3', '4', '7' ], 'irregularities() returns correct values' );

    $sub->permanent_irregularity('1;5');
    @perm = $sub->permanent_irregularities;
    is_deeply( \@perm, [ '1', '5' ], 'permanent_irregularities() returns correct values' );
};

subtest 'guess_irregularities() returns empty list when enddate is not set' => sub {
    plan tests => 1;

    my $sub_data = $builder->build(
        {
            source => 'Subscription',
            value  => {
                enddate                => undef,
                permanent_irregularity => '3;4',
            }
        }
    );
    my $sub = Koha::Subscriptions->find( $sub_data->{subscriptionid} );

    my @irreg = $sub->guess_irregularities;
    is_deeply( \@irreg, [], 'guess_irregularities() returns empty list when enddate is NULL' );
};

subtest 'guess_irregularities() - daily subscription' => sub {

    # Daily subscription: 2018-05-07 (Mon) to 2018-05-13 (Sun), 7 issues.
    # permanent_irregularity = '3;4' means skip DOW 3 (Wed) and DOW 4 (Thu).
    # After renewal from 2018-05-13 for 7 more issues (enddate becomes 2018-05-20),
    # the next expected serial is on 2018-05-14 (Mon, issue 8).
    # The loop identifies issue 10 (Wed 2018-05-16) and issue 11 (Thu 2018-05-17).

    plan tests => 1;

    my $biblio = $builder->build( { source => 'Biblio' } );

    my $frequency = $builder->build(
        {
            source => 'SubscriptionFrequency',
            value  => { unit => 'day', unitsperissue => 1, issuesperunit => 1 }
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

    for my $serial (
        [ 'No.1', 1, 2, '2018-05-07' ],
        [ 'No.2', 2, 2, '2018-05-08' ],
        [ 'No.3', 3, 2, '2018-05-11' ],
        [ 'No.4', 4, 2, '2018-05-12' ],
        [ 'No.5', 5, 2, '2018-05-13' ],
        [ 'No.6', 6, 1, '2018-05-14' ],    # expected
        )
    {
        my ( $seq, $x, $status, $date ) = @$serial;
        $builder->build(
            {
                source => 'Serial',
                value  => {
                    biblionumber   => $biblio->{biblionumber},
                    subscriptionid => $subscription->{subscriptionid},
                    serialseq      => $seq,
                    serialseq_x    => $x,
                    status         => $status,
                    planneddate    => $date,
                    publisheddate  => $date,
                }
            }
        );
    }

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
    is( $irregularities, '10;11', 'Daily: irregularities correctly recomputed after renewal (Wed=10, Thu=11)' );
};

subtest 'guess_irregularities() - weekly subscription' => sub {

    # Weekly subscription: 2018-01-01 (week 1) to 2018-01-29 (week 5), 4 issues.
    # permanent_irregularity = '5;6' means skip week 5 and week 6 of the year.
    # After renewal from 2018-01-29 for 4 more issues (enddate becomes 2018-02-26),
    # the next expected serial is 2018-01-22 (week 4, issue 4).
    # The loop identifies issue 5 (2018-01-29, week 5) and issue 6 (2018-02-05, week 6).

    plan tests => 1;

    my $biblio = $builder->build( { source => 'Biblio' } );

    my $frequency = $builder->build(
        {
            source => 'SubscriptionFrequency',
            value  => { unit => 'week', unitsperissue => 1, issuesperunit => 1 }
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
                startdate              => '2018-01-01',
                weeklength             => 0,
                monthlength            => 0,
                numberlength           => 4,
                periodicity            => $frequency->{id},
                countissuesperunit     => 1,
                status                 => 1,
                lastvalue1             => 3,
                lastvalue2             => 0,
                innerloop1             => 0,
                innerloop2             => 0,
                innerloop3             => 0,
                lastvalue3             => 0,
                firstacquidate         => '2018-01-01',
                irregularity           => '',
                permanent_irregularity => '5;6',
                numberpattern          => $number_pattern->{id},
                enddate                => '2018-01-29',
                closed                 => 0
            }
        }
    );

    for my $serial (
        [ 'No.1', 1, 2, '2018-01-01' ],
        [ 'No.2', 2, 2, '2018-01-08' ],
        [ 'No.3', 3, 2, '2018-01-15' ],
        [ 'No.4', 4, 1, '2018-01-22' ],    # expected
        )
    {
        my ( $seq, $x, $status, $date ) = @$serial;
        $builder->build(
            {
                source => 'Serial',
                value  => {
                    biblionumber   => $biblio->{biblionumber},
                    subscriptionid => $subscription->{subscriptionid},
                    serialseq      => $seq,
                    serialseq_x    => $x,
                    status         => $status,
                    planneddate    => $date,
                    publisheddate  => $date,
                }
            }
        );
    }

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
    is(
        $irregularities, '5;6',
        'Weekly: irregularities correctly recomputed after renewal (week 5 = issue 5, week 6 = issue 6)'
    );
};

subtest 'guess_irregularities() - monthly subscription' => sub {

    # Monthly subscription: 2018-01-01 to 2018-07-01, 6 issues.
    # permanent_irregularity = '9;10' means skip month 9 (Sep) and month 10 (Oct).
    # After renewal from 2018-07-01 for 6 more issues (enddate becomes 2019-01-01),
    # the next expected serial is 2018-06-01 (month 6, issue 6).
    # The loop identifies issue 9 (2018-09-01, Sep) and issue 10 (2018-10-01, Oct).

    plan tests => 1;

    my $biblio = $builder->build( { source => 'Biblio' } );

    my $frequency = $builder->build(
        {
            source => 'SubscriptionFrequency',
            value  => { unit => 'month', unitsperissue => 1, issuesperunit => 1 }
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
                startdate              => '2018-01-01',
                weeklength             => 0,
                monthlength            => 0,
                numberlength           => 6,
                periodicity            => $frequency->{id},
                countissuesperunit     => 1,
                status                 => 1,
                lastvalue1             => 5,
                lastvalue2             => 0,
                innerloop1             => 0,
                innerloop2             => 0,
                innerloop3             => 0,
                lastvalue3             => 0,
                firstacquidate         => '2018-01-01',
                irregularity           => '',
                permanent_irregularity => '9;10',
                numberpattern          => $number_pattern->{id},
                enddate                => '2018-07-01',
                closed                 => 0
            }
        }
    );

    for my $serial (
        [ 'No.1', 1, 2, '2018-01-01' ],
        [ 'No.2', 2, 2, '2018-02-01' ],
        [ 'No.3', 3, 2, '2018-03-01' ],
        [ 'No.4', 4, 2, '2018-04-01' ],
        [ 'No.5', 5, 2, '2018-05-01' ],
        [ 'No.6', 6, 1, '2018-06-01' ],    # expected
        )
    {
        my ( $seq, $x, $status, $date ) = @$serial;
        $builder->build(
            {
                source => 'Serial',
                value  => {
                    biblionumber   => $biblio->{biblionumber},
                    subscriptionid => $subscription->{subscriptionid},
                    serialseq      => $seq,
                    serialseq_x    => $x,
                    status         => $status,
                    planneddate    => $date,
                    publisheddate  => $date,
                }
            }
        );
    }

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
    is(
        $irregularities, '9;10',
        'Monthly: irregularities correctly recomputed after renewal (Sep=issue 9, Oct=issue 10)'
    );
};

# A monthly subscription from January 2017 with July (7) and August (8) never
# published, where the first $received issues have arrived.
sub build_monthly_subscription {
    my (%params) = @_;

    my $frequency = $builder->build_object(
        {
            class => 'Koha::Subscription::Frequencies',
            value => { unit => 'month', unitsperissue => 1, issuesperunit => 1 }
        }
    );
    my $subscription = $builder->build_object(
        {
            class => 'Koha::Subscriptions',
            value => {
                periodicity            => $frequency->id,
                firstacquidate         => '2017-01-01',
                startdate              => '2018-01-01',
                enddate                => '2018-12-01',
                numberlength           => 12,
                weeklength             => 0,
                monthlength            => 0,
                countissuesperunit     => 1,
                irregularity           => $params{irregularity},
                permanent_irregularity => $params{permanent_irregularity},
            }
        }
    );
    $builder->build(
        {
            source => 'Serial',
            value  => {
                subscriptionid => $subscription->id,
                status         => 1,
                planneddate    => $params{next_expected},
                publisheddate  => $params{next_expected},
            }
        }
    );

    return $subscription;
}

subtest 'guess_irregularities() with gaps still ahead in the current period' => sub {

    plan tests => 1;

    my $subscription = build_monthly_subscription(
        irregularity           => '7;8',
        permanent_irregularity => '7;8',
        next_expected          => '2017-04-01',
    );

    is_deeply(
        [ $subscription->guess_irregularities ], [ 7, 8, 19, 20 ],
        'July and August of both years are marked, whatever is already stored'
    );
};

subtest 'guess_renewal_enddate() tests' => sub {

    plan tests => 4;

    my $subscription = build_monthly_subscription(
        irregularity           => '',
        permanent_irregularity => '',
        next_expected          => '2017-04-01',
    );

    is( $subscription->guess_renewal_enddate,       '2019-12-01', 'Renewal runs from the current end date' );
    is( $subscription->startdate,                   '2018-01-01', 'The object is not changed' );
    is( $subscription->get_from_storage->startdate, '2018-01-01', 'Nothing is written' );

    $subscription->enddate(undef);
    is( $subscription->guess_renewal_enddate, undef, 'No end date, nothing to guess from' );
};

subtest 'renewal_irregularities() tests' => sub {

    plan tests => 3;

    my $subscription = build_monthly_subscription(
        irregularity           => '5;7;8',
        permanent_irregularity => '7;8',
        next_expected          => '2017-04-01',
    );

    is_deeply(
        [ $subscription->renewal_irregularities ], [ 5, 7, 8, 19, 20 ],
        'One-off irregularities are kept and permanent ones added'
    );

    is_deeply(
        [ $subscription->renewal_irregularities( { previewed => [ 4 .. 14 ], ticked => [ 7, 8, 9 ] } ) ],
        [ 7, 8, 9, 19, 20 ],
        'Ticks in the previewed issues replace what was stored for those issues'
    );

    $subscription->permanent_irregularity('');
    is_deeply(
        [
            $subscription->renewal_irregularities(
                { previewed => [ 4 .. 14 ], ticked => [5], old_permanent => [ 7, 8 ] }
            )
        ],
        [5],
        'Unticking a permanent irregularity removes the issues it had marked'
    );
};

subtest 'merge_permanent_irregularities() tests' => sub {

    plan tests => 3;

    my $subscription = build_monthly_subscription(
        irregularity           => '',
        permanent_irregularity => '1;30',
        next_expected          => '2017-04-01',
    );

    is_deeply(
        [ $subscription->merge_permanent_irregularities( { offered => [ 27 .. 36 ], ticked => [30] } ) ],
        [ 1, 30 ],
        'A stored value which was not offered is kept'
    );
    is_deeply(
        [ $subscription->merge_permanent_irregularities( { offered => [ 27 .. 36 ], ticked => [35] } ) ],
        [ 1, 35 ],
        'The offered values are replaced by the ticked ones'
    );
    is_deeply(
        [ $subscription->merge_permanent_irregularities( {} ) ],
        [ 1, 30 ],
        'Nothing offered, nothing changes'
    );
};

subtest 'irregularities_from_form() tests' => sub {

    plan tests => 4;

    # July and August of 2017 (7, 8) and of 2018 (19, 20); the form lists 2017
    my $subscription = build_monthly_subscription(
        irregularity           => '7;8;19;20',
        permanent_irregularity => '7;8',
        next_expected          => '2017-04-01',
    );
    my %form = (
        periodicity       => $subscription->periodicity,
        firstacquidate    => '2017-01-01',
        enddate           => '2018-12-01',
        preview           => 1,
        previewed         => [ 4 .. 12 ],
        ticked            => [ 7, 8 ],
        offered_permanent => [ 1 .. 12 ],
        ticked_permanent  => [ 7, 8 ],
    );

    is_deeply(
        [ $subscription->irregularities_from_form( {%form} ) ],
        [ '7;8;19;20', '7;8' ],
        'Issues which the form did not list are kept'
    );
    is_deeply(
        [ $subscription->irregularities_from_form( { %form, ticked => [], ticked_permanent => [] } ) ],
        [ '', '' ],
        'Unticking a permanent month also removes the issues which were not listed'
    );
    is_deeply(
        [
            $subscription->irregularities_from_form(
                { %form, preview => 0, previewed => [], ticked => [], offered_permanent => [], ticked_permanent => [] }
            )
        ],
        [ '7;8;19;20', '7;8' ],
        'Saving without the preview keeps what is stored'
    );

    my $weekly = $builder->build_object(
        {
            class => 'Koha::Subscription::Frequencies',
            value => { unit => 'week', unitsperissue => 1, issuesperunit => 1 }
        }
    );
    is_deeply(
        [
            $subscription->irregularities_from_form(
                {
                    %form, periodicity => $weekly->id, previewed => [ 4 .. 12 ], ticked => [5],
                    offered_permanent => [ 14 .. 22 ], ticked_permanent => [],
                }
            )
        ],
        [ '5', '' ],
        'Stored values mean nothing once the frequency changes'
    );
};

$schema->storage->txn_rollback;
