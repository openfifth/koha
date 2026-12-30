package Koha::Subscription;

# Copyright ByWater Solutions 2015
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

use Modern::Perl;

use C4::Serials::Frequency;

use Koha::Database;
use Koha::Biblios;
use Koha::Acquisition::Booksellers;
use Koha::Biblioitems;
use Koha::Subscriptions;
use Koha::Subscription::Frequencies;
use Koha::Subscription::Numberpatterns;
use Koha::DateUtils qw( dt_from_string );
use Date::Calc      qw( Delta_Days Add_Delta_Days Add_Delta_YM );

use base qw(Koha::Object Koha::Object::Mixin::AdditionalFields);

=head1 NAME

Koha::Subscription - Koha Subscription Object class

=head1 API

=head2 Class Methods

=cut

=head3 biblio

Returns the biblio linked to this subscription as a Koha::Biblio object

=cut

sub biblio {
    my ($self) = @_;

    return Koha::Biblios->find( $self->biblionumber );
}

=head3 vendor

Returns the vendor/supplier linked to this subscription as a Koha::Acquisition::Bookseller object

=cut

sub vendor {
    my ($self) = @_;
    return Koha::Acquisition::Booksellers->find( $self->aqbooksellerid );
}

=head3 subscribers

my $subscribers = $subscription->subscribers;

return a Koha::Patrons object

=cut

sub subscribers {
    my ($self) = @_;
    my $schema = Koha::Database->new->schema;
    my @borrowernumbers =
        $schema->resultset('Alert')
        ->search( { externalid => $self->subscriptionid } )
        ->get_column('borrowernumber')
        ->all;
    return Koha::Patrons->search( { borrowernumber => { -in => \@borrowernumbers } } );
}

=head3 add_subscriber

$subscription->add_subscriber( $patron );

Add a new subscriber (Koha::Patron) to this subscription

=cut

sub add_subscriber {
    my ( $self, $patron ) = @_;
    my $schema = Koha::Database->new->schema;
    my $rs     = $schema->resultset('Alert');
    $rs->create( { externalid => $self->subscriptionid, borrowernumber => $patron->borrowernumber } );
}

=head3 remove_subscriber

$subscription->remove_subscriber( $subscriber );

Remove a subscriber (Koha::Patron) from this subscription

=cut

sub remove_subscriber {
    my ( $self, $patron ) = @_;
    my $schema     = Koha::Database->new->schema;
    my $rs         = $schema->resultset('Alert');
    my $subscriber = $rs->find( { externalid => $self->subscriptionid, borrowernumber => $patron->borrowernumber } );
    $subscriber->delete if $subscriber;
}

=head3 frequency

my $frequency = $subscription->frequency

Return the subscription frequency

=cut

sub frequency {
    my ($self) = @_;
    my $frequency_rs = $self->_result->periodicity;
    return Koha::Subscription::Frequency->_new_from_dbic($frequency_rs);
}

=head3 get_search_info

=cut

sub get_search_info {
    my $self            = shift;
    my $searched_sub_id = shift;
    my $biblio          = Koha::Biblios->find( { 'biblionumber' => $searched_sub_id } );
    return unless $biblio;
    my $biblioitem = Koha::Biblioitems->find( { 'biblionumber' => $searched_sub_id } );

    my $sub_mana_info = {
        'title'         => $biblio->title,
        'issn'          => $biblioitem->issn,
        'ean'           => $biblioitem->ean,
        'publishercode' => $biblioitem->publishercode
    };
    return $sub_mana_info;
}

=head3 get_sharable_info

=cut

sub get_sharable_info {
    my $self               = shift;
    my $shared_sub_id      = shift;
    my $subscription       = Koha::Subscriptions->find($shared_sub_id);
    my $biblio             = Koha::Biblios->find( $subscription->biblionumber );
    my $biblioitem         = Koha::Biblioitems->find( { 'biblionumber' => $subscription->biblionumber } );
    my $sub_frequency      = Koha::Subscription::Frequencies->find( $subscription->periodicity );
    my $sub_numberpatteern = Koha::Subscription::Numberpatterns->find( $subscription->numberpattern );

    my $sub_mana_info = {
        'title'           => $biblio->title,
        'sfdescription'   => $sub_frequency->description,
        'unit'            => $sub_frequency->unit,
        'unitsperissue'   => $sub_frequency->unitsperissue,
        'issuesperunit'   => $sub_frequency->issuesperunit,
        'label'           => $sub_numberpatteern->label,
        'sndescription'   => $sub_numberpatteern->description,
        'numberingmethod' => $sub_numberpatteern->numberingmethod,
        'label1'          => $sub_numberpatteern->label1,
        'add1'            => $sub_numberpatteern->add1,
        'every1'          => $sub_numberpatteern->every1,
        'whenmorethan1'   => $sub_numberpatteern->whenmorethan1,
        'setto1'          => $sub_numberpatteern->setto1,
        'numbering1'      => $sub_numberpatteern->numbering1,
        'label2'          => $sub_numberpatteern->label2,
        'add2'            => $sub_numberpatteern->add2,
        'every2'          => $sub_numberpatteern->every2,
        'whenmorethan2'   => $sub_numberpatteern->whenmorethan2,
        'setto2'          => $sub_numberpatteern->setto2,
        'numbering2'      => $sub_numberpatteern->numbering2,
        'label3'          => $sub_numberpatteern->label3,
        'add3'            => $sub_numberpatteern->add3,
        'every3'          => $sub_numberpatteern->every3,
        'whenmorethan3'   => $sub_numberpatteern->whenmorethan3,
        'setto3'          => $sub_numberpatteern->setto3,
        'numbering3'      => $sub_numberpatteern->numbering3,
        'issn'            => $biblioitem->issn,
        'ean'             => $biblioitem->ean,
        'publishercode'   => $biblioitem->publishercode
    };
    return $sub_mana_info;
}

=head2 irregularities

Returns an array containing irregularities

=cut

sub irregularities {
    my ($self) = @_;

    return () unless $self->irregularity;
    return split( ';', $self->irregularity );
}

=head2 permanent_irregularities

Returns an array containing permanent irregularities

=cut

sub permanent_irregularities {
    my ($self) = @_;

    return () unless $self->permanent_irregularity;
    return split( ';', $self->permanent_irregularity );
}

=head3 lengthtype

Return the length type (issues, weeks, months)

=cut

sub lengthtype {
    my ($self) = @_;

    if ( $self->numberlength ) {
        return 'issues';
    }

    if ( $self->weeklength ) {
        return 'weeks';
    }

    if ( $self->monthlength ) {
        return 'months';
    }
}

=head3 guess_irregularities

    my @irregularities = $subscription->guess_irregularities;
    my @irregularities = $subscription->guess_irregularities( \@permanent_irregularities );

Return the numbers of the issues, from the next expected one until the end of
the subscription, which fall on a permanent irregularity (a day of the week, a
week or a month). The stored permanent irregularities are used unless a list is
passed in.

=cut

sub guess_irregularities {
    my ( $self, $permanent ) = @_;

    require C4::Serials;

    $permanent //= [ $self->permanent_irregularities ];
    my $enddate = $self->enddate;
    return () unless @{$permanent} && $enddate && $self->periodicity;

    my $frequency = $self->frequency->unblessed;
    return () unless $frequency->{unit};

    my %permanent = map { $_ => 1 } @{$permanent};

    # Issue numbers count every slot of the schedule, published or not, so walk
    # it with nothing skipped.
    my $schedule      = { %{ $self->unblessed }, irregularity => '' };
    my $date          = C4::Serials::GetNextExpected( $self->id )->{planneddate};
    my ($issuenumber) = C4::Serials::GetFictiveIssueNumber( $schedule, $date, $frequency );

    my @irregularities;
    while ($date) {
        push @irregularities, $issuenumber
            if $permanent{ C4::Serials::issue_number( dt_from_string($date), $frequency->{unit} ) };
        last if Delta_Days( split( /-/, $date ), split( /-/, $enddate ) ) < 0;

        $date = C4::Serials::GetNextDate( $schedule, $date, $frequency );
        $issuenumber++;
    }

    return @irregularities;
}

=head3 renewal_irregularities

    my @irregularities = $subscription->renewal_irregularities(
        {
            previewed     => \@issue_numbers_shown,
            ticked        => \@issue_numbers_ticked,
            old_permanent => \@permanent_irregularities_before_renewal,
        }
    );

Return the irregularities of a renewed subscription: the stored ones, updated
with what was ticked on the renewal form, plus the permanent ones. All the
parameters are optional. The object is not changed.

=cut

sub renewal_irregularities {
    my ( $self, $params ) = @_;

    my %irregularities = map { $_ => 1 } $self->irregularities;

    if ( $params->{old_permanent} ) {
        delete @irregularities{ $self->guess_irregularities( $params->{old_permanent} ) };
    }
    delete @irregularities{ @{ $params->{previewed} // [] } };

    $irregularities{$_} = 1 for @{ $params->{ticked} // [] }, $self->guess_irregularities;

    my @irregularities = sort { $a <=> $b } grep { /^\d+$/ } keys %irregularities;
    return @irregularities;
}

=head3 merge_permanent_irregularities

    my @permanent_irregularities = $subscription->merge_permanent_irregularities(
        { offered => \@values_on_the_form, ticked => \@values_ticked } );

Return the permanent irregularities after a form has been submitted. A form
lists only some weeks, those of the issues it previews, so stored values which
it did not offer are kept.

=cut

sub merge_permanent_irregularities {
    my ( $self, $params ) = @_;

    my %permanent = map { $_ => 1 } $self->permanent_irregularities;
    delete @permanent{ @{ $params->{offered} // [] } };
    $permanent{$_} = 1 for @{ $params->{ticked} // [] };

    my @permanent = sort { $a <=> $b } grep { /^\d+$/ } keys %permanent;
    return @permanent;
}

=head3 irregularities_from_form

    my ( $irregularity, $permanent_irregularity ) = $subscription->irregularities_from_form(
        {
            periodicity       => $periodicity,
            firstacquidate    => $firstacquidate,
            enddate           => $enddate,
            preview           => $preview_was_submitted,
            previewed         => \@issue_numbers_listed,
            ticked            => \@issue_numbers_ticked,
            offered_permanent => \@values_listed,
            ticked_permanent  => \@values_ticked,
        }
    );

Return the values to store after the subscription has been edited, as
semicolon-separated lists. Ticks on the form replace what was stored for the
issues and values it listed; the others are kept, as long as the schedule is
unchanged. The object is not changed.

=cut

sub irregularities_from_form {
    my ( $self, $params ) = @_;

    my $same_schedule = ( $params->{periodicity} // q{} ) eq ( $self->periodicity // q{} )
        && ( $params->{firstacquidate} // q{} ) eq ( $self->firstacquidate // q{} );

    my %stored =
        map { $_ => ( $same_schedule ? $self->$_ // q{} : q{} ) } qw( irregularity permanent_irregularity );

    return @stored{qw( irregularity permanent_irregularity )} unless $params->{preview};

    my $edited = Koha::Subscription->new(
        {
            %{ $self->unblessed },
            %stored,
            map { $_ => $params->{$_} } qw( periodicity firstacquidate enddate )
        }
    );

    my @old_permanent = $edited->permanent_irregularities;
    $edited->permanent_irregularity(
        join(
            ';',
            $edited->merge_permanent_irregularities(
                { offered => $params->{offered_permanent}, ticked => $params->{ticked_permanent} }
            )
        )
    );

    # The ticks are the truth for the issues which were listed
    my %previewed      = map { $_ => 1 } @{ $params->{previewed} // [] };
    my %irregularities = map { $_ => 1 } @{ $params->{ticked}    // [] };
    my @unlisted = grep { !$previewed{$_} } $edited->renewal_irregularities( { old_permanent => \@old_permanent } );
    $irregularities{$_} = 1 for @unlisted;

    return (
        join( ';', sort { $a <=> $b } grep { /^\d+$/ } keys %irregularities ),
        $edited->permanent_irregularity
    );
}

=head3 guess_renewal_enddate

    my $enddate = $subscription->guess_renewal_enddate;

Return the end date the subscription would have if renewed for the same length
from its current end date, or undef if it has none. The object is not changed.

=cut

sub guess_renewal_enddate {
    my ($self) = @_;

    return unless $self->enddate;

    my $renewed = Koha::Subscription->new(
        {
            startdate => $self->enddate,
            map { $_ => $self->$_ } qw( periodicity numberlength weeklength monthlength )
        }
    );
    return $renewed->guess_enddate;
}

=head2 guess_enddate

my $enddate = $subscription->guess_enddate;

=cut

sub guess_enddate {
    my ($self) = @_;

    my ( $year, $month, $day, $enddate );
    my $startdate    = $self->startdate;
    my $numberlength = $self->numberlength;
    my $weeklength   = $self->weeklength;
    my $monthlength  = $self->monthlength;

    if ( $numberlength != 0 ) {
        my $frequency = GetSubscriptionFrequency( $self->periodicity );
        return unless $frequency && $frequency->{unit};
        if ( $frequency->{'unit'} eq 'day' ) {
            ( $year, $month, $day ) = Add_Delta_Days(
                split( /-/, $startdate ),
                $numberlength * $frequency->{'unitsperissue'} / $frequency->{'issuesperunit'}
            );
        } elsif ( $frequency->{'unit'} eq 'week' ) {
            ( $year, $month, $day ) = Add_Delta_Days(
                split( /-/, $startdate ),
                $numberlength * 7 * $frequency->{'unitsperissue'} / $frequency->{'issuesperunit'}
            );
        } elsif ( $frequency->{'unit'} eq 'month' ) {
            ( $year, $month, $day ) = Add_Delta_YM(
                split( /-/, $startdate ), 0,
                $numberlength * $frequency->{'unitsperissue'} / $frequency->{'issuesperunit'}
            );
        } elsif ( $frequency->{'unit'} eq 'year' ) {
            ( $year, $month, $day ) = Add_Delta_YM(
                split( /-/, $startdate ),
                $numberlength * $frequency->{'unitsperissue'} / $frequency->{'issuesperunit'}, 0
            );
        }
    } elsif ( $weeklength != 0 ) {
        ( $year, $month, $day ) = Add_Delta_Days( split( /-/, $startdate ), $weeklength * 7 );
    } elsif ( $monthlength != 0 ) {
        ( $year, $month, $day ) = Add_Delta_YM( split( /-/, $startdate ), 0, $monthlength );
    }
    if ( defined $year ) {
        $enddate = sprintf( "%04d-%02d-%02d", $year, $month, $day );
    } else {
        undef $enddate;
    }
    return $enddate;
}

=head3 _type

=cut

sub _type {
    return 'Subscription';
}

=head1 AUTHOR

Kyle M Hall <kyle@bywatersolutions.com>

=cut

1;
