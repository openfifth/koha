package Koha::Util::FrameworkPlugin;

# Module contains subroutines used in the framework plugins
#
# Copyright 2014 Koha Development Team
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
#

use Modern::Perl;
use base 'Exporter';

use C4::Biblio qw( GetMarcFromKohaField );
use C4::Context;
use Koha::AuthorisedValues;
use Koha::Database;
use Koha::ItemTypes;
use Koha::MarcSubfieldStructures;

BEGIN {
    our @EXPORT_OK = qw( wrapper date_entered biblio_008 biblio_itemtype_filter );
}

use constant DEFAULT_008_POS_6_39 => 'b        |||||||| |||| 00| 0 eng d';

=head1 NAME

Koha::Util::FrameworkPlugin - utility class with routines for framework plugins

=head1 FUNCTIONS

=head2 wrapper

    wrapper returns a text for strings containing spaces, pipe chars, ...
    The wrapper subroutine is used in several UNIMARC plugins.

=cut

sub wrapper {
    my ($str) = @_;
    return "space"    if $str eq " ";
    return "dblspace" if $str eq "  ";
    return "pipe"     if $str eq "|";
    return "dblpipe"  if $str eq "||";
    return $str;
}

=head2 biblio_itemtype_filter

    my $filter = biblio_itemtype_filter();

Describes how to filter a catalogue search on biblioitems.itemtype, following
the authorised value category mapped to it in the default framework.

Returns a hashref with the search C<index> and the C<options>, each with an
C<itemtype> and a C<description>. Returns undef when the values come from
another category and the search engine does not index the mapped subfield.

=cut

sub biblio_itemtype_filter {
    my ( $tag, $subfield ) = GetMarcFromKohaField('biblioitems.itemtype');
    my $mapping =
        $tag
        ? Koha::MarcSubfieldStructures->search( { frameworkcode => '', tagfield => $tag, tagsubfield => $subfield } )
        ->next
        : undef;
    my $category = $mapping ? $mapping->authorised_value : undef;

    if ( !$category || $category eq 'itemtypes' ) {
        return {
            index   => 'mc-itemtype',
            options => [
                map { { itemtype => $_->itemtype, description => $_->description } } Koha::ItemTypes->search->as_list
            ],
        };
    }

    return unless C4::Context->preference('SearchEngine') eq 'Elasticsearch';

    my $search_field = Koha::Database->new->schema->resultset('SearchMarcToField')->search(
        {
            'search_marc_map.index_name' => 'biblios',
            'search_marc_map.marc_type'  => lc C4::Context->preference('marcflavour'),
            'search_marc_map.marc_field' => "$tag$subfield",
        },
        { join => [ 'search_marc_map', 'search_field' ], order_by => 'search_field.name', rows => 1 }
    )->first;
    return unless $search_field;

    return {
        index   => $search_field->search_field->name,
        options => [
            map { { itemtype => $_->authorised_value, description => $_->lib } }
                Koha::AuthorisedValues->search( { category => $category }, { order_by => 'lib' } )->as_list
        ],
    };
}

=head2 date_entered

    date_entered returns date in yymmdd format as needed by MARC21 field 008

=cut

sub date_entered {

    # find today's date
    my ( $sec, $min, $hour, $mday, $mon, $year, $wday, $yday, $isdst ) = localtime(time);
    $year += 1900;
    $mon  += 1;
    return substr( $year, 2, 2 ) . sprintf( "%0.2d", $mon ) . sprintf( "%0.2d", $mday );
}

=head2 biblio_008

    Returns a default value for MARC21 field 008 for biblio records.
    Depends on prefs DefaultCountryField008, DefaultLanguageField008.

=cut

sub biblio_008 {
    my $result = date_entered() . DEFAULT_008_POS_6_39;
    if ( C4::Context->preference('DefaultCountryField008') ) {
        substr( $result, 15, 3 ) = pack( "A3", C4::Context->preference('DefaultCountryField008') );
    }
    if ( C4::Context->preference('DefaultLanguageField008') ) {
        substr( $result, 35, 3 ) = pack( "A3", C4::Context->preference('DefaultLanguageField008') );
    }
    return $result;
}

1;
