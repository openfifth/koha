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
use Test::More tests => 2;

use C4::Biblio qw( GetMarcFromKohaField );
use Koha::Database;
use Koha::ItemTypes;
use Koha::MarcSubfieldStructures;
use Koha::Util::FrameworkPlugin qw( biblio_itemtype_filter );

use t::lib::Mocks;

my $schema = Koha::Database->new->schema;

subtest 'biblio_itemtype_filter() tests' => sub {

    plan tests => 7;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'SearchEngine', 'Elasticsearch' );
    my $marc_type = lc C4::Context->preference('marcflavour');

    my ( $tag, $subfield ) = GetMarcFromKohaField('biblioitems.itemtype');
    my $mappings = Koha::MarcSubfieldStructures->search( { tagfield => $tag, tagsubfield => $subfield } );

    $mappings->update( { authorised_value => 'itemtypes' } );
    my $filter = biblio_itemtype_filter();
    is( $filter->{index},               'mc-itemtype',                  'Item types are searched as item types' );
    is( scalar @{ $filter->{options} }, Koha::ItemTypes->search->count, 'All item types are offered' );

    $schema->resultset('AuthorisedValueCategory')->find_or_create( { category_name => 'DOCTYPE' } );
    $schema->resultset('AuthorisedValue')->create( { category => 'DOCTYPE', authorised_value => 'MAP', lib => 'Map' } );
    $mappings->reset->update( { authorised_value => 'DOCTYPE' } );

    my $marc_maps = $schema->resultset('SearchMarcMap')
        ->search( { index_name => 'biblios', marc_type => $marc_type, marc_field => "$tag$subfield" } );
    $schema->resultset('SearchMarcToField')->search( { search_marc_map_id => [ $marc_maps->get_column('id')->all ] } )
        ->delete;

    is( biblio_itemtype_filter(), undef, 'No filter when the mapped subfield is not indexed' );

    my $marc_map = $marc_maps->first
        || $schema->resultset('SearchMarcMap')
        ->create( { index_name => 'biblios', marc_type => $marc_type, marc_field => "$tag$subfield" } );
    my $search_field = $schema->resultset('SearchField')
        ->create( { name => 'test-doctype', label => 'Document type', type => 'string' } );
    $schema->resultset('SearchMarcToField')
        ->create( { search_marc_map_id => $marc_map->id, search_field_id => $search_field->id, filter => q{} } );

    $filter = biblio_itemtype_filter();
    is( $filter->{index}, 'test-doctype', 'The search field of the mapped subfield is used' );
    is_deeply(
        $filter->{options}, [ { itemtype => 'MAP', description => 'Map' } ],
        'The values of the mapped category are offered'
    );

    t::lib::Mocks::mock_preference( 'SearchEngine', 'Zebra' );
    is( biblio_itemtype_filter(), undef, 'No filter for another value list with Zebra' );

    $mappings->reset->update( { authorised_value => undef } );
    $filter = biblio_itemtype_filter();
    is( $filter->{index}, 'mc-itemtype', 'Item types when no value list is set' );

    $schema->storage->txn_rollback;
};
