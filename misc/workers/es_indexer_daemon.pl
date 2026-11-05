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

=head1 NAME

es_indexer_daemon.pl - Worker script that will process background Elasticsearch jobs

=head1 SYNOPSIS

./es_indexer_daemon.pl --batch_size=X

Options:

   -b --batch_size          how many jobs to commit (default: 10)
   --help                   brief help message

=head1 OPTIONS

=over 8

=item B<--help>

Print a brief help message and exits.

=item B<--batch_size>

How many jobs to commit per batch. Defaults to 10, will commit after .1 seconds if no more jobs incoming.

=back

=head1 DESCRIPTION

This script will connect to the Stomp server (RabbitMQ) and subscribe to the Elasticsearch queue, processing batches every second.
If a Stomp server is not active it will poll the database every 10s for new jobs in the Elasticsearch queue
and process them in batches every second.

=cut

use Modern::Perl;
use JSON qw( decode_json );
use Try::Tiny;
use Pod::Usage;
use Getopt::Long;
use List::MoreUtils qw( natatime );
use Time::HiRes;
use Scalar::Util qw( blessed );

use C4::Context;
use Koha::Logger;
use Koha::BackgroundJobs;
use Koha::Caches;
use Koha::SearchEngine;
use Koha::SearchEngine::Indexer;

my $help;
my $batch_size = 10;

my $not_found_retries = {};
my $max_retries       = $ENV{MAX_RETRIES} || 10;

# While Elasticsearch is unreachable a batch is retried instead of being marked failed
my $es_retry_delay    = $ENV{ES_RETRY_DELAY}    || 10;      # seconds between attempts
my $es_retry_max_wait = $ENV{ES_RETRY_MAX_WAIT} || 3600;    # seconds before the jobs are marked failed

GetOptions(
    'h|help'         => \$help,
    'b|batch_size=s' => \$batch_size
) || pod2usage(1);

pod2usage(0) if $help;

warn "Not using Elasticsearch" unless C4::Context->preference('SearchEngine') eq 'Elasticsearch';

my $logger = Koha::Logger->get( { interface => 'worker' } );

my $notification_method = C4::Context->preference('JobsNotificationMethod') // 'STOMP';

my ( $conn, $error );
if ( $notification_method eq 'STOMP' ) {
    try {
        $conn = Koha::BackgroundJob->connect;
    } catch {
        $error = sprintf "Cannot connect to the message broker, the jobs will be processed anyway (%s)", $_;
    };
    $error ||= "Cannot connect to the message broker, the jobs will be processed anyway" unless $conn;
    warn $error if $error;
}

if ($conn) {

    # FIXME cf note in Koha::BackgroundJob about $namespace
    my $namespace = C4::Context->config('memcached_namespace');
    $conn->subscribe(
        {
            destination      => sprintf( "/queue/%s-%s", $namespace, 'elastic_index' ),
            ack              => 'client',
            'prefetch-count' => 1,
        }
    );
}
my $biblio_indexer = Koha::SearchEngine::Indexer->new( { index => $Koha::SearchEngine::BIBLIOS_INDEX } );
my $auth_indexer   = Koha::SearchEngine::Indexer->new( { index => $Koha::SearchEngine::AUTHORITIES_INDEX } );
my $config         = $biblio_indexer->get_elasticsearch_params;
my $at_a_time      = $config->{chunk_size} // 5000;

my @jobs = ();

while (1) {

    if ($conn) {
        my $frame = $conn->receive_frame;
        if ( !defined $frame ) {

            # maybe log connection problems
            next;    # will reconnect automatically
        }

        my $args = try {
            my $command      = $frame->command;
            my $body         = $frame->body;
            my $content_type = $frame->content_type;
            if ( $command && $command eq 'MESSAGE' ) {
                if ( $content_type && $content_type eq 'application/json' ) {
                    decode_json($body);    # TODO Should this be from_json? Check utf8 flag.
                } else {

                    #TODO: This is a fallback for older enqueued messages which are missing the content-type header
                    #TODO: Please replace this decode with a die in the future once content-type is well established
                    decode_json($body);    # TODO Should this be from_json? Check utf8 flag.
                }
            } elsif ( $command && $command eq 'ERROR' ) {

                #Known errors:
                #You must log in using CONNECT first
                #"NACK" must include a valid "message-id" header
                Koha::Logger->get( { interface => 'worker' } )
                    ->warn( sprintf "Shutting down after receiving ERROR frame:\n%s\n", $frame->as_string );
                exit 1;
            }
        } catch {
            Koha::Logger->get( { interface => 'worker' } )->warn( sprintf "Frame not processed - %s", $_ );
            return;
        };

        unless ($args) {
            Koha::Logger->get( { interface => 'worker' } )
                ->warn( sprintf "Frame does not have correct args, ignoring it" );
            $conn->nack( { frame => $frame, requeue => 'false' } );
            next;
        }

        # Flush L1 cache so syspref changes are picked up without restarting the daemon
        Koha::Caches->flush_L1_caches();

        my $job = Koha::BackgroundJobs->find( $args->{job_id} );

        if ( $job && $job->status ne 'new' ) {
            Koha::Logger->get( { interface => 'worker' } )
                ->warn( sprintf "Job %s has wrong status %s", $args->{job_id}, $job->status );

            # nack without requeue, we do not want to process this frame again
            $conn->nack( { frame => $frame, requeue => 'false' } );
            next;
        }

        unless ($job) {
            $not_found_retries->{ $args->{job_id} } //= 0;
            if ( ++$not_found_retries->{ $args->{job_id} } >= $max_retries ) {
                Koha::Logger->get( { interface => 'worker' } )
                    ->warn( sprintf "Job %s not found, no more retry", $args->{job_id} );

                # nack without requeue, we do not want to process this frame again
                $conn->nack( { frame => $frame, requeue => 'false' } );
                next;
            }

            Koha::Logger->get( { interface => 'worker' } )
                ->debug( sprintf "Job %s not found, will retry later", $args->{job_id} );

            # nack to force requeue
            $conn->nack( { frame => $frame, requeue => 'true' } );
            Time::HiRes::sleep(0.5);
            next;
        }
        $conn->ack( { frame => $frame } );

        push @jobs, $job;
        if ( @jobs >= $batch_size || !$conn->can_read( { timeout => '0.1' } ) ) {
            commit(@jobs);
            @jobs = ();
        }

    } else {

        # Flush L1 cache so syspref changes are picked up without restarting the daemon
        Koha::Caches->flush_L1_caches();

        @jobs = Koha::BackgroundJobs->search(
            { status => 'new', queue => 'elastic_index' },
            { rows   => $batch_size }
        )->as_list;
        commit(@jobs);
        @jobs = ();
        sleep 10;
    }

}
$conn->disconnect;

# True when the error means Elasticsearch could not be reached (worth retrying), false for real indexing errors.
# update_index() rethrows every Search::Elasticsearch error as a Koha::Exceptions::Elasticsearch::BadResponse with the
# original error class in ->type and its message in ->details. HTTP::Tiny reports every transport failure with the
# pseudo status 599; the reset of an open connection ("SSL write error") is classified as type Request, so the status
# in the message is checked as well (real Elasticsearch request errors have status 400).
sub is_connection_error {
    my ($error) = @_;
    return 0 unless blessed($error);
    return 1 if ref($error) eq 'Search::Elasticsearch::Error::NoNodes';
    return 0 unless $error->isa('Koha::Exceptions::Elasticsearch::BadResponse');
    return 1 if ( $error->type // '' ) =~ /^(?:NoNodes|Timeout|Cxn|Unavailable)$/;
    return ( $error->details // '' ) =~ /\]-\[599\]/ ? 1 : 0;
}

# Index the records, returns ( $index_ok, $no_nodes ). $no_nodes is true when Elasticsearch could not be reached.
sub index_batch {
    my ( $auth_records, $bib_records ) = @_;

    my $index_ok = 1;
    my $no_nodes = 0;

    if (@$auth_records) {
        my $auth_chunks = natatime $at_a_time, @$auth_records;
        while ( !$no_nodes && ( my @auth_chunk = $auth_chunks->() ) ) {
            try {
                $auth_indexer->update_index( \@auth_chunk );
            } catch {
                $logger->warn( sprintf "Update of elastic index failed with: %s", $_ );
                if ( is_connection_error($_) ) {
                    $no_nodes = 1;
                    $auth_indexer =
                        Koha::SearchEngine::Indexer->new( { index => $Koha::SearchEngine::AUTHORITIES_INDEX } );
                } else {
                    $index_ok = 0;
                }
            };
        }
    }
    if ( !$no_nodes && @$bib_records ) {
        my $biblio_chunks = natatime $at_a_time, @$bib_records;
        while ( !$no_nodes && ( my @bib_chunk = $biblio_chunks->() ) ) {
            try {
                $biblio_indexer->update_index( \@bib_chunk );
            } catch {
                $logger->warn( sprintf "Update of elastic index failed with: %s", $_ );
                if ( is_connection_error($_) ) {
                    $no_nodes = 1;
                    $biblio_indexer =
                        Koha::SearchEngine::Indexer->new( { index => $Koha::SearchEngine::BIBLIOS_INDEX } );
                } else {
                    $index_ok = 0;
                }
            };
        }
    }

    return ( $index_ok, $no_nodes );
}

sub commit {
    my (@jobs) = @_;

    return unless @jobs;

    my @bib_records;
    my @auth_records;

    my $jobs = Koha::BackgroundJobs->search( { id => [ map { $_->id } @jobs ] } );

    # Start
    $jobs->update(
        {
            progress   => 0,
            status     => 'started',
            started_on => \'NOW()',
        }
    );

    for my $job (@jobs) {
        my $args = try {
            $job->json->decode( $job->data );
        } catch {
            $logger->warn( sprintf "Cannot decode data for job id=%s", $job->id );
            $job->status('failed')->store;
            return;
        };
        next unless $args;
        if ( $args->{record_server} eq 'biblioserver' ) {
            push @bib_records, @{ $args->{record_ids} };
        } else {
            push @auth_records, @{ $args->{record_ids} };
        }
    }

    my ( $index_ok, $no_nodes ) = index_batch( \@auth_records, \@bib_records );

    if ($no_nodes) {

        # Elasticsearch is unreachable. Handing the jobs back to the queue does not help: with STOMP the message is
        # already acknowledged, and with polling the worker slot would just spin. Keep the batch here and retry
        # until Elasticsearch answers; after $es_retry_max_wait the jobs are marked failed like any indexing error.
        my $waited_since = time;
        my $attempt      = 0;
        my $parent_pid   = getppid();
        my $on_signal    = sub {
            $logger->warn( sprintf "Stopping while waiting for Elasticsearch, marking %s job(s) failed", scalar @jobs );
            $jobs->update( { progress => 1, status => 'failed', ended_on => \'NOW()' } );
            exit 0;
        };
        local $SIG{TERM} = $on_signal;
        local $SIG{INT}  = $on_signal;

        while ($no_nodes) {

            # A stop that only signals the parent leaves this worker orphaned, do not keep waiting for an hour
            $on_signal->() if getppid() != $parent_pid;

            if ( time - $waited_since >= $es_retry_max_wait ) {
                $logger->warn(
                    sprintf "Elasticsearch still unavailable after %ss, giving up on %s job(s)",
                    $es_retry_max_wait, scalar @jobs
                );
                $index_ok = 0;
                last;
            }
            $logger->warn(
                sprintf "Elasticsearch unavailable, retrying %s job(s) every %ss (waiting %ss)",
                scalar @jobs, $es_retry_delay, time - $waited_since
            ) if $attempt++ % 6 == 0;
            sleep $es_retry_delay;
            ( $index_ok, $no_nodes ) = index_batch( \@auth_records, \@bib_records );
        }
        $logger->warn(
            sprintf "Elasticsearch reachable again, %s job(s) indexed after %ss", scalar @jobs,
            time - $waited_since
        ) unless $no_nodes;
    }

    # Finish
    $jobs->update(
        {
            progress => 1,
            status   => $index_ok ? 'finished' : 'failed',
            ended_on => \'NOW()',
        }
    );
}
