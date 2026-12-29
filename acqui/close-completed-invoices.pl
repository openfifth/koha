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

use CGI        qw( -utf8 );
use C4::Auth   qw( get_template_and_user );
use C4::Output qw( output_and_exit output_html_with_http_headers );

use Koha::BackgroundJob::CloseCompletedInvoices;
use Koha::Patrons;

my $input = CGI->new;
my $op    = $input->param('op') // q{};

my ( $template, $loggedinuser, $cookie ) = get_template_and_user(
    {
        template_name => 'acqui/close-completed-invoices.tt',
        query         => $input,
        type          => 'intranet',
        flagsrequired => { acquisition => 'order_manage' },
    }
);

# Closing an invoice needs edit_invoices, as it does in invoice.pl
output_and_exit( $input, $cookie, $template, 'insufficient_permission' )
    unless Koha::Patrons->find($loggedinuser)->has_permission( { acquisition => 'edit_invoices' } );

if ( $op eq 'cud-run' ) {
    my $include_arrived = $input->param('include_arrived') ? 1 : 0;

    # Stamping items needs confirmation, once the user has seen what it would do
    if ( $include_arrived && !$input->param('confirmed') ) {
        $template->param( op => 'preview', preview => Koha::BackgroundJob::CloseCompletedInvoices->preview );
    } else {
        my $job_id =
            Koha::BackgroundJob::CloseCompletedInvoices->new->enqueue( { include_arrived => $include_arrived } );
        $template->param( op => 'enqueued', job_id => $job_id );
    }
}

output_html_with_http_headers( $input, $cookie, $template->output );
