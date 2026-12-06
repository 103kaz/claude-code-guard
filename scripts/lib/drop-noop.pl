#!/usr/bin/perl
# code-guard: drop the segments that only ask a tool for its help or a dry run, so that the rules for deploy / apply /
# delete / push do not stop a command that does nothing. wrangler deploy --dry-run and terraform apply -help change nothing.
#
# The command is cut at && || ; | & and newlines. A segment is dropped only when ALL of these hold:
#   - it starts (after VAR=x words) with wrangler, terraform, gcloud, gh, or git push
#   - it has a bare --help, -h or -help word (and for wrangler and git push, a bare --dry-run word)
#   - it has no quote, backslash, $(, backtick, <( or >(  (nothing can hide another command inside it)
# Every other segment, and the separators, are printed as they were. A segment that runs something else is kept.
# Input: the command on stdin. Output: the command with those segments emptied.
use strict;
use warnings;

local $/;
my $c = <STDIN> // '';
my $nl = ($c =~ s/\n\z//) ? "\n" : '';

my $var   = qr/(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*/;
my $help  = qr/(?:^|\s)(?:--help|-h|-help)(?=\s|\z)/;
my $dry   = qr/(?:^|\s)--dry-run(?=\s|\z)/;

my @parts = split /(&&|\|\||[;&|\n])/, $c, -1;
for (my $i = 0; $i < @parts; $i += 2) {
  my $s = $parts[$i];
  next if $s =~ /["'\\`<>]|\$\(/;     # a quote, backslash, backtick, redirect or substitution can hide another command or a file write
  next if $s =~ /(?:^|\s)--(?:no-|dry-run=)/;  # --no-dry-run, --dry-run=false: a later flag can turn the dry run off
  my $drop = 0;
  if    ($s =~ /\A\s*${var}wrangler\s/)      { $drop = ($s =~ $help || $s =~ $dry) }
  elsif ($s =~ /\A\s*${var}git\s+push(\s|\z)/) { $drop = ($s =~ $dry) }
  elsif ($s =~ /\A\s*${var}git\s+(?:-\S+\s+)*(?:filter-repo|filter-branch)(\s|\z)/) { $drop = ($s =~ $help) }
  elsif ($s =~ /\A\s*${var}(?:terraform|gcloud|gh)\s/) { $drop = ($s =~ $help) }
  $parts[$i] = '' if $drop;
}
print join('', @parts), $nl;
