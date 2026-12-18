# SPDX-FileCopyrightText: AIGENERATED/GitHub Copilot
# SPDX-License-Identifier: LicenseRef-OpAiGenerated

use strict;
use warnings;
use utf8;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json decode_json);
use HTTP::Response;
use LWP::UserAgent;
use URI;
use Digest::SHA qw(sha256);
use MIME::Base64 qw(encode_base64);

our $clock;
BEGIN
{
    $clock = 1000;
    *CORE::GLOBAL::time = sub () { $main::clock };

    package Irssi;
    our (@bound_before, $dir, @printed, @commands, @channels, %bindings, %timers, %settings, %signals);
    our $timer_id = 0;
    sub import {}
    sub get_irssi_dir { $dir }
    sub print {
        my $text = $_[0];
        # Model literal percent signs and numeric color codes in encoded URLs.
        $text =~ s/%([%0-7])/$1 eq '%' ? '%' : ''/ge;
        push @printed, $text;
    }
    sub command_bind { $bindings{$_[0]} = $_[1] }
    sub active_win { bless {}, 'TestWindow' }
    sub channels { @channels }
    sub commands { map { { cmd => $_ } } @bound_before }
    sub timeout_add { $timers{++$timer_id} = [@_]; return $timer_id }
    sub timeout_remove { delete $timers{$_[0]} }
    sub settings_add_int { $settings{$_[1]} //= $_[2] }
    sub settings_add_str { $settings{$_[1]} //= $_[2] }
    sub settings_get_int { $settings{$_[0]} }
    sub settings_get_str { $settings{$_[0]} }
    sub settings_set_int { $settings{$_[0]} = $_[1] }
    sub settings_set_str { $settings{$_[0]} = $_[1] }
    sub signal_add { $signals{$_[0]} = $_[1] }
    $INC{'Irssi.pm'} = __FILE__;

    package TestWindow;
    sub command { push @Irssi::commands, $_[1] }

    package TestChannel;
    sub command { push @Irssi::commands, "$_[0]->{name}:$_[1]" }
}

$Irssi::dir = tempdir(CLEANUP => 1);
@Irssi::bound_before = ('np');
our (@responses, @requests, @proxies);
{
    no warnings 'redefine';
    *LWP::UserAgent::get = sub {
        my ($self, $url, @headers) = @_;
        push @requests, ['GET', $url, {@headers}];
        die "Unexpected GET: $url" unless @responses;
        return shift @responses;
    };
    *LWP::UserAgent::post = sub {
        my ($self, $url, $form) = @_;
        push @requests, ['POST', $url, $form];
        die "Unexpected POST: $url" unless @responses;
        return shift @responses;
    };
    *LWP::UserAgent::proxy = sub { push @proxies, [@_[1, 2]] };
}

my $script = "$FindBin::Bin/../spotify.pl";
my $loaded = do $script;
die "Cannot load $script: " . ($@ || $!) unless $loaded;
my $client_id = 'a' x 32;
my $token_file = "$Irssi::dir/spotify/tokens.json";

sub reset_io
{
    @requests = ();
    @responses = ();
    @Irssi::printed = ();
    @Irssi::commands = ();
}

sub json_response
{
    return HTTP::Response->new(200, 'OK', [], encode_json($_[0]));
}

sub token_response
{
    return json_response({
        access_token => 'fake-access', token_type => 'Bearer', expires_in => 3600,
        refresh_token => 'fake-refresh', scope => 'user-read-currently-playing',
        @_,
    });
}

sub playing
{
    my ($artist, $title, %extra) = @_;
    return json_response({
        is_playing => JSON::PP::true,
        currently_playing_type => 'track',
        item => { type => 'track', name => $title, artists => [{ name => $artist }] },
        %extra,
    });
}

sub start_auth
{
    cmd_spotify("auth $client_id");
    my @links = grep { /https:\/\/accounts.spotify.com\/authorize/ } @Irssi::printed;
    my $printed = $links[-1];
    my ($url) = $printed =~ /\n(https:\S+)/;
    return URI->new($url);
}

sub callback
{
    my ($state, @extra) = @_;
    my $url = URI->new('http://127.0.0.1:8888/callback');
    $url->query_form(code => 'fake-code', state => $state, @extra);
    return $url->as_string;
}

sub saved_tokens
{
    open my $file, '<', $token_file or die $!;
    local $/;
    my $data = decode_json(<$file>);
    close $file or die $!;
    return $data;
}

is($Irssi::bindings{np}, 'cmd_np', 'np bound');
ok((grep { /another script already provides \/np;/ } @Irssi::printed), 'existing /np reported at load');
ok(!(grep { /provides \/nplink/ } @Irssi::printed), 'free command not reported');
reset_io();
cmd_np('');
like($Irssi::printed[0], qr/authorize first/, 'unauthorized account reported locally');
is(scalar @requests, 0, 'no anonymous playback request');

reset_io();
notice('encoded %3A%2F%2F and 100%');
is($Irssi::printed[0], 'Spotify: encoded %3A%2F%2F and 100%',
    'local notices preserve literal percent signs through Irssi formatting');

reset_io();
my $url = start_auth();
my %auth = $url->query_form;
like($url->as_string, qr/redirect_uri=http%3A%2F%2F127\.0\.0\.1%3A8888%2Fcallback/,
    'displayed authorization URL preserves all redirect URI percent escapes');
is($auth{scope}, 'user-read-currently-playing', 'minimal playback scope');
is($auth{redirect_uri}, 'http://127.0.0.1:8888/callback', 'loopback redirect URI');
is($auth{code_challenge_method}, 'S256', 'PKCE SHA-256 requested');
like($auth{state}, qr/\A[A-Za-z0-9_-]{43,128}\z/, 'cryptographic URL-safe state');
ok(!exists $auth{code_verifier}, 'verifier not exposed in authorization URL');

cmd_spotify('callback ' . callback('wrong-state'));
like($Irssi::printed[-1], qr/state mismatch/, 'wrong state rejected');
is(scalar @requests, 0, 'wrong state never exchanged');
cmd_spotify('callback https://example.org/callback?code=fake-code&state=' . $auth{state});
like($Irssi::printed[-1], qr/does not match/, 'wrong redirect rejected');
cmd_spotify('callback ' . callback($auth{state}, state => $auth{state}));
like($Irssi::printed[-1], qr/duplicate parameters/, 'duplicate state rejected');

@responses = (token_response());
cmd_spotify('callback ' . callback($auth{state}));
is($requests[0][1], 'https://accounts.spotify.com/api/token', 'correct token endpoint');
my $form = $requests[0][2];
is($form->{grant_type}, 'authorization_code', 'authorization code exchanged');
is($form->{client_id}, $client_id, 'PKCE exchange includes client ID');
ok(!exists $form->{client_secret}, 'no client secret');
like($form->{code_verifier}, qr/\A[A-Za-z0-9_-]{43,128}\z/, 'valid verifier');
my $challenge = encode_base64(sha256($form->{code_verifier}), '');
$challenge =~ tr{+/}{-_};
$challenge =~ s/=+\z//;
is($auth{code_challenge}, $challenge, 'challenge matches verifier');
is(saved_tokens()->{refresh_token}, 'fake-refresh', 'refresh token persisted');
is((stat $token_file)[2] & 0777, 0600, 'token file mode 0600');
is((stat "$Irssi::dir/spotify")[2] & 0777, 0700, 'token directory mode 0700');
unlike(join("\n", @Irssi::printed), qr/fake-access|fake-refresh/, 'tokens not printed');
cmd_spotify('callback ' . callback($auth{state}));
like($Irssi::printed[-1], qr/no active authorization/, 'callback cannot be replayed');

reset_io();
@responses = (playing('Björk', 'Jóga'));
cmd_np('');
is($requests[0][1], 'https://api.spotify.com/v1/me/player/currently-playing',
    'direct currently-playing endpoint');
is($requests[0][2]{Authorization}, 'Bearer fake-access', 'Bearer authorization header');
is_deeply(\@Irssi::commands, ['/me np: björk - jóga'], 'old format with Unicode');

reset_io();
is($Irssi::bindings{nplink}, 'cmd_nplink', 'nplink bound');
@responses = (playing('A', 'Linked', item => { type => 'track', name => 'Linked',
    artists => [{ name => 'A' }],
    external_urls => { spotify => 'https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC' } }));
cmd_nplink('');
is_deeply(\@Irssi::commands,
    ['/me np: a - linked https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC'],
    'nplink announces track with link');
reset_io();
@responses = (playing('A', 'Bad', item => { type => 'track', name => 'Bad',
    artists => [{ name => 'A' }],
    external_urls => { spotify => 'https://evil.example/track/x' } }));
cmd_nplink('');
is(scalar @Irssi::commands, 0, 'foreign link not announced');
like($Irssi::printed[-1], qr/no Spotify link/, 'missing link reported locally');

reset_io();
@responses = (playing("AC/DC\r\n", 'Song (Live) & 100%',
    item => { type => 'track', name => 'Song (Live) & 100%',
        artists => [{ name => "AC/DC\r\n" }, { name => 'OTHER' }] }));
cmd_np('');
is($Irssi::commands[0], '/me np: ac/dc  , other - song live  100',
    'multiple artists, legacy punctuation cleanup, no IRC controls');

reset_io();
@responses = (playing("A\x{2028}B", "X\x{85}Y\x{2029}Z"));
cmd_np('');
is($Irssi::commands[0], '/me np: a b - x y z', 'Unicode line breaks cannot split the IRC line');

for my $case (
    ['no playback', HTTP::Response->new(204, 'No Content')],
    ['paused', playing('A', 'Song', is_playing => JSON::PP::false)],
    ['null item', playing('A', 'Song', item => undef)],
    ['episode', playing('A', 'Song', item => { type => 'episode', name => 'Podcast' })],
    ['ad with track item', playing('A', 'Song', currently_playing_type => 'ad')],
    ['invalid item type', playing('A', 'Song', item => { type => [] })],
    ['missing artists', playing('A', 'Song', item => { type => 'track', name => 'Song' })],
    ['bad artist', playing('A', 'Song', item => {
        type => 'track', name => 'Song', artists => [{ name => [] }] })],
    ['blank title', playing('A', '   ')],
    ['empty after cleanup', playing('A', '#%')],
    ['invalid JSON', HTTP::Response->new(200, 'OK', [], 'not json')],
    ['invalid boolean', playing('A', 'Song', is_playing => 'false')],
    ['HTTP failure', HTTP::Response->new(503, 'Unavailable')],
    ['forbidden', HTTP::Response->new(403, 'Forbidden')],
)
{
    reset_io();
    @responses = ($case->[1]);
    cmd_np('');
    is(scalar @Irssi::commands, 0, "$case->[0]: no announcement");
    like($Irssi::printed[0], qr/Spotify:/, "$case->[0]: local notice");
}

reset_io();
$clock += 3575;
my $refresh = token_response(access_token => 'refreshed');
my $refresh_data = decode_json($refresh->content);
delete $refresh_data->{refresh_token};
delete $refresh_data->{scope};
@responses = (json_response($refresh_data), playing('A', 'Refreshed'));
cmd_np('');
is($requests[0][2]{grant_type}, 'refresh_token', 'refresh before expiry');
is($requests[0][2]{refresh_token}, 'fake-refresh', 'existing refresh token used');
is($requests[1][2]{Authorization}, 'Bearer refreshed', 'new access token used');
is(saved_tokens()->{refresh_token}, 'fake-refresh', 'omitted refresh token retained');
is(saved_tokens()->{scope}, 'user-read-currently-playing', 'omitted refresh scope retained');

reset_io();
@responses = (HTTP::Response->new(401, 'Unauthorized'),
    token_response(access_token => 'rotated-access', refresh_token => 'rotated-refresh'),
    playing('A', 'Retry'));
cmd_np('');
is(scalar @requests, 3, '401 refreshes and retries once');
is($requests[2][2]{Authorization}, 'Bearer rotated-access', 'retry uses refreshed credentials');
is(saved_tokens()->{refresh_token}, 'rotated-refresh', 'rotated refresh token saved');

reset_io();
@responses = (HTTP::Response->new(401, 'Unauthorized'), token_response(),
    HTTP::Response->new(401, 'Unauthorized'));
cmd_np('');
is(scalar @requests, 3, 'second 401 does not loop');
is(scalar @Irssi::commands, 0, 'second 401 never announces');
like($Irssi::printed[-1], qr/Authorize again/, 'second 401 asks for reauthorization');

reset_io();
cmd_spotify('start');
is(scalar keys %Irssi::timers, 1, 'start creates timer');
is($Irssi::timers{$Irssi::timer_id}[0], 120000, 'default 120-second interval');
@responses = (playing('A', 'One'), playing('A', 'One'),
    HTTP::Response->new(503, 'Unavailable'), playing('A', 'One'),
    playing('A', 'One', is_playing => JSON::PP::false), playing('A', 'One'));
spotify_poll() for 1 .. 6;
is_deeply(\@Irssi::commands, ['/me np: a - one', '/me np: a - one'],
    'duplicates suppressed; errors retain cache; pause allows resumed announcement');
cmd_spotify('timeout 10');
is(scalar keys %Irssi::timers, 1, 'interval change replaces timer');
is($Irssi::timers{$Irssi::timer_id}[0], 10000, 'new interval applied');
cmd_spotify('timeout -1');
is($Irssi::timers{$Irssi::timer_id}[0], 10000, 'invalid interval preserves timer');
cmd_spotify('timeout 0');
is(scalar keys %Irssi::timers, 0, 'zero disables timer');
$Irssi::settings{spotify_interval} = 30;
main->can($Irssi::signals{'setup changed'})->();
is($Irssi::timers{$Irssi::timer_id}[0], 30000, '/set spotify_interval applies immediately');
cmd_spotify('stop');
reset_io();
spotify_poll();
is(scalar @requests, 0, 'stopped session does not poll');

cmd_spotify('channel add #music');
cmd_spotify('channel add #music');
cmd_spotify('channel add #music.extra');
cmd_spotify('channel del #music');
cmd_spotify('start');
reset_io();
@Irssi::channels = (bless({ name => '#music' }, 'TestChannel'),
    bless({ name => '#music.extra' }, 'TestChannel'));
@responses = (playing('A', 'Channels'));
spotify_poll();
is_deeply(\@Irssi::commands, ['#music.extra:/me np: a - channels'],
    'exact channel deletion and channel-targeted announcement');
is($Irssi::settings{spotify_channels}, '#music.extra', 'channels stored as setting');
@Irssi::channels = ();
reset_io();
@responses = (playing('A', 'Unjoined'), playing('A', 'Unjoined'));
spotify_poll();
is(scalar @Irssi::commands, 0, 'unjoined channel does not fall back to active window');
@Irssi::channels = (bless({ name => '#music.extra' }, 'TestChannel'));
spotify_poll();
is(scalar @Irssi::commands, 1, 'unsent track is not cached');

reset_io();
cmd_spotify('proxy proxy.example.org 8080');
@responses = (playing('A', 'Proxy'));
cmd_np('');
is_deeply($proxies[-1], [['http', 'https'], 'http://proxy.example.org:8080'],
    'proxy covers HTTPS');
cmd_spotify('proxy off');
my $proxy_count = scalar @proxies;
@responses = (playing('A', 'No Proxy'));
cmd_np('');
is(scalar @proxies, $proxy_count, 'proxy off disables configuration');
is($Irssi::settings{spotify_proxy}, '', 'proxy setting cleared');
reset_io();
$Irssi::settings{spotify_proxy} = 'bad/proxy';
cmd_np('');
is(scalar @requests, 0, 'invalid proxy setting never falls back to direct connection');
like($Irssi::printed[-1], qr/invalid spotify_proxy/, 'invalid proxy reported');
$Irssi::settings{spotify_proxy} = '';

reset_io();
@responses = (HTTP::Response->new(429, 'Too Many Requests', ['Retry-After' => 20]));
cmd_np('');
cmd_np('');
is(scalar @requests, 1, 'playback 429 blocks further requests');
is(scalar @Irssi::commands, 0, 'rate limit not announced');
$clock += 20;
@responses = (playing('A', 'Recovered'));
cmd_np('');
is($Irssi::commands[0], '/me np: a - recovered', 'playback resumes after Retry-After');

reset_io();
my $disk = saved_tokens();
$disk->{expires_at} = $clock;
ok(save_tokens($disk), 'prepare expired token on disk');
load_tokens();
@responses = (HTTP::Response->new(503, 'Unavailable'));
cmd_np('');
ok(-f $token_file, 'temporary refresh failure retains saved credentials');
is(scalar @requests, 1, 'failed refresh does not request playback');

reset_io();
@responses = (HTTP::Response->new(400, 'Bad Request', [],
    encode_json({ error => 'invalid_grant' })));
cmd_np('');
ok(!-e $token_file, 'revoked refresh token deleted');
like($Irssi::printed[-1], qr/expired or revoked/, 'revoked refresh token reported');
cmd_np('');
is(scalar @requests, 1, 'revoked token not reused');

reset_io();
$url = start_auth();
%auth = $url->query_form;
$clock += 601;
cmd_spotify('callback ' . callback($auth{state}));
like($Irssi::printed[-1], qr/no active authorization/, 'expired PKCE setup rejected');
is(scalar @requests, 0, 'expired setup never exchanged');

reset_io();
$url = start_auth();
%auth = $url->query_form;
my $denied = URI->new('http://127.0.0.1:8888/callback');
$denied->query_form(error => 'access_denied', state => $auth{state});
cmd_spotify('callback ' . $denied);
like($Irssi::printed[-1], qr/denied or failed/, 'authorization denial reported');
is(scalar @requests, 0, 'denial not exchanged');

reset_io();
$url = start_auth();
%auth = $url->query_form;
@responses = (token_response(scope => 'user-read-email'));
cmd_spotify('callback ' . callback($auth{state}));
ok(!-e $token_file, 'insufficient scope not persisted');
like($Irssi::printed[-1], qr/playback scope/, 'insufficient scope reported');

reset_io();
$url = start_auth();
%auth = $url->query_form;
@responses = (HTTP::Response->new(200, 'OK', [], '{"access_token":"fake-secret"'));
cmd_spotify('callback ' . callback($auth{state}));
like($Irssi::printed[-1], qr/invalid authorization response/, 'malformed token JSON reported');
unlike(join("\n", @Irssi::printed), qr/fake-secret/, 'malformed token JSON not leaked');

reset_io();
$url = start_auth();
%auth = $url->query_form;
@responses = (HTTP::Response->new(429, 'Too Many Requests', ['Retry-After' => 10]));
cmd_spotify('callback ' . callback($auth{state}));
my $old_state = $auth{state};
$url = start_auth();
%auth = $url->query_form;
isnt($auth{state}, $old_state, 'new authorization creates a fresh state');
cmd_spotify('callback ' . callback($auth{state}));
is(scalar @requests, 1, 'authorization 429 blocks further token requests');
like($Irssi::printed[-1], qr/authorization rate limited/, 'authorization retry delay reported');
$clock += 10;

reset_io();
$url = start_auth();
%auth = $url->query_form;
@responses = (token_response());
cmd_spotify('callback ' . callback($auth{state}));
my $valid = saved_tokens();
cmd_spotify('logout');
ok(!-e $token_file, 'logout deletes tokens');
is(scalar keys %Irssi::timers, 0, 'logout removes polling timer');
reset_io();
cmd_np('');
is(scalar @requests, 0, 'logout clears in-memory credentials');
ok(save_tokens($valid), 'restore fake tokens for load test');
chmod(0644, $token_file) or die $!;
load_tokens();
like($Irssi::printed[-1], qr/private.*regular file/, 'insecure token permissions rejected');
chmod(0600, $token_file) or die $!;
load_tokens();
@responses = (playing('A', 'Reloaded'));
cmd_np('');
is($Irssi::commands[0], '/me np: a - reloaded', 'saved authorization restored');
cmd_spotify('logout');
my $other = "$Irssi::dir/other.json";
open my $file, '>', $other or die $!;
print {$file} encode_json($valid) or die $!;
close $file or die $!;
chmod(0600, $other) or die $!;
symlink($other, $token_file) or die $!;
reset_io();
load_tokens();
like($Irssi::printed[-1], qr/cannot open token file/, 'symlink token file rejected');
unlink($token_file) or die $!;
unlink($other) or die $!;

reset_io();
chmod(0755, "$Irssi::dir/spotify") or die $!;
load_tokens();
like($Irssi::printed[-1], qr/token directory must/, 'non-private directory rejected');
ok(!save_tokens($valid), 'non-private directory cannot receive tokens');
chmod(0700, "$Irssi::dir/spotify") or die $!;

reset_io();
$url = start_auth();
%auth = $url->query_form;
@responses = (token_response());
cmd_spotify('callback ' . callback($auth{state}));
my $expired = saved_tokens();
$expired->{expires_at} = $clock;
ok(save_tokens($expired), 'prepare expiry for failed-save test');
load_tokens();
chmod(0755, "$Irssi::dir/spotify") or die $!;
reset_io();
@responses = (token_response(access_token => 'memory-access', refresh_token => 'memory-refresh'));
cmd_np('');
is(scalar @Irssi::commands, 0, 'failed refresh save not treated as successful request');
like($Irssi::printed[-1], qr/token directory must/, 'failed save surfaced locally');
@responses = (playing('A', 'In Memory'));
cmd_np('');
is($requests[-1][2]{Authorization}, 'Bearer memory-access',
    'rotated access token retained in memory after save failure');
chmod(0700, "$Irssi::dir/spotify") or die $!;
cmd_spotify('logout');

reset_io();
ok(save_tokens($valid), 'prepare private directory symlink test');
rename("$Irssi::dir/spotify", "$Irssi::dir/stored") or die $!;
symlink("$Irssi::dir/stored", "$Irssi::dir/spotify") or die $!;
load_tokens();
like($Irssi::printed[-1], qr/token directory must/, 'symlink token directory rejected');
cmd_spotify('logout');
like($Irssi::printed[-1], qr/local token deletion failed/, 'logout deletion failure explicit');
ok(-f "$Irssi::dir/stored/tokens.json", 'logout does not follow symlink directory');
unlink("$Irssi::dir/spotify") or die $!;
rename("$Irssi::dir/stored", "$Irssi::dir/spotify") or die $!;
cmd_spotify('logout');

is(scalar @responses, 0, 'expected HTTP responses consumed');
done_testing();
