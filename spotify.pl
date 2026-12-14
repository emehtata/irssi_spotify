# SPDX-FileCopyrightText: AIGENERATED/GitHub Copilot
# SPDX-License-Identifier: LicenseRef-OpAiGenerated

use strict;
use warnings;
use utf8;
use vars qw($VERSION %IRSSI);
use Irssi;
use LWP::UserAgent;
use JSON::PP qw(decode_json encode_json);
use URI;
use Digest::SHA qw(sha256);
use MIME::Base64 qw(encode_base64);
use Fcntl qw(O_RDONLY O_NOFOLLOW S_ISREG S_ISDIR);
use File::Temp qw(tempfile);

$VERSION = '1.0.1';
%IRSSI = (
    authors     => 'Niko Runtti, GitHub Copilot',
    name        => 'Spotify now playing',
    description => 'Announces Spotify playback using OAuth PKCE',
    license     => 'LicenseRef-OpAiGenerated',
    changed     => '2026-12-14',
    commands    => 'spotify np',
);

my $redirect_uri = 'http://127.0.0.1:8888/callback';
my $token_dir = Irssi::get_irssi_dir() . '/spotify';
my $token_file = "$token_dir/tokens.json";
my $tokens;
my $pending;
my $timeout_seconds = 120;
my $timeout_flag;
my $polling = 0;
my $cached;
my @channels;
my $proxy_str = '';
my %retry_after;

sub notice
{
    my $text = $_[0];
    $text =~ s/%/%%/g;
    Irssi::print("Spotify: $text");
}

sub show_help
{
    notice("now playing v$VERSION
/spotify auth <client_id>       Start browser authorization (PKCE)
/spotify callback <full_url>    Finish authorization using the redirect URL
/spotify logout                 Stop polling and delete local tokens
/spotify start                  Start polling (default: every 120 seconds)
/spotify stop                   Stop polling
/spotify timeout <seconds>      Change interval; 0 disables polling
/spotify channel add|del <name> Configure announcement channels
/spotify channel list           List announcement channels
/spotify proxy <host> <port>    Set an HTTP proxy
/spotify proxy off              Disable the proxy
/np                            Announce the current Spotify song
Paused playback, ads, and unavailable tracks are not announced.");
}

sub text_value
{
    return defined $_[0] && !ref($_[0]) && $_[0] =~ /\S/;
}

sub token_value
{
    return defined $_[0] && !ref($_[0]) && $_[0] =~ /\A[\x21-\x7e]+\z/;
}

sub private_directory
{
    my @stat = lstat $token_dir;
    unless (@stat)
    {
        unless (mkdir $token_dir, 0700)
        {
            notice("cannot create token directory: $!");
            return;
        }
        @stat = lstat $token_dir;
    }
    unless (@stat && S_ISDIR($stat[2]) && $stat[4] == $<
        && ($stat[2] & 077) == 0)
    {
        notice('token directory must be owned by you, mode 0700, and not a symlink.');
        return;
    }
    return 1;
}

sub save_tokens
{
    my ($data) = @_;
    return unless private_directory();
    my ($file, $path);
    my $created = eval {
        ($file, $path) = tempfile('tokens-XXXXXXXX', DIR => $token_dir);
        1;
    };
    unless ($created)
    {
        notice('cannot create private token file.');
        return;
    }
    my $ok = chmod(0600, $path) && print {$file} encode_json($data);
    $ok = close($file) && $ok;
    unless ($ok && rename($path, $token_file))
    {
        notice("cannot save tokens: $!");
        unlink($path) or notice("cannot remove temporary token file: $!");
        return;
    }
    return 1;
}

sub delete_tokens
{
    return 1 unless -e $token_dir || -l $token_dir;
    return unless private_directory();
    if (-e $token_file || -l $token_file)
    {
        unless (unlink $token_file)
        {
            notice("cannot delete tokens: $!");
            return;
        }
    }
    return 1;
}

sub load_tokens
{
    return unless -e $token_dir || -l $token_dir;
    return unless private_directory();
    return unless -e $token_file || -l $token_file;
    unless (sysopen(my $file, $token_file, O_RDONLY | O_NOFOLLOW))
    {
        notice("cannot open token file: $!");
        return;
    }
    else
    {
        my @stat = stat $file;
        unless (@stat && S_ISREG($stat[2]) && $stat[4] == $<
            && ($stat[2] & 077) == 0 && $stat[7] <= 65536)
        {
            close $file;
            notice('token file must be a private, owner-only regular file (mode 0600).');
            return;
        }
        local $/;
        my $json = <$file>;
        unless (defined $json && close($file))
        {
            notice("cannot read token file: $!");
            return;
        }
        my $data = eval { decode_json($json) };
        unless (ref($data) eq 'HASH'
            && token_value($data->{access_token}) && token_value($data->{refresh_token})
            && defined $data->{client_id} && !ref($data->{client_id})
            && $data->{client_id} =~ /\A[0-9a-fA-F]{32}\z/
            && defined $data->{expires_at} && !ref($data->{expires_at})
            && $data->{expires_at} =~ /\A[0-9]+\z/
            && text_value($data->{scope})
            && $data->{scope} =~ /(?:\A| )user-read-(?:currently-playing|playback-state)(?: |\z)/)
        {
            notice('invalid saved tokens; authorize again with /spotify auth <client_id>.');
            return;
        }
        $tokens = $data;
    }
}

sub random_string
{
    unless (open(my $file, '<:raw', '/dev/urandom'))
    {
        notice("cannot open secure random source: $!");
        return;
    }
    else
    {
        my $bytes = '';
        while (length($bytes) < 48)
        {
            my $read = read($file, my $chunk, 48 - length($bytes));
            unless (defined $read && $read > 0)
            {
                close $file;
                notice('cannot read secure random source.');
                return;
            }
            $bytes .= $chunk;
        }
        close $file;
        return base64url($bytes);
    }
}

sub base64url
{
    my $value = encode_base64($_[0], '');
    $value =~ tr{+/}{-_};
    $value =~ s/=+\z//;
    return $value;
}

sub agent
{
    my $agent = LWP::UserAgent->new(
        agent => "spotify-irssi/$VERSION", timeout => 15, max_redirect => 0);
    $agent->proxy(['http', 'https'] => "http://$proxy_str") if $proxy_str ne '';
    return $agent;
}

sub rate_ready
{
    my ($service) = @_;
    if (($retry_after{$service} // 0) > time)
    {
        notice("$service rate limited; retry in " .
            ($retry_after{$service} - time) . ' seconds.');
        return;
    }
    return 1;
}

sub record_rate_limit
{
    my ($response, $service) = @_;
    return unless $response->code == 429;
    my $delay = $response->header('Retry-After');
    $delay = 60 unless defined $delay && $delay =~ /\A[0-9]+\z/ && $delay > 0;
    $retry_after{$service} = time + $delay;
    notice("$service rate limited; retry after $delay seconds.");
}

sub request_tokens
{
    my ($form, $previous_refresh, $previous_scope) = @_;
    return unless rate_ready('authorization');
    my $response = agent()->post('https://accounts.spotify.com/api/token', $form);
    record_rate_limit($response, 'authorization');
    my $data = eval { decode_json($response->content) };
    unless ($response->is_success)
    {
        if (ref($data) eq 'HASH' && !ref($data->{error})
            && ($data->{error} // '') eq 'invalid_grant' && $previous_refresh)
        {
            undef $tokens;
            delete_tokens();
            notice('refresh token expired or revoked; use /spotify auth <client_id> again.');
        }
        else
        {
            notice('authorization failed (HTTP ' . $response->code .
                '); check your app configuration or retry later.');
        }
        return;
    }
    unless (ref($data) eq 'HASH' && token_value($data->{access_token})
        && text_value($data->{token_type}) && lc($data->{token_type}) eq 'bearer'
        && defined $data->{expires_in} && !ref($data->{expires_in})
        && $data->{expires_in} =~ /\A[0-9]+\z/ && $data->{expires_in} > 0)
    {
        notice('invalid authorization response.');
        return;
    }
    my $refresh = exists $data->{refresh_token}
        ? $data->{refresh_token} : $previous_refresh;
    my $scope = exists $data->{scope} ? $data->{scope} : $previous_scope;
    unless (token_value($refresh) && text_value($scope)
        && $scope =~ /(?:\A| )user-read-(?:currently-playing|playback-state)(?: |\z)/)
    {
        notice('authorization response lacks a refresh token or playback scope; authorize again.');
        return;
    }
    my $updated = {
        client_id => $form->{client_id},
        access_token => $data->{access_token},
        refresh_token => $refresh,
        scope => $scope,
        expires_at => time + $data->{expires_in},
    };
    # Keep rotated credentials usable in memory even if the disk write fails.
    $tokens = $updated;
    return unless save_tokens($updated);
    return 1;
}

sub begin_auth
{
    my ($client_id) = @_;
    unless (defined $client_id && $client_id =~ /\A[0-9a-fA-F]{32}\z/)
    {
        notice('use /spotify auth <32-character client_id> from the Spotify Dashboard.');
        return;
    }
    undef $pending;
    my $verifier = random_string();
    my $state = random_string();
    return unless defined $verifier && defined $state;
    $pending = {
        client_id => $client_id, verifier => $verifier, state => $state,
        started_at => time,
    };
    my $url = URI->new('https://accounts.spotify.com/authorize');
    $url->query_form(
        client_id => $client_id, response_type => 'code',
        redirect_uri => $redirect_uri, scope => 'user-read-currently-playing',
        state => $state, code_challenge_method => 'S256',
        code_challenge => base64url(sha256($verifier)),
    );
    notice("open this URL in your browser:\n$url");
    notice('after approval, copy the full redirect URL (even if the page cannot connect) ' .
        'and use /spotify callback <full_url> within 10 minutes. Keep that URL private.');
}

sub finish_auth
{
    my ($url) = @_;
    unless ($pending && time - $pending->{started_at} <= 600)
    {
        undef $pending;
        notice('no active authorization; use /spotify auth <client_id>.');
        return;
    }
    my $uri = URI->new($url);
    my $base = $uri->clone;
    $base->query(undef);
    $base->fragment(undef);
    unless ($base->as_string eq $redirect_uri && !defined $uri->fragment)
    {
        notice('callback URL does not match the registered redirect URI.');
        return;
    }
    my @query = $uri->query_form;
    my %query;
    while (@query)
    {
        my ($key, $value) = splice(@query, 0, 2);
        if (exists $query{$key})
        {
            notice('callback URL contains duplicate parameters.');
            return;
        }
        $query{$key} = $value;
    }
    unless (defined $query{state} && $query{state} eq $pending->{state})
    {
        notice('authorization state mismatch; do not use this callback URL.');
        return;
    }
    if (exists $query{error})
    {
        undef $pending;
        notice('Spotify authorization was denied or failed.');
        return;
    }
    unless (token_value($query{code}))
    {
        notice('callback URL has no valid authorization code.');
        return;
    }
    my $auth = $pending;
    undef $pending;
    if (request_tokens({
        grant_type => 'authorization_code', client_id => $auth->{client_id},
        code => $query{code}, code_verifier => $auth->{verifier},
        redirect_uri => $redirect_uri,
    }))
    {
        undef $cached;
        notice('authorized; use /np or /spotify start.');
    }
}

sub refresh_tokens
{
    return request_tokens({
        grant_type => 'refresh_token', client_id => $tokens->{client_id},
        refresh_token => $tokens->{refresh_token},
    }, $tokens->{refresh_token}, $tokens->{scope});
}

sub spotify_get
{
    unless ($tokens)
    {
        notice('authorize first with /spotify auth <client_id>.');
        return;
    }
    return unless rate_ready('playback');
    if ($tokens->{expires_at} <= time + 30)
    {
        return unless refresh_tokens();
    }
    my $response;
    for my $attempt (0 .. 1)
    {
        $response = agent()->get('https://api.spotify.com/v1/me/player/currently-playing',
            Authorization => "Bearer $tokens->{access_token}", Accept => 'application/json');
        last unless $response->code == 401 && $attempt == 0;
        return unless refresh_tokens();
    }
    record_rate_limit($response, 'playback');
    if ($response->code == 204)
    {
        undef $cached;
        notice('nothing is currently playing.');
        return;
    }
    unless ($response->is_success)
    {
        notice('playback request failed (HTTP ' . $response->code . '). ' .
            ($response->code == 401 ? 'Authorize again with /spotify auth <client_id>.'
                : $response->code == 403 ? 'Check app access, account eligibility, and playback scope.'
                : 'Retry later.'));
        return;
    }
    my $data = eval { decode_json($response->content) };
    unless (ref($data) eq 'HASH' && JSON::PP::is_bool($data->{is_playing}))
    {
        notice('invalid playback response.');
        return;
    }
    unless ($data->{is_playing})
    {
        undef $cached;
        notice('playback is paused; nothing announced.');
        return;
    }
    my $item = $data->{item};
    unless (ref($item) eq 'HASH' && text_value($item->{type}) && $item->{type} eq 'track'
        && (!exists $data->{currently_playing_type}
            || (text_value($data->{currently_playing_type})
                && $data->{currently_playing_type} eq 'track')))
    {
        undef $cached;
        notice('no song available (ad, episode, or unavailable item).');
        return;
    }
    unless (text_value($item->{name}) && ref($item->{artists}) eq 'ARRAY'
        && @{$item->{artists}})
    {
        notice('track is missing its title or artists.');
        return;
    }
    my @artists;
    for my $artist (@{$item->{artists}})
    {
        unless (ref($artist) eq 'HASH' && text_value($artist->{name}))
        {
            notice('track contains invalid artist metadata.');
            return;
        }
        push @artists, $artist->{name};
    }
    my @parts = (join(', ', @artists), $item->{name});
    for (@parts)
    {
        s/[\x00-\x1f\x7f]/ /g;
        s/[#\-%&\$*+<>()]//g;
        s/^\s+|\s+$//g;
        unless (/\S/)
        {
            notice('artist or title is empty after formatting.');
            return;
        }
    }
    my $song = join ' - ', @parts;
    $song =~ tr/A-Z/a-z/;
    return $song;
}

sub restart_timer
{
    if (defined $timeout_flag)
    {
        Irssi::timeout_remove($timeout_flag);
        undef $timeout_flag;
    }
    if ($polling && $timeout_seconds > 0)
    {
        $timeout_flag = Irssi::timeout_add($timeout_seconds * 1000, 'spotify_poll', '');
    }
}

sub cmd_np
{
    my ($argv) = @_;
    if ($argv =~ /\S/)
    {
        notice('/np takes no username; it uses the authorized Spotify account.');
        return;
    }
    my $track = spotify_get();
    Irssi::active_win()->command("/me np: $track") if defined $track;
}

sub spotify_poll
{
    return unless $polling;
    my $track = spotify_get();
    return unless defined $track;
    return if defined $cached && $cached eq $track;
    if (@channels)
    {
        my $sent = 0;
        for my $channel (Irssi::channels())
        {
            next unless grep { $_ eq $channel->{name} } @channels;
            $channel->command("/me np: $track");
            $sent = 1;
        }
        unless ($sent)
        {
            notice('none of the configured announcement channels are joined.');
            return;
        }
    }
    else
    {
        Irssi::active_win()->command("/me np: $track");
    }
    $cached = $track;
}

sub cmd_spotify
{
    my ($argv) = @_;
    my @arg = split ' ', $argv;
    my $command = shift(@arg) // 'help';
    if ($command eq 'auth' && @arg == 1)
    {
        begin_auth($arg[0]);
    }
    elsif ($command eq 'callback' && @arg == 1)
    {
        finish_auth($arg[0]);
    }
    elsif ($command eq 'start' && !@arg)
    {
        unless ($tokens)
        {
            notice('authorize first with /spotify auth <client_id>.');
            return;
        }
        $polling = 1;
        undef $cached;
        restart_timer();
        notice("polling started (interval: $timeout_seconds seconds; 0 = disabled).");
    }
    elsif (($command eq 'stop' || $command eq 'logout') && !@arg)
    {
        $polling = 0;
        undef $cached;
        restart_timer();
        if ($command eq 'logout')
        {
            undef $tokens;
            undef $pending;
            unless (delete_tokens())
            {
                notice('authorization cleared in memory, but local token deletion failed.');
                return;
            }
            notice('local authorization cleared; revoke app access in Spotify to invalidate tokens.');
        }
        else
        {
            notice('polling stopped.');
        }
    }
    elsif ($command eq 'timeout' && @arg == 1 && $arg[0] =~ /\A[0-9]+\z/)
    {
        $timeout_seconds = $arg[0];
        restart_timer();
        notice("polling interval: $timeout_seconds seconds (0 = disabled).");
    }
    elsif ($command eq 'channel')
    {
        my $action = shift(@arg) // '';
        if ($action eq 'list' && !@arg)
        {
            notice('announcement channels: ' . (@channels ? join(' ', @channels) : 'none specified'));
        }
        elsif (($action eq 'add' || $action eq 'del') && @arg == 1)
        {
            my $channel = $arg[0];
            if ($action eq 'add')
            {
                push @channels, $channel unless grep { $_ eq $channel } @channels;
            }
            else
            {
                @channels = grep { $_ ne $channel } @channels;
            }
            notice("channel $action: $channel");
        }
        else
        {
            notice('use /spotify channel add|del <channel> or /spotify channel list.');
        }
    }
    elsif ($command eq 'proxy' && @arg == 1 && $arg[0] eq 'off')
    {
        $proxy_str = '';
        notice('HTTP proxy disabled.');
    }
    elsif ($command eq 'proxy' && @arg == 2 && $arg[0] !~ m{[/\s]}
        && $arg[1] =~ /\A[0-9]+\z/ && $arg[1] > 0 && $arg[1] <= 65535)
    {
        $proxy_str = "$arg[0]:$arg[1]";
        notice("HTTP proxy set to http://$proxy_str");
    }
    else
    {
        notice('invalid command or arguments.') unless $command eq 'help' && !@arg;
        show_help();
    }
}

load_tokens();
Irssi::command_bind('spotify', 'cmd_spotify');
Irssi::command_bind('np', 'cmd_np');
notice("now playing script v$VERSION loaded; /spotify help for help.");
