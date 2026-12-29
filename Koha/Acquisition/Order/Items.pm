package Koha::Acquisition::Order::Items;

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

use C4::Context;
use Koha::Acquisition::Order::Item;

use base qw(Koha::Objects);

=head1 NAME

Koha::Acquisition::Order::Items - Koha Order Item Object set class

=head1 API

=head2 Class methods

=head3 filter_by_arrived_unreceived

    my $order_items = Koha::Acquisition::Order::Items->filter_by_arrived_unreceived;

Order items with no C<received> value that show signs of having arrived: the item
has a current or past checkout, or its C<notforloan> is 0 or higher.

Only items on non-cancelled order lines of open invoices, in baskets which create
items on ordering, are returned.

=cut

sub filter_by_arrived_unreceived {
    my ($self) = @_;

    # A basket with no policy of its own follows the system preference
    my @create_items = ('ordering');
    push @create_items, undef if C4::Context->preference('AcqCreateItem') eq 'ordering';

    return $self->search(
        {
            'me.received'             => undef,
            'ordernumber.orderstatus' => { '!=' => 'cancelled' },
            'ordernumber.invoiceid'   => { '!=' => undef },
            'invoice.closedate'       => undef,
            'basket.create_items'     => \@create_items,
            -or                       => [
                _checkout_conditions(),
                \'EXISTS (SELECT 1 FROM items WHERE items.itemnumber = me.itemnumber AND items.notforloan >= 0)',
            ],
        },
        { join => { ordernumber => [ 'basket', 'invoice' ] } }
    );
}

=head3 filter_by_checked_out

    my $checked_out = $order_items->filter_by_checked_out;

Order items whose item has a current or past checkout.

=cut

sub filter_by_checked_out {
    my ($self) = @_;
    return $self->search( { -or => [ _checkout_conditions() ] } );
}

=head2 Internal methods

=head3 _checkout_conditions

=cut

sub _checkout_conditions {
    return (
        \'EXISTS (SELECT 1 FROM issues WHERE issues.itemnumber = me.itemnumber)',
        \'EXISTS (SELECT 1 FROM old_issues WHERE old_issues.itemnumber = me.itemnumber)',
    );
}

=head3 _type

=cut

sub _type {
    return 'AqordersItem';
}

=head3 object_class

=cut

sub object_class {
    return 'Koha::Acquisition::Order::Item';
}

1;
