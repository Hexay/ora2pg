use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Ora2Pg;

# An error while the rows of a table are fetched must not look like the end of
# the data, and an export process that fails must make the whole export fail.

{
	# Minimal database and statement handle: 'rows' rows, then the error if any
	package FakeHandle;
	sub new { my ($class, %args) = @_; return bless { err => undef, errstr => undef, %args }, $class }
	sub do { return 1 }
	sub prepare { return $_[0]->{sth} }
	sub execute { return 1 }
	sub finish { return 1 }
	sub disconnect { return 1 }
	sub ora_lob_chunk_size { return 8 }
	sub ora_lob_read { return $_[2] > length($_[1]) ? '' : substr($_[1], $_[2] - 1, $_[3]) }
	sub err { return $_[0]->{err} }
	sub errstr { return $_[0]->{errstr} }
	sub fetchrow_array
	{
		my $self = shift;
		return ($self->{rows}--, 'text') if ($self->{rows} > 0);
		($self->{err}, $self->{errstr}) = @{$self->{failure}} if ($self->{failure});
		return;
	}
	sub fetchall_arrayref
	{
		my ($self, $slice, $max) = @_;
		return undef if ($self->{ended});
		my @rows = ();
		while (@rows < $max)
		{
			my @row = $self->fetchrow_array();
			$self->{ended} = 1, last if (!@row);
			push(@rows, \@row);
		}
		# like DBI: rows that were read before the error are returned
		return (@rows || $self->{err}) ? \@rows : undef;
	}
}

my $log = '';
my $dumped = 0;
{
	no warnings 'redefine';
	*Ora2Pg::_dump_to_pg = sub { $dumped += scalar(@{$_[2]}) };
}

sub new_export
{
	my %args = @_;

	$log = '';
	$dumped = 0;
	open(my $fhlog, '>', \$log) or die $!;
	return bless { debug => 0, quiet => 1, type => 'COPY', jobs => 1, oracle_copies => 1, parallel_tables => 1,
		data_limit => 10, longreadlen => 1024, child_count => 0, fhlog => $fhlog, %args }, 'Ora2Pg';
}

sub extract
{
	my ($type, $lob_locator, %sth) = @_;

	my $o = new_export(use_lob_locator => $lob_locator);
	$o->{dbh} = FakeHandle->new(errstr => '', sth => FakeHandle->new(%sth));
	no warnings;
	return eval { $o->_extract_data('SELECT', 'T1', [], [], '', [], [ 'integer', 'text' ], '', [ 'NUMBER', $type ]) };
}

my @ora1555 = (1555, 'ORA-01555: snapshot too old');

foreach my $path ([ 'VARCHAR2', 0, 'rows by chunk' ], [ 'NCLOB', 1, 'rows with LOB locators' ])
{
	my ($type, $lob_locator, $name) = @$path;

	foreach my $rows (0, 5, 10, 25)
	{
		my $total = extract($type, $lob_locator, rows => $rows);
		is($@, '', "$name: $rows rows are exported");
		is($dumped, $rows, "$name: $rows rows are written");

		extract($type, $lob_locator, rows => $rows, failure => \@ora1555);
		like($@, qr/^Aborting export/, "$name: error after $rows rows aborts the export");
		like($log, qr/^FATAL: .*T1: ORA-01555/m, "$name: error after $rows rows is logged");
	}

	# err() is 0 for a warning, errstr() is set anyway
	extract($type, $lob_locator, rows => 15, failure => [ 0, 'ORA-24347: Warning' ]);
	is($@, '', "$name: a warning is not an error");
	is($dumped, 15, "$name: a warning does not lose rows");
}

sub run_children
{
	my @subs = @_;

	my $o = new_export();
	Ora2Pg::spawn($_, 'T1') foreach (@subs);
	while ((my $kid = wait()) > 0) {
		$o->child_ended($kid, $?);
	}
	eval { $o->check_failed_children() };
	$Ora2Pg::FAILED_CHILDREN = 0;
	return $@;
}

is(run_children(sub { return 0 }, sub { return 5 }), '', 'the number of rows returned by a process is not an error');
like(run_children(sub { return 0 }, sub { exit 3 }), qr/^Aborting export/, 'exit code of a process aborts the export');
like($log, qr/ERROR: .* for table T1 failed with exit code 3/, 'exit code is logged');
like(run_children(sub { kill('KILL', $$) }), qr/^Aborting export/, 'killed process aborts the export');
like($log, qr/failed with signal 9/, 'signal is logged');

done_testing();
