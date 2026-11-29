#!/usr/bin/env perl
# Checks DENTRITE_VERSION in core/source/dentrite/release.d is semver and,
# given a tag (v1.2.3 or 1.2.3), that it matches the tag.
#
# Usage: tools/check-version.pl [TAG]
use strict;
use warnings;

my $file = 'core/source/dentrite/release.d';
open(my $fh, '<', $file) or die "$file: $!\n";
my $version;
while (<$fh>)
{
    if (/enum\s+string\s+DENTRITE_VERSION\s*=\s*"([^"]*)"/)
    {
        $version = $1;
        last;
    }
}
close($fh);
die "$file: DENTRITE_VERSION not found\n" unless defined $version;

my $semver = qr/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$/;
die "$file: \"$version\" is not semver\n" unless $version =~ $semver;

if (@ARGV)
{
    (my $tag = $ARGV[0]) =~ s{^refs/tags/}{};
    $tag =~ s/^v//;
    die "$file: \"$version\" does not match tag \"$tag\"\n" unless $version eq $tag;
}
print "DENTRITE_VERSION $version ok\n";
