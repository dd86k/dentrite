#!/usr/bin/env perl
# Writes core/source/dentrite/biditables.d from the Unicode data that comes with Perl. Run from the repo root.
use strict;
use warnings;
use Unicode::UCD qw(prop_invmap);

# Order of BidiClass in bidi.d.
my @names = qw(L R AL EN ES ET AN CS NSM BN B S WS ON LRE LRO RLE RLO PDF LRI RLI FSI PDI);
my %number;
@number{@names} = 0 .. $#names;

# Array literal of hex numbers, `$per` a line.
sub rows
{
    my ($per, @v) = @_;
    my $s = '';
    while (my @row = splice(@v, 0, $per))
    {
        $s .= '    ' . join(', ', map { sprintf('0x%x', $_) } @row) . ",\n";
    }
    return $s;
}

my ($from, $class) = prop_invmap('Bidi_Class');
my @packed;
my $last = -1;
for my $i (0 .. $#$from)
{
    last if $from->[$i] > 0x10ffff;
    my $n = $number{$class->[$i]} // die "unknown class $class->[$i]\n";
    push @packed, $from->[$i] << 5 | $n if $n != $last;
    $last = $n;
}

my ($bfrom, $type) = prop_invmap('Bidi_Paired_Bracket_Type');
my ($pfrom, $pair, $format) = prop_invmap('Bidi_Paired_Bracket');
die "unexpected bracket format $format\n" if $format ne 's' && $format ne 'a';
my %other;
for my $i (0 .. $#$pfrom)
{
    next if $pair->[$i] eq '' || $pair->[$i] eq '0' || $pair->[$i] eq '<none>';
    my $end = $i < $#$pfrom ? $pfrom->[$i + 1] : $pfrom->[$i] + 1;
    for my $c ($pfrom->[$i] .. $end - 1)
    {
        $other{$c} = $format eq 's' ? $pair->[$i] : $pair->[$i] + $c - $pfrom->[$i];
    }
}
my @brackets;
for my $i (0 .. $#$bfrom)
{
    next if $type->[$i] !~ /^o/i;
    for my $c ($bfrom->[$i] .. $bfrom->[$i + 1] - 1)
    {
        push @brackets, $c, $other{$c} // die sprintf("no pair for %x\n", $c);
    }
}

my $path = 'core/source/dentrite/biditables.d';
open(my $out, '>', $path) or die "$path: $!\n";
print $out "/// Unicode ", Unicode::UCD::UnicodeVersion(), " data for `dentrite.bidi`. Made by `perl tools/bidi-tables.pl`, do not edit.\n",
    "module dentrite.biditables;\n\n",
    "/// Characters where the bidi class changes, in order: the first one shifted left by 5, then its `BidiClass`.\n",
    "package immutable uint[] classStarts = [\n", rows(10, @packed), "];\n\n",
    "/// Opening brackets in order, each followed by its closing one.\n",
    "package immutable dchar[] bracketPairs = [\n", rows(10, @brackets), "];\n";
close($out) or die "$path: $!\n";
printf "%d class ranges, %d bracket pairs\n", scalar(@packed), @brackets / 2;
