use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Ora2Pg;

# An output file that can not be written completely must abort the export.
plan skip_all => 'needs /dev/full' if (!-c '/dev/full');

my $dir = tempdir(CLEANUP => 1);
my $log = '';

sub new_export
{
	my %args = @_;

	$log = '';
	open(my $fhlog, '>', \$log) or die $!;
	return bless { debug => 0, type => 'COPY', jobs => 1, oracle_copies => 1, binmode => '', nls_lang => '', compress => '',
		output => 'out.sql', bzip2 => 'bzip2', fhlog => $fhlog, %args }, 'Ora2Pg';
}

# 10 bytes stay in the buffer until close(). With more, print() writes, but the
# :encoding() layer hides the error.
foreach my $size (10, 100_000)
{
	foreach my $method (qw(open_export_file append_export_file))
	{
		my $o = new_export();
		my $fh = $o->$method("$dir/$method.$size", 1);
		eval { $o->dump('x' x $size, $fh); $o->close_export_file($fh); };
		is($@, '', "$method: $size bytes are written");
		is(-s "$dir/$method.$size", $size, "$method: $size bytes are in the file");
		eval { $o->close_export_file($fh) };
		is($@, '', "$method: file can be closed twice");

		$fh = $o->$method('/dev/full', 1);
		eval { $o->dump('x' x $size, $fh); $o->close_export_file($fh); };
		like($@, qr/^Aborting export/, "$method: $size bytes to a full disk abort the export");
		like($log, qr/^FATAL: can't write .*output file: \S/m, "$method: error is logged");
	}
}

# bzip2 is a pipe: the failure is only known from the exit status of the command
foreach my $status (0, 1)
{
	my $o = new_export(output => 'out.sql.bz2', compress => 'Bzip2');
	my $fh = IO::File->new();
	$fh->open("|cat >/dev/null; exit $status") or die $!;
	eval { $o->close_export_file($fh) };
	is($@ ? 1 : 0, $status, "exit status $status of the compression command");
}

SKIP: {
	skip('needs Compress::Zlib', 2) if (!eval('use Compress::Zlib; 1'));

	foreach my $file ("$dir/out.sql.gz", '/dev/full')
	{
		my $o = new_export(output => 'out.sql.gz', compress => 'Zlib');
		my $gz = Compress::Zlib::gzopen($file, 'wb');
		eval { $o->dump("data\n", $gz); $o->close_export_file($gz); };
		is($@ ? 1 : 0, $file eq '/dev/full' ? 1 : 0, "gzip to $file");
	}
}

done_testing();
