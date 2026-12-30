#!/usr/bin/perl

# Copyright 2000-2002 Katipo Communications
#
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

=head1 NAME

subscription-renew.pl

=head1 DESCRIPTION

this script renew an existing subscription.

=head1 Parameters

=over 4

=item op
op use to know the operation to do on this template.
 * renew : to renew the subscription.

Note that if op = modsubscription there are a lot of other parameters.

=item subscriptionid
Id of the subscription this script has to renew

=back

=cut

use Modern::Perl;

use CGI  qw ( -utf8 );
use Carp qw( carp );
use C4::Koha;
use C4::Auth qw( get_template_and_user );
use C4::Context;
use C4::Auth    qw( get_template_and_user );
use C4::Output  qw( output_and_exit output_html_with_http_headers );
use C4::Serials qw( GetSubscription GetSubscriptionLength NewSubscription ReNewSubscription GetSerials GetNextExpected);
use C4::Serials::Frequency;
use C4::Serials::Numberpattern;
use Koha::DateUtils qw( dt_from_string output_pref );
use Koha::Subscriptions;
use Date::Calc qw(Today Day_of_Year Week_of_Year Add_Delta_Days Add_Delta_YM);

my $query = CGI->new;
my $dbh   = C4::Context->dbh;

my $op              = $query->param('op') || 'display';
my @subscriptionids = $query->multi_param('subscriptionid');
my $branchcode      = $query->param('branchcode');
my $sublength       = $query->param('sublength');
my $subtype         = $query->param('subtype');
my ( $numberlength, $weeklength, $monthlength );

my ( $template, $loggedinuser, $cookie ) = get_template_and_user(
    {
        template_name => "serials/subscription-renew.tt",
        query         => $query,
        type          => "intranet",
        flagsrequired => { serials => 'renew_subscription' },
    }
);
if ( $op eq "cud-renew" ) {

    # Do not use this script with op=renew and @subscriptionids > 1!
    my $subscriptionid = $subscriptionids[0];

    # Make sure the subscription exists
    my $subscription = GetSubscription($subscriptionid);
    output_and_exit( $query, $cookie, $template, 'unknown_subscription' ) unless $subscription;

    if ( $subscription->{cannotedit} ) {
        carp "Attempt to renew subscription $subscriptionid by " . C4::Context->userenv->{'id'} . " not allowed";
        print $query->redirect("/cgi-bin/koha/serials/subscription-detail.pl?subscriptionid=$subscriptionid");
    }

    my $startdate = output_pref( { str => scalar $query->param('startdate'), dateonly => 1, dateformat => 'iso' } );
    ( $numberlength, $weeklength, $monthlength ) = GetSubscriptionLength( $subtype, $sublength );
    ReNewSubscription(
        {
            subscriptionid => $subscriptionid,
            user           => $loggedinuser,
            startdate      => $startdate,
            numberlength   => $numberlength,
            weeklength     => $weeklength,
            monthlength    => $monthlength,
            note           => scalar $query->param('note'),
            branchcode     => $branchcode
        }
    );

    my $subscription_o = Koha::Subscriptions->find($subscriptionid);

    # Without the preview, keep what is stored rather than reading it as unticked
    my %preview;
    if ( $query->param('irregularity_preview') ) {
        %preview = (
            old_permanent => [ $subscription_o->permanent_irregularities ],
            previewed     => [ $query->multi_param('previewed_issue') ],
            ticked        => [ $query->multi_param('irregularity') ],
        );
        my @permanent = $subscription_o->merge_permanent_irregularities(
            {
                offered => [ $query->multi_param('offered_permanent') ],
                ticked  => [ $query->multi_param('permanent_irregularity') ],
            }
        );
        $subscription_o->permanent_irregularity( join( ';', @permanent ) );
    }
    $subscription_o->irregularity( join( ';', $subscription_o->renewal_irregularities( \%preview ) ) );
    $subscription_o->store;
} elsif ( $op eq 'cud-multi_renew' ) {
    for my $subscriptionid (@subscriptionids) {
        my $subscription = GetSubscription($subscriptionid);
        next unless $subscription;
        next if $subscription->{cannotedit};
        ReNewSubscription(
            {
                subscriptionid => $subscriptionid,
                user           => $loggedinuser,
                startdate      => $subscription->{enddate},
                numberlength   => $subscription->{numberlength},
                weeklength     => $subscription->{weeklength},
                monthlength    => $subscription->{monthlength},
            }
        );

        $subscription = Koha::Subscriptions->find($subscriptionid);
        $subscription->irregularity( join( ';', $subscription->renewal_irregularities ) );
        $subscription->store;
    }
} elsif ( $op eq 'multi_renew' ) {
    my @subscriptions;
    for my $subscriptionid (@subscriptionids) {
        my $subscription = GetSubscription($subscriptionid);
        next unless $subscription;
        next if $subscription->{cannotedit};
        push @subscriptions, $subscription;
    }

    $template->param(
        subscriptions => \@subscriptions,
    );
} else {
    my $subscriptionid = $subscriptionids[0];
    my $subscription   = GetSubscription($subscriptionid);
    output_and_exit( $query, $cookie, $template, 'unknown_subscription' ) unless $subscription;
    if ( $subscription->{'cannotedit'} ) {
        carp "Attempt to renew subscription $subscriptionid by " . C4::Context->userenv->{'id'} . " not allowed";
        print $query->redirect("/cgi-bin/koha/serials/subscription-detail.pl?subscriptionid=$subscriptionid");
    }

    my $newstartdate = output_pref( { str => $subscription->{enddate}, dateonly => 1, dateformat => 'iso' } )
        or output_pref( { dt => dt_from_string, dateonly => 1, dateformat => 'iso' } );
    my ($serials_number) = GetSerials($subscriptionid);
    if ( $serials_number > 1 ) {
        $template->param( more_than_one_serial => 1 );
    }

    my $subscription_o = Koha::Subscriptions->find( $subscription->{subscriptionid} );
    my $lengthtype     = $subscription_o->lengthtype;
    my $nextexpected   = GetNextExpected($subscriptionid);
    my $enddate        = $subscription_o->guess_renewal_enddate;

    my $sub_length;
    foreach my $length_unit (qw(numberlength weeklength monthlength)) {
        if ( $subscription->{$length_unit} ) {
            $sub_length = $subscription->{$length_unit};
            last;
        }
    }

    my $numberpattern = GetSubscriptionNumberpattern( $subscription->{numberpattern} );

    $template->param(
        subscription  => $subscription,
        numberpattern => $numberpattern,
        startdate     => $newstartdate,
        nextacquidate => $nextexpected->{planneddate},
        enddate       => $enddate,
        lengthtype    => $lengthtype,
        sublength     => $sub_length,
    );
}

$template->param(
    op => $op,
);

output_html_with_http_headers $query, $cookie, $template->output;
