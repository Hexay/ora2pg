use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Ora2Pg;

# With PARALLEL_TABLES each row of a subpartitioned table must be exported once:
# with its subpartition, and not again with the partition.

{
	package FakeHandle;
	sub new { return bless {}, shift }
	sub disconnect { return 1 }
}

my $dir = tempdir(CLEANUP => 1);

{
	no warnings 'redefine';
	*Ora2Pg::_db_connection = sub { return FakeHandle->new() };
	*Ora2Pg::_column_attributes = sub { return () };
	*Ora2Pg::dump = sub { };
	# P1 has a default subpartition, P2 has only this one, P3 has no default one
	*Ora2Pg::_partitions = sub {
		my $self = shift;
		$self->{partitions}{T} = { 1 => { name => 'P1' }, 2 => { name => 'P2' }, 3 => { name => 'P3' } };
		$self->{partitions_default}{T} = { name => 'PDEF' };
		$self->{subpartitions}{T} = { P1 => { 1 => { name => 'P1A' }, 2 => { name => 'P1B' } }, P3 => { 1 => { name => 'P3A' } } };
		$self->{subpartitions_default}{T} = { P1 => { name => 'P1DEF' }, P2 => { name => 'P2DEF' } };
	};
	# This runs in the child processes
	*Ora2Pg::_export_table_data = sub {
		my ($self, $table, $part_name, $subpart, $pos, $p) = @_;
		open(my $fh, '>>', "$dir/jobs") or die $!;
		syswrite($fh, join('/', $table, map { defined $_ ? $_ : '-' } $part_name, $subpart, $pos, $p) . "\n");
		close($fh);
		return 0;
	};
}

sub exported
{
	my @allow = @_;

	unlink("$dir/jobs");
	open(my $fhlog, '>', "$dir/log") or die $!;
	my $o = bless { type => 'COPY', debug => 0, quiet => 1, jobs => 1, oracle_copies => 1, parallel_tables => 2, fhlog => $fhlog,
		output_dir => $dir, output => 'out.sql', file_per_table => 1, oracle_dsn => '', no_start_scn => 1, disable_sequence => 1, pg_dsn => '',
		psql_relative_path => '', global_where => '', bfile_found => '', data_export_order => 'name', schema => 'S',
		tables => { T => { table_info => { num_rows => 1 } } } }, 'Ora2Pg';
	$o->{allow_partition} = \@allow if (@allow);
	{
		no warnings 'uninitialized';
		$o->_get_sql_statements();
	}
	open(my $fh, '<', "$dir/jobs") or return [];
	chomp(my @jobs = <$fh>);
	return [ sort @jobs ];
}

is_deeply(exported(), [ sort qw(T/P1/P1A/1/1 T/P1/P1B/1/2 T/P1/P1DEF/1/default T/P2/-/2/- T/P3/P3A/3/1 T/PDEF/-/default/-) ],
	'subpartitions, the default one and partitions without subpartitions are exported once');
is_deeply(exported('P1', 'P1A'), [ 'T/P1/P1A/1/1' ], 'ALLOW_PARTITION with a subpartition: only this one');
is_deeply(exported('P1'), [ 'T/P1/-/1/-' ], 'ALLOW_PARTITION with a partition only: the whole partition, as before');

done_testing;
