#!/usr/bin/perl
# code-guard: drop the segments that only ask a tool for its help or a dry run, so that the rules for deploy / apply /
# delete / push do not stop a command that does nothing. wrangler deploy --dry-run and terraform apply -help change nothing.
#
# The command is cut at && || ; | & and newlines. A segment is dropped only when ALL of these hold:
#   - it starts (after VAR=x words) with wrangler, terraform, gcloud, gh, or git push
#   - it has a --help, -h or -help word (and for wrangler and git push, a --dry-run word) whose previous word is not an option
#     (in "gh secret set X --body -h" the -h is a value). gh segments with secret, variable or api are never dropped
#   - it has no bare -- word (the words after it belong to another command)
#   - it has no quote, backslash, #, $(, backtick, <( or >(  (nothing can hide another command inside it)
# Every other segment, and the separators, are printed as they were. A segment that runs something else is kept.
# Input: the command on stdin. Output: the command with those segments emptied.
use strict;
use warnings;

local $/;
my $c = <STDIN> // '';
my $nl = ($c =~ s/\n\z//) ? "\n" : '';

my $var   = qr/(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*/;
# A help or dry-run word counts only when the word before it is not an option: in "gh secret set X --body -h" the -h is the
# value of --body, not a request for help
sub flag {
  my ($s, $re) = @_;
  my @t = split ' ', $s;
  for my $i (1 .. $#t) { return 1 if $t[$i] =~ $re && $t[$i-1] !~ /\A-/ }
  return 0;
}
my $help  = qr/\A(?:--help|-h|-help)\z/;
my $dry   = qr/\A--dry-run\z/;

my @parts = split /(&&|\|\||[;&|\n])/, $c, -1;
for (my $i = 0; $i < @parts; $i += 2) {
  my $s = $parts[$i];
  next if $s =~ /["'\\`<>#]|\$\(/;     # a quote, backslash, backtick, redirect, comment or substitution can hide another command or a file write
  next if $s =~ /(?:^|\s)--(?:\s|$)/;          # after a bare --, the words belong to another command (gh codespace ssh -- rm -rf / -h)
  next if $s =~ /(?:^|\s)--(?:no-|dry-run=)/;  # --no-dry-run, --dry-run=false: a later flag can turn the dry run off
  my $drop = 0;
  if    ($s =~ /\A\s*${var}wrangler\s/)      { $drop = (flag($s, $help) || flag($s, $dry)) }
  elsif ($s =~ /\A\s*${var}git\s+push(\s|\z)/) { $drop = flag($s, $dry) }
  elsif ($s =~ /\A\s*${var}git\s+(?:-\S+\s+)*(?:filter-repo|filter-branch)(\s|\z)/) { $drop = flag($s, $help) }
  elsif ($s =~ /\A\s*${var}gh\s/)            { $drop = flag($s, $help) && $s !~ /\s(?:secret|variable|api)(?:\s|\z)/ }
  elsif ($s =~ /\A\s*${var}(?:terraform|gcloud)\s/) { $drop = flag($s, $help) }
  $parts[$i] = '' if $drop;
}
print join('', @parts), $nl;
