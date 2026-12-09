#!/usr/bin/perl
#
# Streaming redactor for tool output (stdin -> stdout). Used by secret-output-guard.sh, which
# pipes every Bash command's stdout+stderr through this before it reaches the transcript.
#
# WHY
#   Tool output is persisted to ~/.claude/projects/*.jsonl and outlives the session. Written
#   rules about "never print a secret" failed twice on 2026-12-08: a sniffer dumped raw
#   authenticated API responses (name, address, phone, birthday, a sign-in code, an access
#   token). Detection is by SHAPE, never by the name of one variable (CLAUDE.md rule 3).
#
# WHAT IS REDACTED
#   - Known token shapes: sk-ant-, gh[pousr]_, github_pat_, xox?-, Slack webhook URLs, AWS
#     access keys, JWTs, Bearer/Basic credentials, PEM private-key headers.
#   - Any key/value pair whose KEY looks secret (token, secret, password, api key,
#     authorization, cookie, credential, private key, webhook): the key is kept, the value
#     is replaced. Covers JSON, env files, YAML, query strings and HTTP headers.
#   - PII fields in structured dumps (email, phone, birthday, street/address, postcode, name
#     fields): the key is kept, the value is replaced.
#
# KNOWN GAPS
#   - Secrets with no recognisable shape printed with no key (a bare password on its own
#     line) pass through. That is why the guard also denies the commands that print those.
#   - Free-text PII (an address in prose) passes through; only keyed fields are caught.
use strict;
use warnings;

$| = 1;
my $R = '[REDACTED]';

my $secret_key = qr/[\w.\-]*(?:token|secret|passw(?:or)?d|passwd|api[_\-]?key|apikey|authorization|cookie|credential|private[_\-]?key|webhook|client[_\-]?secret|signing[_\-]?key)[\w.\-]*/i;
my $pii_key = qr/(?:e-?mail(?:Address)?|phone(?:Number)?|telephone|mobile|birthday|birth_?date|date_?of_?birth|dob|street(?:Address)?|address(?:Line\d?|1|2)?|postcode|postal_?code|zip(?:code)?|ssn|full_?name|first_?name|last_?name)/i;

sub redact {
  my ($l) = @_;
  $l =~ s/sk-ant-[A-Za-z0-9_\-]{8,}/sk-ant-$R/g;
  $l =~ s/\bgh[pousr]_[A-Za-z0-9]{20,}/gh_$R/g;
  $l =~ s/\bgithub_pat_[A-Za-z0-9_]{20,}/github_pat_$R/g;
  $l =~ s/\bxox[abposr]-[A-Za-z0-9\-]{10,}/xox-$R/g;
  $l =~ s{https://hooks\.slack\.com/(services|workflows|triggers)/[^\s"'<>\\]+}{https://hooks.slack.com/$1/$R}g;
  $l =~ s/\bAKIA[0-9A-Z]{16}\b/AKIA$R/g;
  $l =~ s/\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}/$R(jwt)/g;
  $l =~ s/\b(Bearer|Basic)\s+[A-Za-z0-9._~+\/=\-]{12,}/$1 $R/gi;
  $l =~ s/-----BEGIN [A-Z ]*PRIVATE KEY-----.*/$R(private key)/;

  # Secret-looking key, then : or =, then a value of 6+ chars. Keeps quoting intact.
  # `\\?` before quotes also matches JSON that was itself serialised into a string (\"key\"),
  # which is how MCP tools often return API responses.
  $l =~ s/(\\?["']?$secret_key\\?["']?\s*[:=]\s*)(\\?["']?)([^\s"',}&;\\]{6,})\2/$1$2$R$2/g;
  # Same with a quoted value that contains spaces (e.g. "authorization": "Bearer x").
  $l =~ s/(\\?["']$secret_key\\?["']\s*:\s*)(\\?")[^"]{6,}?\2/$1$2$R$2/g;

  # PII in structured output: "email":"...", "street":["..."], etc.
  $l =~ s/(\\?["']$pii_key\\?["']\s*:\s*)(\[[^\]]*\]|(\\?")[^"]*?\3|'[^']*')/$1"$R"/g;
  return $l;
}

# --json: read one JSON document (an MCP tool result), redact every string in it line by line,
# and print the JSON back. Used by mcp-output-redact.sh. Default: stream text line by line.
if (@ARGV && $ARGV[0] eq '--json') {
  require JSON::PP;
  local $/;
  my $json = JSON::PP->new->utf8->canonical;
  my $doc = $json->decode(<STDIN>);
  my $walk;
  $walk = sub {
    my ($v) = @_;
    if (ref $v eq 'HASH')  { $v->{$_} = $walk->($v->{$_}) for keys %$v; return $v; }
    if (ref $v eq 'ARRAY') { $_ = $walk->($_) for @$v; return $v; }
    return $v if !defined $v || ref $v || $v =~ /^-?\d+(\.\d+)?$/;
    return join '', map { redact($_) } split /(?<=\n)/, $v;
  };
  print $json->encode($walk->($doc));
  exit 0;
}

while (my $l = <STDIN>) {
  print redact($l);
}
