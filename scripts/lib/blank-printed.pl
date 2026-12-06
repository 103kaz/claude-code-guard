#!/usr/bin/perl
# code-guard: empty the quoted strings of a command that only searches for or prints text, so that the git push rules
# do not read them as a push. grep -n "git push *" f and echo "git push origin :" mention a push, they do not run one.
#
# This is an allow-list, not a shell parser. The command is changed only when the WHOLE command is made of
#   segments joined by && || ; |
# whose first word is grep, egrep, fgrep, rg, ag, echo, printf, head, tail, wc, ls or cat, and whose arguments are plain
# words (letters, digits and . / : = , @ % + -) or quoted strings with no $, backtick or backslash-escape that can run
# or hide anything. Anything else is printed unchanged: a $( ), a backtick, <( ) or >( ), a #, a newline, a lone &, a
# redirect, a glob, an option that runs a program (--pre, --pager), another command, a pipe to anything not on the list.
# Input: the command on stdin. Output: the command with 'single-quoted' and "double-quoted" arguments emptied, or unchanged.
use strict;
use warnings;

local $/;
my $c = <STDIN> // '';
$c =~ s/\n\z//;    # the caller passes the command as a here-string, which adds one newline; a newline inside is not allowed

my $cmd  = qr/(?:grep|egrep|fgrep|rg|ag|echo|printf|head|tail|wc|ls|cat)/;
our $word;
$word = qr/[A-Za-z0-9_.\/:=,@%+-]+/;
my $sq   = qr/'[^']*'/;
my $dq   = qr/"(?:[^"\\\$`]|\\[^\$`"\\\n])*"/;
my $ws   = qr/[ \t]+/;

# The word the shell passes is the argument without its quotes (--p'r'e is --pre). A word that starts with a dash is an option,
# and some options of these tools run a program (rg --pre, ag --pager, and abbreviations such as ag --pa), so the only option
# allowed is a plain, unquoted cluster of short options (-n, -rn, -e). Everything else that starts with a dash is not eligible.
sub option_ok { my ($raw, $actual) = @_; return 1 unless $actual =~ /\A-/; return $raw =~ /\A-[A-Za-z0-9]+\z/ ? 1 : 0; }

# ssh <host> '<the same kind of command>': what is inside the one pair of single quotes is read by the other machine and is
# only printed there. The inside is checked by the same list, which in this form also allows mkdir -p <path> as a segment,
# a ~ and non-ASCII bytes in a path, and one > or >> <path> after the arguments of a segment. The prefix and the closing
# quote are put back as they were. A host that starts with a dash, a second quote, or any other ssh argument: unchanged.
my $orig = $c;
my ($pre, $post, $ssh) = ('', '', 0);
if ($c =~ /\Assh[ \t]+([A-Za-z0-9_.@][A-Za-z0-9_.@-]*)[ \t]+'([^']*)'\z/) {
  my ($h, $inner) = ($1, $2);
  ($pre, $post, $ssh, $c) = ("ssh $h '", "'", 1, $inner);
}
$word = qr/[A-Za-z0-9_.\/:=,@%+~\x80-\xff-]+/ if $ssh;

my $out = '';
my $pos = 0;
my $len = length $c;
pos($c) = 0;

sub fail { print $orig; exit 0; }

# A zero-length match cannot repeat at the same position, so the end of the input is tested by position
sub at_end { return ((pos($c) // 0) >= $len) ? 1 : 0; }

$c =~ /\G[ \t]*/gc;
while (1) {
  # a command word
  ($c =~ /\G($cmd)(?=[ \t]|\z|[;|&])/gc or ($ssh and $c =~ /\G(mkdir)(?=[ \t])/gc)) or fail();
  $out .= $1;
  my $cmdname = $1;
  my $prints = ($cmdname eq "echo" || $cmdname eq "printf");   # their arguments are text, not options of a program that could run something
  # arguments
  while ($c =~ /\G($ws)/gc) {
    my $sp = $1;
    # an argument is one or more adjacent pieces: plain words and quoted strings
    my $arg = '';
    my $raw = '';
    my $actual = '';
    my $got = 0;
    while (1) {
      if    ($c =~ /\G($sq)/gc)   { $raw .= $1; $actual .= substr($1, 1, -1); $arg .= "''"; $got = 1; }
      elsif ($c =~ /\G($dq)/gc)   { $raw .= $1; $actual .= substr($1, 1, -1); $arg .= '""'; $got = 1; }
      elsif ($c =~ /\G($word)/gc) { $raw .= $1; $actual .= $1; $arg .= $1; $got = 1; }
      else { last; }
    }
    if (!$got) { pos($c) = pos($c) - length($sp); last; }   # whitespace before a separator or the end
    fail() if $cmdname eq "printf" && $actual =~ /\A-[^ \t]*v/;   # printf -v NAME runs a command substitution inside a subscript of NAME
    fail() unless $prints || option_ok($raw, $actual);
    $out .= $sp . $arg;
  }
  # in the ssh form, one redirect to a file path ends the arguments of a segment
  my $redir = '';
  if ($ssh and $c =~ /\G([ \t]*>>?[ \t]*)($word)/gc) { $redir = $1 . $2; }
  # trailing whitespace, then a separator or the end
  $c =~ /\G([ \t]*)/gc; my $tail = $redir . $1;
  if (at_end()) { $out .= $tail; last; }
  if ($c =~ /\G(&&|\|\||;|\|)([ \t]*)/gc) {
    my ($sep, $after) = ($1, $2);
    # a separator must be followed by a command, not by the end ("a ;" is a complete command; "a &&" is not)
    $out .= $tail . $sep . $after;
    if (at_end()) { last if $sep eq ';'; fail(); }
    next;
  }
  fail();
}
print $pre . $out . $post;
