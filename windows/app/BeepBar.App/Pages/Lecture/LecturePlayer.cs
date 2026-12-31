using System.Net;
using System.Runtime.InteropServices;
using BeepBar.Core.Interop;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Media;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Media.Streaming.Adaptive;
using HttpStatusCode = Windows.Web.Http.HttpStatusCode;

namespace BeepBar.App;

/// <summary>The player of Windows. Its events come on other threads: only what the page shows goes on to the UI thread.</summary>
internal sealed partial class LecturePlayer(DispatcherQueue queue) : ILecturePlayer
{
    private MediaPlayerElement? _screen;
    private MediaPlayer? _player, _next;
    private AdaptiveMediaSource? _adaptive;
    private MediaSource? _source;
    /// <summary>Counts the streams, so that what an old one still says is not heard.</summary>
    private int _stream;
    private bool _isMuted, _isAwake;
    /// <summary>What it was told last, also before the stream is open.</summary>
    private bool _plays;
    private double _speed;
    /// <summary>The place of the last seek, until the player is there.</summary>
    private double? _seeksTo;

    public event Action<LectureSignal>? Signalled;
    public event Action<PlaybackFailure>? Failed;

    /// <summary>The picture, in a new element: a page has its own.</summary>
    public FrameworkElement Show()
    {
        _screen?.SetMediaPlayer(null);
        _screen = null;
        try
        {
            var screen = new MediaPlayerElement { AreTransportControlsEnabled = false, Stretch = Stretch.Uniform, IsTabStop = false };
            // The first player of the app takes Windows long: it is made while the engine looks for the stream.
            screen.SetMediaPlayer(_player ?? (_next ??= new MediaPlayer()));
            return _screen = screen;
        }
        catch (Exception error) when (HasNoMedia(error)) { return new Grid(); } // Load says so
    }

    /// <summary>Windows N comes without its media features, which are a download of their own.</summary>
    private static bool HasNoMedia(Exception error) => error is COMException or TypeLoadException or NotImplementedException or NotSupportedException or FileNotFoundException;

    public double Position => _player?.PlaybackSession.Position.TotalSeconds ?? 0;
    public double Duration => _player?.PlaybackSession.NaturalDuration.TotalSeconds ?? 0;

    public bool IsMuted
    {
        get => _isMuted;
        set
        {
            _isMuted = value;
            if (_player is not null) _player.IsMuted = value;
        }
    }

    public bool Supports(double speed) => _player?.PlaybackSession.IsSupportedPlaybackRateRange(speed, speed) == true;

    public async void Load(Uri stream, double startAt, double speed, bool plays, bool shows, string title, string course)
    {
        Drop();
        (_plays, _speed) = (plays, speed);
        int number = _stream;
        PlaybackFailure? failure = null;
        try
        {
            _next ??= new MediaPlayer();
            var made = await AdaptiveMediaSource.CreateFromUriAsync(stream);
            if (number != _stream) { made.MediaSource?.Dispose(); return; }
            if (made.Status == AdaptiveMediaSourceCreationStatus.Success) _adaptive = made.MediaSource;
            else if (made.Status != AdaptiveMediaSourceCreationStatus.UnsupportedManifestContentType) failure = made.HttpResponseMessage is { } answer ? Cause(answer.StatusCode) : PlaybackFailure.Recoverable;
        }
        catch (Exception error) when (HasNoMedia(error) || error is IOException or UnauthorizedAccessException or ArgumentException or TimeoutException)
        {
            if (number != _stream) return;
            failure = PlaybackFailure.Unknown;
        }
        if (failure is { } cause) { Failed?.Invoke(cause); return; }

        HttpStatusCode? refused = null;
        if (_adaptive is not null) _adaptive.DownloadFailed += (_, e) => refused = e.HttpResponseMessage?.StatusCode ?? refused;
        // Not every lecture is a list of segments: some are one file.
        _source = _adaptive is null ? MediaSource.CreateFromUri(stream) : MediaSource.CreateFromAdaptiveMediaSource(_adaptive);
        var item = new MediaPlaybackItem(_source);
        var card = item.GetDisplayProperties();
        (card.Type, card.VideoProperties.Title, card.VideoProperties.Subtitle) = (MediaPlaybackType.Video, title, course);
        item.ApplyDisplayProperties(card);

        var player = _player = _next ?? new MediaPlayer();
        _next = null;
        (player.AutoPlay, player.IsMuted) = (false, _isMuted);
        // Its buttons in Windows ask, as the ones of the page do: the address may be old.
        player.CommandManager.IsEnabled = shows;
        player.CommandManager.PlayReceived += (_, e) => { e.Handled = true; Tell(LectureSignal.PlayAsked); };
        player.MediaOpened += (_, _) => On(() =>
        {
            // Windows refuses a rate that the stream does not have; the page then picks the nearest one (#918 A15-F02).
            player.PlaybackSession.PlaybackRate = Supports(_speed) ? _speed : 1;
            if (startAt > 0) player.PlaybackSession.Position = TimeSpan.FromSeconds(startAt);
            Signalled?.Invoke(LectureSignal.Opened);
            if (_plays && number == _stream) player.Play();
        });
        player.MediaEnded += (_, _) => Tell(LectureSignal.Ended);
        player.MediaFailed += (_, e) =>
        {
            // Which of the two events comes first is not said; the error has the answer of the server too (0x80190193 is 403).
            uint code = unchecked((uint)(e.ExtendedErrorCode?.HResult ?? 0));
            var why = refused is { } status ? Cause(status) : code >> 16 == 0x8019 ? Cause((HttpStatusCode)(code & 0xFFFF)) : e.Error == MediaPlayerError.NetworkError ? PlaybackFailure.Recoverable : PlaybackFailure.Unknown;
            On(() =>
            {
                _stream++; // Windows says it twice, and nothing else this stream says matters
                StayAwake(false);
                Failed?.Invoke(why);
            });
        };
        var session = player.PlaybackSession;
        session.PlaybackStateChanged += (_, _) =>
        {
            if (session.PlaybackState switch
                {
                    MediaPlaybackState.Playing => LectureSignal.Playing,
                    MediaPlaybackState.Paused => LectureSignal.Paused,
                    MediaPlaybackState.Buffering => LectureSignal.Waiting,
                    _ => (LectureSignal?)null,
                } is { } signal) Tell(signal);
        };
        session.SeekCompleted += (_, _) => On(() => _seeksTo = null);
        long second = -1;
        session.PositionChanged += (_, _) => // several times a second
        {
            long now = (long)session.Position.TotalSeconds;
            if (Interlocked.Exchange(ref second, now) != now) Tell(LectureSignal.Ticked);
        };
        player.Source = item;
        _screen?.SetMediaPlayer(player);

        void On(Action act) => queue.TryEnqueue(() => { if (number == _stream) act(); });
        void Tell(LectureSignal signal) => On(() =>
        {
            if (signal is LectureSignal.Playing or LectureSignal.Paused or LectureSignal.Ended) StayAwake(signal == LectureSignal.Playing);
            Signalled?.Invoke(signal);
        });
    }

    /// <summary>The Mac's list (RecordingStreamPolicy): a fresh stream helps with an address that is over and with a server in trouble.</summary>
    internal static PlaybackFailure Cause(HttpStatusCode status) =>
        (int)status is 401 or 403 or 404 or 410 or >= 500 and <= 599 ? PlaybackFailure.Recoverable : PlaybackFailure.Unknown;

    public void Play()
    {
        _plays = true;
        _player?.Play();
    }

    public void Pause()
    {
        _plays = false;
        _player?.Pause();
    }

    public void Seek(double position)
    {
        // Paused, a second seek to the place of one still under way leaves the old picture there (#947). A click on
        // the timeline asks twice: when it is pressed, and when it is let go.
        if (_player is null || position == _seeksTo) return;
        _seeksTo = position;
        _player.PlaybackSession.Position = TimeSpan.FromSeconds(position);
    }

    public void SetSpeed(double speed)
    {
        _speed = speed;
        if (_player is not null) _player.PlaybackSession.PlaybackRate = speed;
    }

    public void Unload()
    {
        Drop();
        _screen?.SetMediaPlayer(null);
        _next?.Dispose();
        _next = null;
    }

    private void Drop()
    {
        _stream++;
        _seeksTo = null;
        StayAwake(false);
        if (_player is not null) _screen?.SetMediaPlayer(null);
        _player?.Dispose();
        _source?.Dispose();
        _adaptive?.Dispose();
        (_player, _source, _adaptive) = (null, null, null);
    }

    /// <summary>Nobody touches the mouse during a lecture: Windows would turn the screen off.</summary>
    private void StayAwake(bool on)
    {
        if (_isAwake == on) return;
        _isAwake = on;
        const uint untilChanged = 0x80000000, display = 2, system = 1;
        _ = SetThreadExecutionState(on ? untilChanged | display | system : untilChanged);
    }

    [LibraryImport("kernel32.dll")]
    private static partial uint SetThreadExecutionState(uint flags);
}
