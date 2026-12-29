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

use Test::More tests => 11;
use Test::Warn;
use Test::NoWarnings;
use Test::Exception;

BEGIN {
    use_ok('C4::Serials');
}

my $dt = DateTime->new( year => 2017, month => 1, day => 1 );

throws_ok { C4::Serials::issue_number( '2017', 'day' ) }
'Koha::Exceptions::WrongParameter',
    'Date passed to issue_number is not a valid DateTime object';

is( C4::Serials::issue_number( $dt, 'day' ), 7, '2017-01-01 is the seventh day of week' );

is( C4::Serials::issue_number( $dt, 'week' ), 52, '2017-01-01 is the week #52 of the year' );

is( C4::Serials::issue_number( $dt, 'month' ), 1, '2017-01-01 is the first month of the year' );

$dt = DateTime->new( year => 2022, month => 9, day => 17 );

is( C4::Serials::issue_number( $dt, 'day' ), 6, '2022-09-17 is the sixth day of week' );

is( C4::Serials::issue_number( $dt, 'week' ), 37, '2022-09-17 is the week #37 of the year' );

is( C4::Serials::issue_number( $dt, 'month' ), 9, '2022-09-17 is the ninth month of the year' );

is( C4::Serials::issue_number( $dt, 'foo' ), 0, 'issue_number return 0 for others issue type' );

is( C4::Serials::issue_number( $dt, undef ), 0, 'An irregular frequency has no unit' );
