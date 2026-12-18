# SPDX-FileCopyrightText: AIGENERATED/GitHub Copilot
# SPDX-License-Identifier: LicenseRef-OpAiGenerated

use strict;
use warnings;
use utf8;
our ($VERSION, %IRSSI);
use Irssi;
use LWP::UserAgent;
use JSON::PP qw(decode_json encode_json);
use URI;
use Digest::SHA qw(sha256);
use MIME::Base64 qw(encode_base64);
use Fcntl qw(O_RDONLY O_NOFOLLOW S_ISREG S_ISDIR);
use File::Temp qw(tempfile);

$VERSION = '1.2.0';
%IRSSI = (
    authors     => 'Niko Runtti, Esa Mehtätalo, GitHub Copilot',
    name        => 'Spotify now playing',
    description => 'Announces Spotify playback using OAuth PKCE',
    license     => 'LicenseRef-OpAiGenerated',
    changed     => '2026-12-18',
    commands    => 'spotify np nplink',
);

my $redirect_uri = 'http://127.0.0.1:8888/callback';
my $token_dir = Irssi::get_irssi_dir() . '/spotify';
my $token_file = "$token_dir/tokens.json";
my $tokens;
my $pending;
my $timeout_flag;
my $polling = 0;
my $cached;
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
/nplink                        Announce the current song with its Spotify link
Settings are saved with /save: spotify_interval, spotify_channels, spotify_proxy.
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

sub valid_scope
{
    return text_value($_[0])
        && $_[0] =~ /(?:\A| )user-read-(?:currently-playing|playback-state)(?: |\z)/;
}

sub valid_proxy
{
    return $_[0] =~ /\A[^\/\s]+:([0-9]+)\z/ && $1 > 0 && $1 <= 65535;
}

sub interval { Irssi::settings_get_int('spotify_interval') }
sub announce_channels { split ' ', Irssi::settings_get_str('spotify_channels') }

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
    sysopen(my $file, $token_file, O_RDONLY | O_NOFOLLOW)
        or do { notice("cannot open token file: $!"); return };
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
        && valid_scope($data->{scope}))
    {
        notice('invalid saved tokens; authorize again with /spotify auth <client_id>.');
        return;
    }
    $tokens = $data;
}

sub random_string
{
    open(my $file, '<:raw', '/dev/urandom')
        or do { notice("cannot open secure random source: $!"); return };
    my $read = read($file, my $bytes, 48);
    close $file;
    unless (defined $read && $read == 48)
    {
        notice('cannot read secure random source.');
        return;
    }
    return base64url($bytes);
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
    my $proxy = Irssi::settings_get_str('spotify_proxy');
    return $agent if $proxy eq '';
    unless (valid_proxy($proxy))
    {
        # Never fall back to a direct connection when a proxy was requested.
        notice('invalid spotify_proxy setting; use host:port, or empty to disable.');
        return;
    }
    $agent->proxy(['http', 'https'] => "http://$proxy");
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
    my $agent = agent() or return;
    my $response = $agent->post('https://accounts.spotify.com/api/token', $form);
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
    unless (token_value($refresh) && valid_scope($scope))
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
    my $agent = agent() or return;
    my $response;
    for my $attempt (0 .. 1)
    {
        $response = $agent->get('https://api.spotify.com/v1/me/player/currently-playing',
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
        s/[\x00-\x1f\x7f-\x9f\x{2028}\x{2029}]/ /g;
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
    my $urls = $item->{external_urls};
    my $link = ref($urls) eq 'HASH' && defined $urls->{spotify} && !ref($urls->{spotify})
        && $urls->{spotify} =~ m{\Ahttps://open\.spotify\.com/track/[A-Za-z0-9]+\z}
        ? $urls->{spotify} : undef;
    return ($song, $link);
}

sub restart_timer
{
    if (defined $timeout_flag)
    {
        Irssi::timeout_remove($timeout_flag);
        undef $timeout_flag;
    }
    if ($polling && interval() > 0)
    {
        $timeout_flag = Irssi::timeout_add(interval() * 1000, 'spotify_poll', '');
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
    my ($track) = spotify_get();
    Irssi::active_win()->command("/me np: $track") if defined $track;
}

sub cmd_nplink
{
    my ($argv) = @_;
    if ($argv =~ /\S/)
    {
        notice('/nplink takes no arguments.');
        return;
    }
    my ($track, $link) = spotify_get();
    return unless defined $track;
    unless (defined $link)
    {
        notice('no Spotify link available for this track.');
        return;
    }
    Irssi::active_win()->command("/me np: $track $link");
}

sub spotify_poll
{
    return unless $polling;
    my ($track) = spotify_get();
    return unless defined $track;
    return if defined $cached && $cached eq $track;
    my @channels = announce_channels();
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
        notice('polling started (interval: ' . interval() . ' seconds; 0 = disabled).');
    }
    elsif (($command eq 'stop' || $command eq 'logout') && !@arg)
    {
        $polling = 0;
        undef $cached;
        restart_timer();
        return notice('polling stopped.') if $command eq 'stop';
        undef $tokens;
        undef $pending;
        notice(delete_tokens()
            ? 'local authorization cleared; revoke app access in Spotify to invalidate tokens.'
            : 'authorization cleared in memory, but local token deletion failed.');
    }
    elsif ($command eq 'timeout' && @arg == 1 && $arg[0] =~ /\A[0-9]+\z/)
    {
        Irssi::settings_set_int('spotify_interval', $arg[0]);
        restart_timer();
        notice("polling interval: $arg[0] seconds (0 = disabled).");
    }
    elsif ($command eq 'channel')
    {
        my $action = shift(@arg) // '';
        my @channels = announce_channels();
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
            Irssi::settings_set_str('spotify_channels', join(' ', @channels));
            notice("channel $action: $channel");
        }
        else
        {
            notice('use /spotify channel add|del <channel> or /spotify channel list.');
        }
    }
    elsif ($command eq 'proxy' && @arg == 1 && $arg[0] eq 'off')
    {
        Irssi::settings_set_str('spotify_proxy', '');
        notice('HTTP proxy disabled.');
    }
    elsif ($command eq 'proxy' && @arg == 2 && valid_proxy("$arg[0]:$arg[1]"))
    {
        Irssi::settings_set_str('spotify_proxy', "$arg[0]:$arg[1]");
        notice("HTTP proxy set to http://$arg[0]:$arg[1]");
    }
    else
    {
        notice('invalid command or arguments.') unless $command eq 'help' && !@arg;
        show_help();
    }
}

Irssi::settings_add_int('spotify', 'spotify_interval', 120);
Irssi::settings_add_str('spotify', 'spotify_channels', '');
Irssi::settings_add_str('spotify', 'spotify_proxy', '');
# Apply /set spotify_interval right away.
Irssi::signal_add('setup changed', 'restart_timer');
load_tokens();
for my $name ('np', 'nplink')
{
    notice("another script already provides /$name; unload it or both will run.")
        if grep { $_->{cmd} eq $name } Irssi::commands();
}
Irssi::command_bind('spotify', 'cmd_spotify');
Irssi::command_bind('np', 'cmd_np');
Irssi::command_bind('nplink', 'cmd_nplink');
notice("now playing script v$VERSION loaded; /spotify help for help.");
