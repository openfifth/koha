package Koha::SearchFieldValueBoost;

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

use C4::Log qw( logaction );

use Koha::Database;
use Koha::SearchField;

use base qw(Koha::Object);

=head1 NAME

Koha::SearchFieldValueBoost - Koha SearchFieldValueBoost Object class

=head1 API

=head2 Class Methods

=cut

=head3 store

    $boost->store;
    $boost->store( { skip_log => 1 } );

Stores the value boost. Creations and modifications are recorded in the action logs
under the SEARCHENGINE module, unless I<skip_log> is passed.

=cut

sub store {
    my ( $self, $params ) = @_;

    my $log      = !$params->{skip_log};
    my $is_new   = !$self->in_storage;
    my $original = $log && !$is_new ? $self->get_from_storage : undef;

    $self->SUPER::store;

    if ( $log && $is_new ) {
        logaction( 'SEARCHENGINE', 'CREATE', $self->id, $self, undef, $self );
    } elsif ($log) {
        logaction( 'SEARCHENGINE', 'MODIFY', $self->id, $self, undef, $original );
    }

    return $self;
}

=head3 delete

    $boost->delete;

Deletes the value boost and records the deletion in the action logs under the
SEARCHENGINE module.

=cut

sub delete {
    my ($self) = @_;

    my $id     = $self->id;
    my $result = $self->SUPER::delete;

    logaction( 'SEARCHENGINE', 'DELETE', $id, $self, undef, $self );

    return $result;
}

=head3 search_field

Returns the associated Koha::SearchField for this value boost.

=cut

sub search_field {
    my ($self) = @_;
    my $search_field_rs = $self->_result->search_field;
    return Koha::SearchField->_new_from_dbic($search_field_rs);
}

=head3 _type

=cut

sub _type {
    return 'SearchFieldValueBoost';
}

1;
