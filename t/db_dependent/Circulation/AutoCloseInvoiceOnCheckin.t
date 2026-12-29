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

use Test::More tests => 20;
use Test::MockModule;
use Test::NoWarnings;

use C4::Acquisition qw( CloseInvoice );
use C4::Circulation qw( AddIssue AddReturn );
use Koha::Acquisition::Invoices;
use Koha::Acquisition::Order::Items;
use Koha::Database;

use t::lib::Mocks;
use t::lib::TestBuilder;

my $schema  = Koha::Database->schema;
my $builder = t::lib::TestBuilder->new;

subtest 'check_and_close: all items received closes invoice' => sub {
    plan tests => 3;

    $schema->storage->txn_begin;

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    my $order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete' },
        }
    );
    my $item = $builder->build_sample_item;
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => '2026-01-01 10:00:00',
            },
        }
    );

    my $closed = $invoice->check_and_close;
    is( $closed, 1, 'check_and_close returns 1 when all items received' );

    $invoice->discard_changes;
    ok( $invoice->closedate, 'Invoice has a closedate after check_and_close' );

    my $closed_again = $invoice->check_and_close;
    is( $closed_again, 0, 'check_and_close returns 0 if already closed' );

    $schema->storage->txn_rollback;
};

subtest 'check_and_close: unreceived item keeps invoice open' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    my $order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete' },
        }
    );

    # One received item
    my $item1 = $builder->build_sample_item;
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item1->itemnumber,
                received    => '2026-01-01 10:00:00',
            },
        }
    );

    # One NOT yet received item
    my $item2 = $builder->build_sample_item;
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item2->itemnumber,
                received    => undef,
            },
        }
    );

    my $closed = $invoice->check_and_close;
    is( $closed, 0, 'check_and_close returns 0 when an item is not yet received' );

    $invoice->discard_changes;
    ok( !$invoice->closedate, 'Invoice remains open' );

    $schema->storage->txn_rollback;
};

subtest 'check_and_close: cancelled order lines excluded' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    # Active order with all items received
    my $active_order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete' },
        }
    );
    my $item = $builder->build_sample_item;
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $active_order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => '2026-01-01 10:00:00',
            },
        }
    );

    # Cancelled order with unreceived item — should NOT block close
    my $cancelled_order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'cancelled' },
        }
    );
    my $cancelled_item = $builder->build_sample_item;
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $cancelled_order->{ordernumber},
                itemnumber  => $cancelled_item->itemnumber,
                received    => undef,
            },
        }
    );

    my $closed = $invoice->check_and_close;
    is( $closed, 1, 'Invoice closed: cancelled order line unreceived item does not block' );

    $invoice->discard_changes;
    ok( $invoice->closedate, 'Invoice has a closedate' );

    $schema->storage->txn_rollback;
};

subtest 'check_and_close: invoice with no items stays open' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    # Order on invoice but no aqorders_items rows
    $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete' },
        }
    );

    my $closed = $invoice->check_and_close;
    is( $closed, 0, 'check_and_close returns 0 for invoice with no linked items' );

    $invoice->discard_changes;
    ok( !$invoice->closedate, 'Invoice remains open' );

    $schema->storage->txn_rollback;
};

subtest 'record_physical_receipt stamps received and auto-closes' => sub {
    plan tests => 4;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { branchcode => $library->branchcode },
        }
    );
    my $item = $builder->build_sample_item( { library => $library->branchcode } );

    # Issue the item
    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    AddIssue( $patron, $item->barcode );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    # create_items must be explicitly undef (not left to TestBuilder's random enum value) so that
    # effective_create_items falls through to the AcqCreateItem syspref mocked above.
    my $basket =
        $builder->build_object( { class => 'Koha::Acquisition::Baskets', value => { create_items => undef } } );
    my $order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete', basketno => $basket->basketno },
        }
    );
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => undef,
            },
        }
    );

    # Check in the item
    my ($doreturn) = AddReturn( $item->barcode, $library->branchcode );
    ok( $doreturn, 'AddReturn succeeded' );

    # Verify received timestamp was set
    my $order_item = Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } );
    ok( $order_item->received, 'aqorders_items.received was stamped on check-in' );

    # Second check-in should NOT overwrite the received timestamp
    AddIssue( $patron, $item->barcode );
    my $first_received = $order_item->received;
    AddReturn( $item->barcode, $library->branchcode );
    $order_item->discard_changes;
    is(
        $order_item->received, $first_received,
        'Second check-in does not overwrite received timestamp'
    );

    # Invoice should be closed (only one item, now received)
    $invoice->discard_changes;
    ok( $invoice->closedate, 'Invoice was auto-closed after last item checked in' );

    $schema->storage->txn_rollback;
};

subtest 'AutoCloseInvoicesOnCheckin disabled: fully no-op' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 0 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { branchcode => $library->branchcode },
        }
    );
    my $item = $builder->build_sample_item( { library => $library->branchcode } );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    AddIssue( $patron, $item->barcode );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    my $order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete' },
        }
    );
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => undef,
            },
        }
    );

    AddReturn( $item->barcode, $library->branchcode );

    # Nothing should happen at all: the AddReturn hook is gated behind the preference
    my $order_item = Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } );
    ok( !$order_item->received, 'received is NOT stamped when AutoCloseInvoicesOnCheckin is off' );

    $invoice->discard_changes;
    ok( !$invoice->closedate, 'Invoice not auto-closed when AutoCloseInvoicesOnCheckin is off' );

    $schema->storage->txn_rollback;
};

subtest 'record_physical_receipt: item not in aqorders_items is a no-op' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { branchcode => $library->branchcode },
        }
    );
    my $item = $builder->build_sample_item( { library => $library->branchcode } );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    AddIssue( $patron, $item->barcode );

    my ($doreturn) = AddReturn( $item->barcode, $library->branchcode );
    ok( $doreturn, 'AddReturn succeeds for item with no aqorders_items row' );

    my $order_item = Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } );
    ok( !$order_item, 'No aqorders_items row exists — nothing stamped' );

    $schema->storage->txn_rollback;
};

subtest 'AcqCreateItem=receiving: record_physical_receipt is a no-op' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'receiving' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { branchcode => $library->branchcode },
        }
    );
    my $item = $builder->build_sample_item( { library => $library->branchcode } );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    AddIssue( $patron, $item->barcode );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    # create_items must be explicitly undef (not left to TestBuilder's random enum value) so that
    # effective_create_items falls through to the AcqCreateItem syspref mocked above.
    my $basket =
        $builder->build_object( { class => 'Koha::Acquisition::Baskets', value => { create_items => undef } } );
    my $order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete', basketno => $basket->basketno },
        }
    );

    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => undef,
            },
        }
    );

    AddReturn( $item->barcode, $library->branchcode );

    my $order_item = Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } );
    ok( !$order_item->received, 'AcqCreateItem=receiving: received not stamped (no-op)' );

    $invoice->discard_changes;
    ok( !$invoice->closedate, 'AcqCreateItem=receiving: invoice not auto-closed (no-op)' );

    $schema->storage->txn_rollback;
};

subtest 'record_physical_receipt: cancelled order does not stamp received' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { branchcode => $library->branchcode },
        }
    );
    my $item = $builder->build_sample_item( { library => $library->branchcode } );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    AddIssue( $patron, $item->barcode );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );
    my $cancelled_order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'cancelled' },
        }
    );
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $cancelled_order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => undef,
            },
        }
    );

    AddReturn( $item->barcode, $library->branchcode );

    my $order_item = Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } );
    ok( !$order_item->received, 'Cancelled order: received not stamped on check-in' );

    $invoice->discard_changes;
    ok( !$invoice->closedate, 'Cancelled order: invoice not auto-closed' );

    $schema->storage->txn_rollback;
};

subtest 'record_physical_receipt: order with no invoice is a no-op' => sub {
    plan tests => 1;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { branchcode => $library->branchcode },
        }
    );
    my $item = $builder->build_sample_item( { library => $library->branchcode } );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    AddIssue( $patron, $item->barcode );

    # Order exists but is not linked to any invoice
    my $basket =
        $builder->build_object( { class => 'Koha::Acquisition::Baskets', value => { create_items => undef } } );
    my $order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => undef, orderstatus => 'complete', basketno => $basket->basketno },
        }
    );
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => undef,
            },
        }
    );

    my ($doreturn) = AddReturn( $item->barcode, $library->branchcode );
    ok( $doreturn, 'AddReturn succeeds for an order with no linked invoice' );

    $schema->storage->txn_rollback;
};

subtest 'record_physical_receipt: exception during update does not abort check-in' => sub {
    plan tests => 3;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    my $patron  = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { branchcode => $library->branchcode },
        }
    );
    my $item = $builder->build_sample_item( { library => $library->branchcode } );

    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );
    AddIssue( $patron, $item->barcode );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );
    my $basket =
        $builder->build_object( { class => 'Koha::Acquisition::Baskets', value => { create_items => undef } } );
    my $order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete', basketno => $basket->basketno },
        }
    );
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => undef,
            },
        }
    );

    my $module = Test::MockModule->new('Koha::Acquisition::Order::Item');
    $module->mock( 'update', sub { die "Simulated DB failure\n"; } );

    my ($doreturn) = AddReturn( $item->barcode, $library->branchcode );
    ok( $doreturn, 'AddReturn still succeeds even though record_physical_receipt failed internally' );

    $module->unmock('update');

    my $order_item = Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } );
    ok( !$order_item->received, 'received was not stamped because the update failed' );

    $invoice->discard_changes;
    ok( !$invoice->closedate, 'Invoice was not closed because the failure happened before check_and_close ran' );

    $schema->storage->txn_rollback;
};

subtest 'check_and_close: aggregates across multiple active orders' => sub {
    plan tests => 4;

    $schema->storage->txn_begin;

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    my $order_a = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete' },
        }
    );
    my $order_b = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete' },
        }
    );

    my $item_a1 = $builder->build_sample_item;
    my $item_a2 = $builder->build_sample_item;
    my $item_b1 = $builder->build_sample_item;

    $builder->build(
        {
            source => 'AqordersItem',
            value  => { ordernumber => $order_a->{ordernumber}, itemnumber => $item_a1->itemnumber, received => undef },
        }
    );
    $builder->build(
        {
            source => 'AqordersItem',
            value  => { ordernumber => $order_a->{ordernumber}, itemnumber => $item_a2->itemnumber, received => undef },
        }
    );
    $builder->build(
        {
            source => 'AqordersItem',
            value  => { ordernumber => $order_b->{ordernumber}, itemnumber => $item_b1->itemnumber, received => undef },
        }
    );

    is( $invoice->check_and_close, 0, 'Invoice stays open: nothing received yet' );

    Koha::Acquisition::Order::Items->find( { itemnumber => $item_a1->itemnumber } )->update( { received => \'NOW()' } );
    is( $invoice->check_and_close, 0, 'Invoice stays open: order A still has an unreceived item' );

    Koha::Acquisition::Order::Items->find( { itemnumber => $item_a2->itemnumber } )->update( { received => \'NOW()' } );
    is( $invoice->check_and_close, 0, 'Invoice stays open: order B item still unreceived' );

    Koha::Acquisition::Order::Items->find( { itemnumber => $item_b1->itemnumber } )->update( { received => \'NOW()' } );
    is( $invoice->check_and_close, 1, 'Invoice closes once every item across both active orders is received' );

    $schema->storage->txn_rollback;
};

subtest 'check_and_close: EDIFACT processing errors keep invoice open' => sub {
    plan tests => 10;

    $schema->storage->txn_begin;

    # An invoice, from the EDIFACT message $message_id if given, with its one order
    # fully received, so that nothing but a processing error stands in the way of closing it
    my $received_invoice = sub {
        my ( $invoicenumber, $message_id ) = @_;
        my $invoice = $builder->build_object(
            {
                class => 'Koha::Acquisition::Invoices',
                value => { closedate => undef, invoicenumber => $invoicenumber, message_id => $message_id },
            }
        );
        my $order = $builder->build(
            {
                source => 'Aqorder',
                value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete' },
            }
        );
        $builder->build(
            {
                source => 'AqordersItem',
                value  => {
                    ordernumber => $order->{ordernumber},
                    itemnumber  => $builder->build_sample_item->itemnumber,
                    received    => '2026-01-01 10:00:00',
                },
            }
        );
        return $invoice;
    };

    # One message with an error for one of its invoices, and a message-level error
    # (no invoice number) in another
    my $message = $builder->build( { source => 'EdifactMessage' } );
    $schema->resultset('EdifactMessage')->find( $message->{id} )->add_to_edifact_errors(
        {
            invoicenumber => 'INV-ERR',
            section       => 'LIN+1',
            details       => 'Skipped invoice line 1: it refers to cancelled order 1'
        }
    );
    my $other_message = $builder->build( { source => 'EdifactMessage' } );
    $schema->resultset('EdifactMessage')->find( $other_message->{id} )->add_to_edifact_errors(
        {
            invoicenumber => undef,
            section       => 'UNB',
            details       => 'A problem with the whole file'
        }
    );

    my $with_error = $received_invoice->( 'INV-ERR', $message->{id} );
    is( $with_error->edifact_errors->count, 1, 'The invoice has its own error' );
    is( $with_error->check_and_close,       0, 'check_and_close returns 0 for an invoice with an EDIFACT error' );
    $with_error->discard_changes;
    ok( !$with_error->closedate, 'The invoice stays open' );

    my $without_error = $received_invoice->( 'INV-FINE', $message->{id} );
    is(
        $without_error->edifact_errors->count, 0,
        'An invoice in the same message has none of the other invoice\'s errors'
    );
    is( $without_error->check_and_close, 1, 'and is closed' );

    my $file_error = $received_invoice->( 'INV-FILE', $other_message->{id} );
    is( $file_error->edifact_errors->count, 1, 'An error for the whole file counts against each of its invoices' );
    is( $file_error->check_and_close,       0, 'and keeps the invoice open' );

    my $no_message = $received_invoice->( 'INV-MANUAL', undef );
    is( $no_message->edifact_errors->count, 0, 'An invoice that did not come from a message has no errors' );
    is( $no_message->check_and_close,       1, 'and is closed' );

    # Closing it by hand is still possible
    CloseInvoice( $with_error->invoiceid );
    $with_error->discard_changes;
    ok( $with_error->closedate, 'An invoice with an EDIFACT error can still be closed by hand' );

    $schema->storage->txn_rollback;
};

# A newly delivered item: on order, never issued, on an open invoice
sub build_on_order_item {
    my ( $library, $invoice ) = @_;

    my $item = $builder->build_sample_item( { library => $library->branchcode } );
    $item->notforloan(-1)->store;

    my $basket =
        $builder->build_object( { class => 'Koha::Acquisition::Baskets', value => { create_items => undef } } );
    my $order = $builder->build(
        {
            source => 'Aqorder',
            value  => { invoiceid => $invoice->invoiceid, orderstatus => 'complete', basketno => $basket->basketno },
        }
    );
    $builder->build(
        {
            source => 'AqordersItem',
            value  => { ordernumber => $order->{ordernumber}, itemnumber => $item->itemnumber, received => undef },
        }
    );

    return $item;
}

sub received_for {
    my ($item) = @_;
    return Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } )->received;
}

subtest 'First check-in of a never-issued item records receipt' => sub {
    plan tests => 3;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );
    my $item    = build_on_order_item( $library, $invoice );

    my ($doreturn) = AddReturn( $item->barcode, $library->branchcode );
    is( $doreturn, 0, 'AddReturn still reports that nothing was returned' );
    ok( received_for($item),                  'received is stamped' );
    ok( $invoice->discard_changes->closedate, 'Invoice is closed' );

    $schema->storage->txn_rollback;
};

subtest 'Never-issued lost item blocked by BlockReturnOfLostItems is not stamped' => sub {
    plan tests => 3;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    t::lib::Mocks::mock_preference( 'BlockReturnOfLostItems', 1 );

    my $item = build_on_order_item( $library, $invoice );
    $item->itemlost(1)->store;

    my ( undef, $messages ) = AddReturn( $item->barcode, $library->branchcode );
    ok( $messages->{NotIssued},                'Item is not checked out' );
    ok( !received_for($item),                  'received is not stamped' );
    ok( !$invoice->discard_changes->closedate, 'Invoice remains open' );

    $schema->storage->txn_rollback;
};

subtest 'Invoice closes only after the second never-issued item' => sub {
    plan tests => 3;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    my $first  = build_on_order_item( $library, $invoice );
    my $second = build_on_order_item( $library, $invoice );

    AddReturn( $first->barcode, $library->branchcode );
    ok( received_for($first),                  'First item is stamped' );
    ok( !$invoice->discard_changes->closedate, 'Invoice remains open' );

    AddReturn( $second->barcode, $library->branchcode );
    ok( $invoice->discard_changes->closedate, 'Invoice is closed' );

    $schema->storage->txn_rollback;
};

subtest 'Never-issued item is not stamped with the preference off' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 0 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    my $item = build_on_order_item( $library, $invoice );

    AddReturn( $item->barcode, $library->branchcode );
    ok( !received_for($item),                  'received is not stamped' );
    ok( !$invoice->discard_changes->closedate, 'Invoice remains open' );

    $schema->storage->txn_rollback;
};

subtest 'Second check-in does not overwrite received' => sub {
    plan tests => 1;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    my $item = build_on_order_item( $library, $invoice );

    AddReturn( $item->barcode, $library->branchcode );
    Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } )
        ->update( { received => '2026-01-01 10:00:00' } );

    AddReturn( $item->barcode, $library->branchcode );
    is( received_for($item), '2026-01-01 10:00:00', 'received is unchanged' );

    $schema->storage->txn_rollback;
};

subtest 'Failure in the receipt hook does not abort check-in' => sub {
    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'AcqCreateItem',              'ordering' );
    t::lib::Mocks::mock_preference( 'AutoCloseInvoicesOnCheckin', 1 );

    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    t::lib::Mocks::mock_userenv( { branchcode => $library->branchcode } );

    my $invoice = $builder->build_object( { class => 'Koha::Acquisition::Invoices', value => { closedate => undef } } );

    my $item = build_on_order_item( $library, $invoice );

    my $module = Test::MockModule->new('Koha::Acquisition::Order::Item');
    $module->mock( 'order', sub { die "Simulated DB failure\n"; } );

    my ( undef, $messages ) = eval { AddReturn( $item->barcode, $library->branchcode ) };
    is( $@, q{}, 'AddReturn does not die' );
    ok( $messages->{NotIssued}, 'Check-in completed' );

    $schema->storage->txn_rollback;
};
