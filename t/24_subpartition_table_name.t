use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Ora2Pg;

# The PARTITION export must create the subpartition tables under the names that
# the data export writes to.

my ($ddl, @targets);
{
	no warnings 'redefine';
	*Ora2Pg::dump = sub { $ddl .= $_[1] if (!$_[2]) };
	*Ora2Pg::_set_file_header = sub { return '' };
	*Ora2Pg::_dump_table = sub {
		my ($self, $dirprefix, $sql_header, $table, $part_name, $is_subpart, $tbpart_name, $sub_tb_name) = @_;
		push(@targets, $self->quote_object_name($sub_tb_name || $tbpart_name));
		return 0;
	};
}

sub new_export
{
	my ($table, %args) = @_;

	open(my $fhlog, '>', \my $log) or die $!;
	my $info = [ { type => 'LIST', value => 1, column => 'C', colpos => 1, owner => '' } ];
	return bless { debug => 0, quiet => 1, fhlog => $fhlog, pg_supports_partition => 1, pg_version => 16, force_owner => '',
		parallel_tables => 1, jobs => 1, output => 'out.sql', schema => 'S', client_encoding => 'UTF8',
		tables => { $table => { field_name => [], column_info => { C => [ 'C', 'NUMBER', 22, 'N', '', 10, 0, 0, '', '', '', 1 ] } } },
		partitions => { $table => { 1 => { name => 'P1', info => $info }, 2 => { name => 'P2', info => $info } } },
		subpartitions => { $table => { P1 => { 1 => { name => 'P1A', info => $info }, 2 => { name => 'P1B', info => $info } } } },
		subpartitions_list => { lc($table) => { p1 => { type => 'LIST', count => 2, columns => [ 'C2' ] } } }, %args }, 'Ora2Pg';
}

# Returns the created partition tables with their parent, and the tables that receive the data
sub names
{
	my @args = @_;

	($ddl, @targets) = ('');
	no warnings 'uninitialized';
	new_export(@args, type => 'PARTITION')->export_partition();
	new_export(@args, type => 'COPY')->_export_table_data($args[0], undef, undef, undef, undef, '', '');
	return ({ $ddl =~ /CREATE TABLE (\S+) PARTITION OF (\S+)/g }, [ sort @targets ]);
}

my ($created, $targets) = names('T');
is_deeply($created, { p1 => 't', p1a => 'p1', p1b => 'p1', p2 => 't' }, 'subpartition tables keep their name, like partition tables');
is_deeply($targets, [ 'p1a', 'p1b', 'p2' ], 'the data export writes to these tables');

($created, $targets) = names('T', rename_partition => 1);
is_deeply($created, { t_part1 => 't', t_part1_subpart1 => 't_part1', t_part1_subpart2 => 't_part1', t_part2 => 't' }, 'names with RENAME_PARTITION');
is_deeply($targets, [ 't_part1_subpart1', 't_part1_subpart2', 't_part2' ], 'the data export writes to these tables');

($created) = names('APP.T', export_schema => 1, schema => '');
is_deeply($created, { 'app.p1' => 'app.t', 'app.p1a' => 'app.p1', 'app.p1b' => 'app.p1', 'app.p2' => 'app.t' },
	'export of all schemas: subpartition tables are created in the schema of their table');

done_testing;
