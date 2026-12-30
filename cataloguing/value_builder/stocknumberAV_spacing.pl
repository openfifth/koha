#!/usr/bin/perl

# Converted to new plugin style (Bug 13437)

# Copyright 2012 BibLibre SARL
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

use Modern::Perl;
use CGI qw ( -utf8 );

use C4::Auth   qw( get_template_and_user );
use C4::Output qw( output_with_http_headers );
use JSON       qw( encode_json to_json );
use Koha::AuthorisedValues;
use Koha::I18N qw( __ __x );

=head1 DESCRIPTION

This plugin is based on authorized values from the INVENTORY_SPACING
category. It is used for stocknumber computation.

The "..." button lists the authorized values available to the logged in
library. Each authorized value is a prefix, and its description holds the last
number used for that prefix (an empty description means none yet). A
description that is not a number is left alone and reported as an error.

Choosing a prefix increments that number and fills the field with the prefix,
a space and the number (e.g. "PREFIX 9678570").

=cut

# Encode as JSON that is safe to embed in a script element
my $to_script_json = sub {
    my ($data) = @_;
    my $json = to_json( $data, { allow_nonref => 1 } );
    $json =~ s/</\\u003c/g;
    return $json;
};

my $builder = sub {
    my ($params) = @_;

    my @codes = map { $_->authorised_value } Koha::AuthorisedValues->search_with_library_limits(
        { category => 'INVENTORY_SPACING' },
        { order_by => 'authorised_value' }
    )->as_list;

    my $codes = $to_script_json->( \@codes );
    my $empty = $to_script_json->( __('No authorized values in the INVENTORY_SPACING category') );

    my $res = qq{
    <script>
        function Click$params->{id}(ev) {
            ev.preventDefault();

            const button = ev.target;
            const field = document.getElementById(ev.data.id);
            const open = button.parentNode.querySelector(".stocknumber-menu");
            if (open) {
                open.remove();
                return;
            }

            const codes = $codes;
            const menu = document.createElement("div");
            menu.className = "list-group stocknumber-menu";
            menu.addEventListener("keydown", function (e) {
                if (e.key === "Escape") {
                    menu.remove();
                    button.focus();
                }
            });

            if (!codes.length) {
                const message = document.createElement("span");
                message.className = "list-group-item";
                message.textContent = $empty;
                menu.append(message);
            }

            codes.forEach(function (code) {
                const item = document.createElement("button");
                item.type = "button";
                item.className = "list-group-item list-group-item-action py-1";
                item.textContent = code;
                item.addEventListener("click", function () {
                    menu.remove();
                    button.focus();
                    \$.ajax({
                        url: "/cgi-bin/koha/cataloguing/plugin_launcher.pl",
                        type: "POST",
                        data: {
                            plugin_name: "stocknumberAV_spacing.pl",
                            op: "cud-increment",
                            code: code,
                            csrf_token: document.querySelector('meta[name="csrf-token"]').getAttribute("content"),
                        },
                        success: function (data) {
                            if (data.error) {
                                alert(data.error);
                                return;
                            }
                            field.value = data.value;
                        },
                    });
                });
                menu.append(item);
            });

            button.after(menu);
            menu.querySelector("button")?.focus();
        }
    </script>
    };

    return $res;
};

my $launcher = sub {
    my ($params) = @_;
    my $input    = $params->{cgi};
    my $code     = $input->param('code') // '';

    my ( undef, undef, $cookie ) = get_template_and_user(
        {
            template_name => "cataloguing/value_builder/ajax.tt",
            query         => $input,
            type          => "intranet",
            flagsrequired => { editcatalogue => '*' },
        }
    );

    # Using up a number changes data, so require a POST that has passed the CSRF check
    my $is_increment = ( $input->request_method // '' ) eq 'POST' && ( $input->param('op') // '' ) eq 'cud-increment';

    my $av = $is_increment
        && Koha::AuthorisedValues->search_with_library_limits(
        {
            category         => 'INVENTORY_SPACING',
            authorised_value => $code,
        }
        )->next;

    my $response;
    if ( !$is_increment ) {
        $response = { error => __('Invalid request') };
    } elsif ( !$av ) {
        $response =
            { error => __x( 'There is no authorized value {code} in the INVENTORY_SPACING category', code => $code ) };
    } elsif ( ( $av->lib // '' ) !~ m/^\s*\d*\s*$/ ) {
        $response = { error => __x( 'The description of the authorized value {code} is not a number', code => $code ) };
    } else {
        my $number = ( $av->lib || 0 ) + 1;
        $av->lib($number)->store;
        $response = { value => "$code $number" };
    }

    output_with_http_headers $input, $cookie, encode_json($response), 'json';
};

return { builder => $builder, launcher => $launcher };
