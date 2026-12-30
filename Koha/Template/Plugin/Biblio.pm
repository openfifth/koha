package Koha::Template::Plugin::Biblio;

# Copyright ByWater Solutions 2015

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

use Template::Plugin;
use base qw( Template::Plugin );

use C4::Context;
use Koha::Biblios;
use Koha::Holds;
use Koha::Database;
use Koha::Recalls;

=head1 METHODS

=head2 HoldsCount

Deprecated: the number of holds on a record.

=cut

# Do not use HoldsCount, it is deprecated and will be removed in a future release.
sub HoldsCount {
    my ( $self, $biblionumber ) = @_;

    warn "HoldsCount is deprecated, you should use biblio.holds.count instead";

    my $holds = Koha::Holds->search( { biblionumber => $biblionumber } );

    return $holds->count();
}

=head2 HoldAction

    [% Biblio.HoldAction( biblionumber ) %]

Koha::Biblio->hold_action for templates that only have the record number.

=cut

sub HoldAction {
    my ( $self, $biblionumber ) = @_;

    return 'hold' unless C4::Context->preference('EnableClosedStackRequests');

    my $biblio = Koha::Biblios->find($biblionumber);
    return $biblio ? $biblio->hold_action : 'hold';
}

=head2 RecallsCount

Deprecated: the number of incomplete recalls on a record.

=cut

# Do not use RecallsCount, it is deprecated and will be removed in a future release.
sub RecallsCount {
    my ( $self, $biblionumber ) = @_;

    my $recalls = Koha::Recalls->search( { biblio_id => $biblionumber, completed => 0 } );

    return $recalls->count;
}

1;
