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
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Koha; if not, see <https://www.gnu.org/licenses>.

use Modern::Perl;

use Test::More tests => 4;
use Test::NoWarnings;

use Template;

use C4::Context;

my $tt = Template->new(
    {
        INCLUDE_PATH => C4::Context->config('intrahtdocs') . '/prog/en/includes',
        FILTERS      => { date => sub { return $_[0] } },
    }
);

sub ticked {
    my ( $include, %vars ) = @_;

    my $output;
    $tt->process( "serials/$include", { KohaDates => 'date', %vars }, \$output ) or die $tt->error;

    return [ map { /value="(\d+)"/ } grep { /checked="checked"/ } $output =~ /<input[^>]+>/g ];
}

is_deeply(
    ticked(
        'subscription_weekly_choice.inc',
        permanent_irreg  => [ 41, 1 ],
        predictions_loop => [ map { { dow => $_ } } 40, 41, 52, 1, 2 ]
    ),
    [ 41, 1 ],
    'Week 1 is ticked when week 41 is stored before it'
);

is_deeply(
    ticked( 'subscription_monthly_choice.inc', permanent_irreg => [ 11, 1 ] ),
    [ 1, 11 ],
    'January is ticked when November is stored before it'
);

is_deeply(
    ticked( 'subscription_daily_choice.inc', permanent_irreg => [3] ),
    [3],
    'Only the stored day is ticked'
);
