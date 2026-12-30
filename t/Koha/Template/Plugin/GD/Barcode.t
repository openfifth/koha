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

use Test::NoWarnings;
use Test::More tests => 3;

use t::lib::Mocks::Logger;

use Koha::Template::Plugin::GD::Barcode;

my $logger = t::lib::Mocks::Logger->new;

subtest 'create_as_data_url() tests' => sub {
    plan tests => 3;

    my $plugin = Koha::Template::Plugin::GD::Barcode->new;

    like(
        $plugin->create_as_data_url( 'Code39', '39999000000757' ), qr{^data:image/png;base64,\S+$},
        'A barcode is returned as a data URL'
    );
    is( $plugin->create_as_data_url( 'Code39', 'abc-lower' ), '', 'Input the barcode type rejects gives no image' );
    $logger->warn_like( qr/Cannot draw Code39 barcode/, 'and is logged' );
};

subtest 'create_as_data_url() does not run the barcode type as code' => sub {
    plan tests => 4;

    my $plugin = Koha::Template::Plugin::GD::Barcode->new;

    # GD::Barcode loads the type with a string eval
    our $ran = 0;
    is( $plugin->create_as_data_url( 'Code39; $main::ran = 1', '1' ), '', 'No image for a crafted type' );
    is( $ran,                                                         0,  'and nothing in it is run' );
    $logger->warn_like( qr/Unsupported barcode type/, 'and is logged' );
    is( $plugin->create_as_data_url( undef, '1' ), '', 'No image without a type' );
};
