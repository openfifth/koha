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

use Test::More tests => 13;
use Test::MockModule;
use Test::NoWarnings;

use Koha::Acquisition::Invoices;
use Koha::Acquisition::Order::Items;
use Koha::BackgroundJob::CloseCompletedInvoices;
use Koha::BackgroundJobs;
use Koha::Caches;
use Koha::Database;

use t::lib::Mocks;
use t::lib::Mocks::Logger;
use t::lib::TestBuilder;

my $schema  = Koha::Database->schema;
my $builder = t::lib::TestBuilder->new;
my $logger  = t::lib::Mocks::Logger->new;

# Every subtest starts with no open invoices, so that counts are predictable
sub setup {
    $schema->storage->txn_begin;

    Koha::Acquisition::Invoices->search( { closedate => undef } )->_resultset->update( { closedate => '2000-01-01' } );

    t::lib::Mocks::mock_preference( 'AcqCreateItem',          'ordering' );
    t::lib::Mocks::mock_preference( 'JobsNotificationMethod', 'polling' );
    t::lib::Mocks::mock_userenv( { number => $builder->build_object( { class => 'Koha::Patrons' } )->id } );
}

sub build_invoice {
    my (%values) = @_;
    return $builder->build_object(
        { class => 'Koha::Acquisition::Invoices', value => { closedate => undef, %values } } );
}

sub build_order {
    my ( $invoice, %args ) = @_;
    my $basket = $builder->build_object(
        { class => 'Koha::Acquisition::Baskets', value => { create_items => $args{create_items} } } );
    return $builder->build(
        {
            source => 'Aqorder',
            value  => {
                invoiceid   => $invoice ? $invoice->invoiceid : undef,
                orderstatus => $args{orderstatus} // 'complete',
                basketno    => $basket->basketno,
            },
        }
    );
}

sub build_order_item {
    my ( $order, %args ) = @_;
    my $item = $builder->build_sample_item;
    $item->notforloan( $args{notforloan} // 0 )->store;
    $builder->build(
        {
            source => 'AqordersItem',
            value  => {
                ordernumber => $order->{ordernumber},
                itemnumber  => $item->itemnumber,
                received    => $args{received},
            },
        }
    );
    return $item;
}

sub add_checkout {
    my ( $item, $source, $issuedate ) = @_;
    $builder->build( { source => $source, value => { itemnumber => $item->itemnumber, issuedate => $issuedate } } );
}

sub received_for {
    my ($item) = @_;
    return Koha::Acquisition::Order::Items->find( { itemnumber => $item->itemnumber } )->received;
}

sub run_job {
    my (%args) = @_;
    my $job_id = Koha::BackgroundJob::CloseCompletedInvoices->new->enqueue( \%args );
    Koha::BackgroundJobs->find($job_id)->process;
    return Koha::BackgroundJobs->find($job_id)->decoded_data->{report};
}

sub is_now {
    my ( $datetime, $message ) = @_;
    my ($recent) =
        $schema->storage->dbh->selectrow_array( 'SELECT ABS(TIMESTAMPDIFF(SECOND, ?, NOW())) < 60', undef, $datetime );
    ok( $recent, $message );
}

subtest 'Unticked: nothing is stamped' => sub {
    plan tests => 3;
    setup();

    my $invoice = build_invoice;
    my $item    = build_order_item( build_order($invoice) );
    add_checkout( $item, 'OldIssue', '2025-03-01 09:00:00' );

    my $report = run_job();
    ok( !received_for($item),                  'received is not stamped' );
    ok( !$invoice->discard_changes->closedate, 'Invoice remains open' );
    ok( !exists $report->{items_stamped},      'Report is unchanged' );

    $schema->storage->txn_rollback;
};

subtest 'Checkouts: stamped with the earliest checkout date' => sub {
    plan tests => 3;
    setup();

    my $invoice = build_invoice;
    my $order   = build_order($invoice);

    # Negative notforloan shows that a checkout is evidence enough
    my $past = build_order_item( $order, notforloan => -1 );
    add_checkout( $past, 'OldIssue', '2025-03-01 09:00:00' );
    add_checkout( $past, 'OldIssue', '2024-02-01 09:00:00' );
    add_checkout( $past, 'Issue',    '2026-01-01 09:00:00' );
    my $current = build_order_item($order);
    add_checkout( $current, 'Issue', '2026-05-01 09:00:00' );

    run_job( include_arrived => 1 );
    is( received_for($past),    '2024-02-01 09:00:00', 'Earliest of past and current checkouts' );
    is( received_for($current), '2026-05-01 09:00:00', 'Current checkout' );
    ok( $invoice->discard_changes->closedate, 'Invoice is closed' );

    $schema->storage->txn_rollback;
};

subtest 'Available item never checked out: stamped with the run time' => sub {
    plan tests => 3;
    setup();

    my $invoice = build_invoice;
    my $order   = build_order($invoice);
    my $item    = build_order_item($order);
    my $higher  = build_order_item( $order, notforloan => 1 );

    run_job( include_arrived => 1 );
    is_now( received_for($item),   'notforloan 0 is stamped with the run time' );
    is_now( received_for($higher), 'Positive notforloan is stamped too' );
    ok( $invoice->discard_changes->closedate, 'Invoice is closed' );

    $schema->storage->txn_rollback;
};

subtest 'Item still on order is not stamped' => sub {
    plan tests => 2;
    setup();

    my $invoice = build_invoice;
    my $item    = build_order_item( build_order($invoice), notforloan => -1 );

    run_job( include_arrived => 1 );
    ok( !received_for($item),                  'received is not stamped' );
    ok( !$invoice->discard_changes->closedate, 'Invoice remains open' );

    $schema->storage->txn_rollback;
};

subtest 'Cancelled order, closed invoice, no invoice or wrong policy: not stamped' => sub {
    plan tests => 5;
    setup();

    my $cancelled = build_order_item( build_order( build_invoice, orderstatus => 'cancelled' ) );
    my $closed    = build_order_item( build_order( build_invoice( closedate => '2025-01-01' ) ) );
    my $none      = build_order_item( build_order(undef) );
    my $receiving = build_order_item( build_order( build_invoice, create_items => 'receiving' ) );

    t::lib::Mocks::mock_preference( 'AcqCreateItem', 'receiving' );
    my $explicit = build_order_item( build_order( build_invoice, create_items => 'ordering' ) );

    run_job( include_arrived => 1 );
    ok( !received_for($cancelled), 'Cancelled order' );
    ok( !received_for($closed),    'Closed invoice' );
    ok( !received_for($none),      'No invoice' );
    ok( !received_for($receiving), 'Basket creates items on receiving' );
    ok( received_for($explicit),   'Basket policy overrides the system preference' );

    $schema->storage->txn_rollback;
};

subtest 'Existing received value is not overwritten' => sub {
    plan tests => 1;
    setup();

    my $item = build_order_item( build_order(build_invoice), received => '2023-01-01 10:00:00' );
    add_checkout( $item, 'OldIssue', '2020-01-01 09:00:00' );

    run_job( include_arrived => 1 );
    is( received_for($item), '2023-01-01 10:00:00', 'received is unchanged' );

    $schema->storage->txn_rollback;
};

subtest 'Preview counts what would happen and writes nothing' => sub {
    plan tests => 4;
    setup();

    # Would close: one item of each kind of evidence, one already received
    my $invoice     = build_invoice;
    my $order       = build_order($invoice);
    my $checked_out = build_order_item($order);
    add_checkout( $checked_out, 'OldIssue', '2025-03-01 09:00:00' );
    my $available = build_order_item($order);
    build_order_item( $order, received => '2023-01-01 10:00:00' );

    # Would stay open, although one of its items would be stamped
    my $partial       = build_order(build_invoice);
    my $partial_stamp = build_order_item($partial);
    build_order_item( $partial, notforloan => -1 );

    # Would close without the checkbox too
    build_order_item( build_order(build_invoice), received => '2023-01-01 10:00:00' );

    # No items at all: never closes
    build_order(build_invoice);

    my $preview = Koha::BackgroundJob::CloseCompletedInvoices->preview;
    is_deeply( $preview->{items_stamped}, { checkout => 1, status => 2 }, 'Items to stamp' );
    is( $preview->{invoices_closed}, 2, 'Invoices to close' );
    ok( !received_for($available),             'Nothing stamped' );
    ok( !$invoice->discard_changes->closedate, 'Nothing closed' );

    $schema->storage->txn_rollback;
};

subtest 'Report counts stamps by evidence and the alert cache is cleared' => sub {
    plan tests => 4;
    setup();
    t::lib::Mocks::mock_preference( 'AutoCloseInvoiceAlertDays', 30 );
    my $cache = Koha::Caches->get_instance;
    $cache->set_in_cache( 'overdue_invoice_count_30', 5 );

    my $order       = build_order(build_invoice);
    my $checked_out = build_order_item($order);
    add_checkout( $checked_out, 'OldIssue', '2025-03-01 09:00:00' );
    build_order_item($order);

    my $report = run_job( include_arrived => 1 );
    is_deeply( $report->{items_stamped}, { checkout => 1, status => 1 }, 'Stamps split by evidence' );
    is( $report->{items_failed},                            0,     'No failures' );
    is( $report->{total_closed},                            1,     'Invoice closed' );
    is( $cache->get_from_cache('overdue_invoice_count_30'), undef, 'Cached alert count cleared' );

    $schema->storage->txn_rollback;
};

subtest 'Running twice changes nothing the second time' => sub {
    plan tests => 4;
    setup();

    my $invoice = build_invoice;
    my $item    = build_order_item( build_order($invoice) );

    run_job( include_arrived => 1 );
    my $received  = received_for($item);
    my $closedate = $invoice->discard_changes->closedate;

    my $report = run_job( include_arrived => 1 );
    is_deeply( $report->{items_stamped}, { checkout => 0, status => 0 }, 'Nothing stamped' );
    is( $report->{total_closed},              0,          'Nothing closed' );
    is( received_for($item),                  $received,  'received unchanged' );
    is( $invoice->discard_changes->closedate, $closedate, 'closedate unchanged' );

    $schema->storage->txn_rollback;
};

subtest 'One failed item does not stop the job' => sub {
    plan tests => 4;
    setup();

    my $bad_invoice  = build_invoice;
    my $bad          = build_order_item( build_order($bad_invoice) );
    my $good_invoice = build_invoice;
    my $good         = build_order_item( build_order($good_invoice) );

    my $bad_id   = $bad->itemnumber;
    my $module   = Test::MockModule->new('Koha::Acquisition::Order::Item');
    my $original = Koha::Acquisition::Order::Item->can('update');
    $module->mock(
        'update',
        sub {
            die "Simulated DB failure\n" if $_[0]->itemnumber == $bad_id;
            return $original->(@_);
        }
    );

    $logger->clear;
    my $report = run_job( include_arrived => 1 );
    is( $report->{items_failed}, 1, 'Failure is counted' );
    ok( received_for($good),                       'Other item stamped' );
    ok( $good_invoice->discard_changes->closedate, 'Other invoice closed' );
    $logger->warn_like( qr/Failed to stamp item $bad_id: Simulated DB failure/, 'Failure is logged' );

    $schema->storage->txn_rollback;
};

subtest 'Items are processed in batches' => sub {
    plan tests => 2;
    setup();

    my $module = Test::MockModule->new('Koha::BackgroundJob::CloseCompletedInvoices');
    $module->mock( 'batch_size', sub { 2 } );

    my $invoice = build_invoice;
    my $order   = build_order($invoice);
    build_order_item($order) for 1 .. 5;

    my $report = run_job( include_arrived => 1 );
    is( $report->{items_stamped}->{status}, 5, 'All batches processed' );
    ok( $invoice->discard_changes->closedate, 'Invoice closed' );

    $schema->storage->txn_rollback;
};

subtest 'Invoices with EDIFACT errors are not counted or closed' => sub {
    plan tests => 3;
    setup();

    my $message = $builder->build( { source => 'EdifactMessage' } );
    $schema->resultset('EdifactMessage')
        ->find( $message->{id} )
        ->add_to_edifact_errors( { invoicenumber => 'INV-ERR', section => 'LIN+1', details => 'Skipped line' } );

    # One invoice of the message has an error, the other does not
    my $with_error    = build_invoice( invoicenumber => 'INV-ERR',  message_id => $message->{id} );
    my $without_error = build_invoice( invoicenumber => 'INV-FINE', message_id => $message->{id} );
    build_order_item( build_order($with_error) );
    build_order_item( build_order($without_error) );

    is( Koha::BackgroundJob::CloseCompletedInvoices->preview->{invoices_closed}, 1, 'Preview leaves it out' );
    my $report = run_job( include_arrived => 1 );
    is( $report->{total_closed}, 1, 'The job closes the other one only' );
    ok( !$with_error->discard_changes->closedate, 'Invoice with an error stays open' );

    $schema->storage->txn_rollback;
};
