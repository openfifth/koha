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

use CGI '-utf8';

use C4::Auth qw( get_template_and_user );
use C4::Context;
use C4::Letters;
use C4::Output      qw( output_html_with_http_headers output_error );
use C4::Reserves    qw( FixPriority );
use Koha::DateUtils qw( dt_from_string );
use Koha::Holds;
use Koha::I18N;

my $cgi = CGI->new;

unless ( C4::Context->preference('EnableClosedStackRequests') ) {
    print $cgi->redirect('/cgi-bin/koha/circ/circulation-home.pl');
    exit;
}

# The list itself is read from the holds API, so both permissions are needed
my ( $template, $loggedinuser, $cookie ) = get_template_and_user(
    {
        template_name => 'circ/closed-stack-requests.tt',
        query         => $cgi,
        type          => 'intranet',
        flagsrequired => { circulate => 'circulate_remaining_permissions', reserveforothers => 'place_holds' },
    }
);

my $op = $cgi->param('op') || '';
my @messages;

if ( $op eq 'cud-print_slip' || $op eq 'cud-cancel_reserve' ) {

    # A request still to be retrieved, for an item this library may act on
    my $hold = Koha::Holds->find( scalar $cgi->param('reserve_id') );
    my $item = $hold ? $hold->item : undef;
    unless ( $item
        && $hold->is_stack_request
        && ( !$hold->found || $hold->is_in_processing )
        && ( !C4::Context->only_my_library || $item->holdingbranch eq C4::Context->userenv->{branch} ) )
    {
        output_error( $cgi, 404 );
        exit;
    }

    if ( $op eq 'cud-cancel_reserve' ) {
        $hold->cancel( { cancellation_reason => scalar $cgi->param('cancellation-reason') } );
        push @messages, { type => 'message', code => 'hold_cancelled' };
    } else {
        my $letter = C4::Letters::GetPreparedLetter(
            module                 => 'reserves',
            letter_code            => 'CLOSED_STACK_SLIP',
            branchcode             => $item->holdingbranch,
            lang                   => $hold->patron->lang,
            message_transport_type => 'print',
            tables                 => {
                reserves    => $hold->unblessed,
                branches    => $hold->branchcode,
                borrowers   => $hold->borrowernumber,
                biblio      => $hold->biblionumber,
                biblioitems => $hold->biblionumber,
                items       => $hold->itemnumber,
            },
            objects => { hold => $hold },
        );

        if ($letter) {
            unless ( $hold->is_in_processing ) {
                $hold->set_processing;
                FixPriority( { biblionumber => $hold->biblionumber } );
            }

            my ( $slip_template, undef, $slip_cookie ) = get_template_and_user(
                {
                    template_name => 'circ/printslip.tt',
                    query         => $cgi,
                    type          => 'intranet',
                    flagsrequired => { circulate => 'circulate_remaining_permissions' },
                }
            );
            $slip_template->param(
                title => __('Closed stack request slip'),
                slip  => $letter->{content},
                plain => !$letter->{is_html},
            );
            output_html_with_http_headers $cgi, $slip_cookie, $slip_template->output;
            exit;
        }

        push @messages, { type => 'alert', code => 'no_notice' };
    }
}

$template->param(
    messages   => \@messages,
    library_id => C4::Context->userenv->{branch},
    today      => dt_from_string->ymd,
    own_only   => C4::Context->only_my_library,
);

output_html_with_http_headers $cgi, $cookie, $template->output;
