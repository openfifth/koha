package Koha::BackgroundJob::CloseCompletedInvoices;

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

Koha::BackgroundJob::CloseCompletedInvoices - Background job derived class to
close acquisitions invoices whose items have all been physically received

=cut

use Modern::Perl;
use Try::Tiny;

use C4::Context;
use Koha::Acquisition::Invoices;
use Koha::Acquisition::Order::Items;
use Koha::Caches;
use Koha::Checkouts;
use Koha::Logger;
use Koha::Old::Checkouts;

use base 'Koha::BackgroundJob';

=head1 API

=head2 Class methods

=head3 job_type

Return the job type 'close_completed_invoices'.

=cut

sub job_type {
    return 'close_completed_invoices';
}

=head3 batch_size

Number of order items stamped per query.

=cut

sub batch_size {
    return 500;
}

=head3 preview

    my $preview = Koha::BackgroundJob::CloseCompletedInvoices->preview;

What a run with I<include_arrived> would do, without writing anything:

  {
    items_stamped   => { checkout => $count, status => $count },
    invoices_closed => $count,
  }

=cut

sub preview {
    my $candidates  = Koha::Acquisition::Order::Items->filter_by_arrived_unreceived;
    my $checked_out = $candidates->filter_by_checked_out->count;

    my %active = (
        'ordernumber.orderstatus' => { '!=' => 'cancelled' },
        'ordernumber.invoiceid'   => { '!=' => undef },
    );
    my $invoiceids_of = sub {
        my ($conditions) = @_;
        return Koha::Acquisition::Order::Items->search( $conditions, { join => 'ordernumber' } )
            ->_resultset->get_column('ordernumber.invoiceid')->as_query;
    };

    # Items which would still be outstanding after stamping
    my $outstanding = {
        %active,
        'me.received'   => undef,
        'me.itemnumber' => { -not_in => $candidates->_resultset->get_column('me.itemnumber')->as_query },
    };

    my $invoices_closed = Koha::Acquisition::Invoices->search(
        {
            closedate => undef,
            -and      => [
                invoiceid => { -in     => $invoiceids_of->( \%active ) },
                invoiceid => { -not_in => $invoiceids_of->($outstanding) },

                # check_and_close leaves invoices with EDIFACT errors open
                \'NOT EXISTS (SELECT 1 FROM edifact_errors e WHERE e.message_id = me.message_id AND (e.invoicenumber = me.invoicenumber OR e.invoicenumber IS NULL))',
            ],
        }
    )->count;

    return {
        items_stamped   => { checkout => $checked_out, status => $candidates->count - $checked_out },
        invoices_closed => $invoices_closed,
    };
}

=head3 process

    Koha::BackgroundJobs->find($id)->process;

Checks every open invoice and closes it if all items on its non-cancelled
order lines have been physically received.

With the I<include_arrived> argument, items which show signs of having arrived
are first stamped as received. See
L<Koha::Acquisition::Order::Items/filter_by_arrived_unreceived>.

The generated report will be:
  {
    total_invoices => $count,
    total_closed   => $count,
    results => [
        { invoiceid => $id, invoicenumber => $number, status => 'closed'|'not_ready'|'error' },
        ...
    ],
    # Only with include_arrived
    items_stamped => { checkout => $count, status => $count },
    items_failed  => $count,
  }

=cut

sub process {
    my ($self) = @_;

    if ( $self->status eq 'cancelled' ) {
        return;
    }

    $self->start;

    my $include_arrived = $self->decoded_data->{include_arrived};
    my %stamp_report    = $include_arrived ? $self->_stamp_arrived_items : ();

    my $open_invoices = Koha::Acquisition::Invoices->search( { closedate => undef } );

    my $report = {
        total_invoices => 0,
        total_closed   => 0,
        %stamp_report,
    };
    my @results;

    while ( my $invoice = $open_invoices->next ) {
        last if $self->get_from_storage->status eq 'cancelled';

        $report->{total_invoices}++;

        my $status;
        try {
            $status = $invoice->check_and_close ? 'closed' : 'not_ready';
        } catch {
            $status = 'error';
            Koha::Logger->get->warn( sprintf( "Error closing invoice %s: %s", $invoice->invoiceid, $_ ) );
        };

        $report->{total_closed}++ if $status eq 'closed';

        push @results, {
            invoiceid     => $invoice->invoiceid,
            invoicenumber => $invoice->invoicenumber,
            status        => $status,
        };

        $self->step if $self->progress < $self->size;
    }

    $report->{results} = \@results;

    if ($include_arrived) {
        my $days = C4::Context->preference('AutoCloseInvoiceAlertDays');
        Koha::Caches->get_instance->clear_from_cache("overdue_invoice_count_$days") if $days;
    }

    my $data = $self->decoded_data;
    $data->{report} = $report;

    $self->finish($data);
}

=head3 enqueue

    my $job_id = Koha::BackgroundJob::CloseCompletedInvoices->new->enqueue( { include_arrived => 1 } );

Enqueue the job. I<include_arrived> is optional.

=cut

sub enqueue {
    my ( $self, $args ) = @_;

    my $job_size = Koha::Acquisition::Invoices->search( { closedate => undef } )->count;

    return $self->SUPER::enqueue(
        {
            job_size  => $job_size,
            job_args  => $args->{include_arrived} ? { include_arrived => 1 } : {},
            job_queue => 'long_tasks',
        }
    );
}

=head2 Internal methods

=head3 _stamp_arrived_items

Sets C<received> on the order items which show signs of having arrived, to the
date of their first checkout if they have one, otherwise to now.

=cut

sub _stamp_arrived_items {
    my ($self) = @_;

    my %stamped = ( checkout => 0, status => 0 );
    my $failed  = 0;
    my $last_id = 0;

    while ( $self->get_from_storage->status ne 'cancelled' ) {
        my @order_items = Koha::Acquisition::Order::Items->filter_by_arrived_unreceived->search(
            { 'me.itemnumber' => { '>' => $last_id } },
            { order_by        => 'me.itemnumber', rows => $self->batch_size }
        )->as_list;
        last unless @order_items;
        $last_id = $order_items[-1]->itemnumber;

        my $first_checkouts = $self->_first_checkout_dates( map { $_->itemnumber } @order_items );

        foreach my $order_item (@order_items) {
            my $itemnumber = $order_item->itemnumber;
            try {
                # It may have been checked in since the batch was fetched
                unless ( $order_item->discard_changes->received ) {
                    $order_item->update( { received => $first_checkouts->{$itemnumber} // \'NOW()' } );
                    $stamped{ exists $first_checkouts->{$itemnumber} ? 'checkout' : 'status' }++;
                }
            } catch {
                $failed++;
                Koha::Logger->get->warn( sprintf( "Failed to stamp item %s: %s", $itemnumber, $_ ) );
            };
        }
    }

    return ( items_stamped => \%stamped, items_failed => $failed );
}

=head3 _first_checkout_dates

Returns a hashref of itemnumber to earliest checkout date, for those of the
given items which have a current or past checkout.

=cut

sub _first_checkout_dates {
    my ( $self, @itemnumbers ) = @_;

    my %first;
    foreach my $checkouts (qw( Koha::Checkouts Koha::Old::Checkouts )) {
        my @rows = $checkouts->search( { itemnumber => \@itemnumbers } )->_resultset->search(
            {},
            {
                select   => [ 'itemnumber', { min => 'issuedate' } ],
                as       => [ 'itemnumber', 'first_issuedate' ],
                group_by => 'itemnumber',
            }
        )->all;

        foreach my $row (@rows) {
            my $itemnumber = $row->get_column('itemnumber');
            my $date       = $row->get_column('first_issuedate');
            $first{$itemnumber} = $date
                if !defined $first{$itemnumber} || ( defined $date && $date lt $first{$itemnumber} );
        }
    }

    return \%first;
}

1;
