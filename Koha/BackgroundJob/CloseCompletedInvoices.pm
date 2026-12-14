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

use Koha::Acquisition::Invoices;
use Koha::Logger;

use base 'Koha::BackgroundJob';

=head1 API

=head2 Class methods

=head3 job_type

Return the job type 'close_completed_invoices'.

=cut

sub job_type {
    return 'close_completed_invoices';
}

=head3 process

    Koha::BackgroundJobs->find($id)->process;

Checks every open invoice and closes it if all items on its non-cancelled
order lines have been physically received.

The generated report will be:
  {
    total_invoices => $count,
    total_closed   => $count,
    results => [
        { invoiceid => $id, invoicenumber => $number, status => 'closed'|'not_ready'|'error' },
        ...
    ],
  }

=cut

sub process {
    my ($self) = @_;

    if ( $self->status eq 'cancelled' ) {
        return;
    }

    $self->start;

    my $open_invoices = Koha::Acquisition::Invoices->search( { closedate => undef } );

    my $report = {
        total_invoices => 0,
        total_closed   => 0,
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

    my $data = $self->decoded_data;
    $data->{report} = $report;

    $self->finish($data);
}

=head3 enqueue

    my $job_id = Koha::BackgroundJob::CloseCompletedInvoices->new->enqueue;

Enqueue the job.

=cut

sub enqueue {
    my ($self) = @_;

    my $job_size = Koha::Acquisition::Invoices->search( { closedate => undef } )->count;

    return $self->SUPER::enqueue(
        {
            job_size  => $job_size,
            job_args  => {},
            job_queue => 'long_tasks',
        }
    );
}

1;
