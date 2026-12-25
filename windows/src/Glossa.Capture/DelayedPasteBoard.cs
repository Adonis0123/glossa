using System.Collections.Concurrent;
using System.Runtime.InteropServices;

namespace Glossa.Capture;

public interface IPasteOfferBoard
{
    uint SequenceNumber { get; }
    bool IsOfferStillOwned { get; }
    long? LastReadAtMs { get; }
    uint LastReaderProcessId { get; }

    ClipboardSnapshot? TryCaptureSnapshot();
    bool OfferText(string text, uint expectedSequenceNumber, out bool mutatedClipboard, uint targetProcessId = 0);
    bool TryRestoreOwnedSnapshot(ClipboardSnapshot snapshot);
    void ClearOffer();
}

// WHY: Hosts a dedicated HWND_MESSAGE window on its own STA pump thread so synchronous WM_RENDERFORMAT
// callbacks never deadlock with the WPF UI thread and reveal the exact millisecond the target app pastes.
public sealed class Win32DelayedPasteOfferBoard : IPasteOfferBoard, IDisposable
{
    private const uint WmAppRunWork = NativeMethods.WM_APP + 21;

    private readonly object _lifecycleLock = new();
    private readonly object _offerLock = new();
    private readonly ConcurrentQueue<Action> _workQueue = new();

    private Thread? _pumpThread;
    private uint _pumpThreadId;
    private nint _hwnd;
    private NativeMethods.WndProcDelegate? _wndProcDelegate;
    private string _className = string.Empty;
    private bool _disposed;

    private string? _pendingText;
    private long _lastReadAtMs = -1;
    private int _lastReaderPid;
    private int _offerOwned;
    private int _offerSequenceNumber;

    public uint SequenceNumber => NativeMethods.GetClipboardSequenceNumber();

    // WHY: Delayed rendering increments Windows' clipboard sequence number inside WM_RENDERFORMAT.
    // Track our own post-offer / post-render sequence plus Win32 clipboard ownership to distinguish self-render from external copies.
    public bool IsOfferStillOwned =>
        Volatile.Read(ref _offerOwned) != 0 &&
        _hwnd != 0 &&
        NativeMethods.GetClipboardOwner() == _hwnd &&
        NativeMethods.GetClipboardSequenceNumber() == unchecked((uint)Volatile.Read(ref _offerSequenceNumber));

    public long? LastReadAtMs
    {
        get
        {
            var tick = Interlocked.Read(ref _lastReadAtMs);
            return tick >= 0 ? tick : null;
        }
    }

    public uint LastReaderProcessId => unchecked((uint)Volatile.Read(ref _lastReaderPid));

    public ClipboardSnapshot? TryCaptureSnapshot()
    {
        EnsurePumpStarted();
        return InvokeOnPumpThread(() => Win32ClipboardBackend.TryCaptureSnapshotWithOwner(_hwnd), fallback: null);
    }

    public bool OfferText(string text, uint expectedSequenceNumber, out bool mutatedClipboard, uint targetProcessId = 0)
    {
        ArgumentNullException.ThrowIfNull(text);
        _ = targetProcessId;
        EnsurePumpStarted();

        var outcome = InvokeOnPumpThread<(bool Success, bool Mutated)>(() =>
        {
            if (_hwnd == 0)
            {
                return (false, false);
            }

            uint excludeId = ClipboardPrivacyFormats.ExcludeFromMonitorProcessingId;
            uint historyId = ClipboardPrivacyFormats.CanIncludeInClipboardHistoryId;
            uint cloudId = ClipboardPrivacyFormats.CanUploadToCloudClipboardId;
            if (excludeId == 0 || historyId == 0 || cloudId == 0)
            {
                return (false, false);
            }

            if (!Win32ClipboardBackend.TryOpenClipboardForHandle(_hwnd))
            {
                return (false, false);
            }

            bool didMutate = false;
            try
            {
                // WHY: Re-check clipboard sequence inside OpenClipboard so a user copy right before EmptyClipboard is never overwritten.
                if (NativeMethods.GetClipboardSequenceNumber() != expectedSequenceNumber)
                {
                    return (false, false);
                }

                if (!NativeMethods.EmptyClipboard())
                {
                    return (false, false);
                }

                didMutate = true;
                Volatile.Write(ref _offerOwned, 1);

                if (!Win32ClipboardBackend.WritePrivacyExclusionsLocked(excludeId, historyId, cloudId))
                {
                    Volatile.Write(ref _offerSequenceNumber, unchecked((int)NativeMethods.GetClipboardSequenceNumber()));
                    return (false, true);
                }

                lock (_offerLock)
                {
                    _pendingText = text;
                }

                Interlocked.Exchange(ref _lastReadAtMs, -1);
                Volatile.Write(ref _lastReaderPid, 0);

                // WHY: Passing NULL for CF_UNICODETEXT registers delayed rendering; Windows sends WM_RENDERFORMAT
                // when a consumer actually reads the clipboard, proving the paste arrived.
                Marshal.SetLastPInvokeError(0);
                _ = NativeMethods.SetClipboardData(NativeMethods.CF_UNICODETEXT, 0);
                bool ok = Marshal.GetLastPInvokeError() == 0;
                Volatile.Write(ref _offerSequenceNumber, unchecked((int)NativeMethods.GetClipboardSequenceNumber()));
                return (ok, true);
            }
            finally
            {
                _ = NativeMethods.CloseClipboard();
                if (didMutate && Volatile.Read(ref _offerOwned) != 0 && NativeMethods.GetClipboardOwner() == _hwnd)
                {
                    Volatile.Write(ref _offerSequenceNumber, unchecked((int)NativeMethods.GetClipboardSequenceNumber()));
                }
            }
        }, fallback: (false, false));

        mutatedClipboard = outcome.Mutated;
        return outcome.Success;
    }

    public bool TryRestoreOwnedSnapshot(ClipboardSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(snapshot);
        EnsurePumpStarted();
        var restored = InvokeOnPumpThread(
            () => Win32ClipboardBackend.TryRestoreSnapshotWithOwner(
                _hwnd,
                snapshot,
                expectedSequenceNumber: 0,
                attachPrivacyExclusions: true,
                verifyInsideLock: () =>
                    Volatile.Read(ref _offerOwned) != 0 &&
                    _hwnd != 0 &&
                    NativeMethods.GetClipboardOwner() == _hwnd &&
                    NativeMethods.GetClipboardSequenceNumber() == unchecked((uint)Volatile.Read(ref _offerSequenceNumber))),
            fallback: false);
        ClearOffer();
        return restored;
    }

    public void ClearOffer()
    {
        Volatile.Write(ref _offerOwned, 0);
        lock (_offerLock)
        {
            _pendingText = null;
        }
    }

    private void EnsurePumpStarted()
    {
        lock (_lifecycleLock)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            if (_pumpThread is { IsAlive: true } && _hwnd != 0)
            {
                return;
            }

            using var ready = new ManualResetEventSlim(false);
            _pumpThread = new Thread(() => RunPump(ready))
            {
                Name = "Glossa.DelayedClipboardOffer",
                IsBackground = true,
            };
            _pumpThread.SetApartmentState(ApartmentState.STA);
            _pumpThread.Start();
            ready.Wait(TimeSpan.FromSeconds(3));
        }
    }

    private T InvokeOnPumpThread<T>(Func<T> action, T fallback)
    {
        if (_disposed || _hwnd == 0)
        {
            return fallback;
        }

        if (NativeMethods.GetCurrentThreadId() == Volatile.Read(ref _pumpThreadId))
        {
            return action();
        }

        using var done = new ManualResetEventSlim(false);
        T result = fallback;
        _workQueue.Enqueue(() =>
        {
            try
            {
                result = action();
            }
            finally
            {
                done.Set();
            }
        });

        if (!NativeMethods.PostMessageW(_hwnd, WmAppRunWork, 0, 0))
        {
            return fallback;
        }

        return done.Wait(TimeSpan.FromSeconds(3)) ? result : fallback;
    }

    private void RunPump(ManualResetEventSlim ready)
    {
        Volatile.Write(ref _pumpThreadId, NativeMethods.GetCurrentThreadId());
        _ = NativeMethods.PeekMessageW(out _, 0, 0, 0, 0);

        _wndProcDelegate = WndProc;
        _className = $"GlossaDelayedClip_{Environment.ProcessId}_{Guid.NewGuid():N}";
        nint hInst = NativeMethods.GetModuleHandleW(null);
        var wndClass = new NativeMethods.WNDCLASSEXW
        {
            cbSize = (uint)Marshal.SizeOf<NativeMethods.WNDCLASSEXW>(),
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_wndProcDelegate),
            hInstance = hInst,
            lpszClassName = _className,
        };

        _ = NativeMethods.RegisterClassExW(ref wndClass);
        _hwnd = NativeMethods.CreateWindowExW(
            0,
            _className,
            string.Empty,
            0,
            0, 0, 0, 0,
            NativeMethods.HWND_MESSAGE,
            0,
            hInst,
            0);

        ready.Set();

        try
        {
            while (NativeMethods.GetMessageW(out var msg, 0, 0, 0) > 0)
            {
                NativeMethods.TranslateMessage(ref msg);
                NativeMethods.DispatchMessageW(ref msg);
            }
        }
        finally
        {
            if (_hwnd != 0)
            {
                _ = NativeMethods.DestroyWindow(_hwnd);
                _hwnd = 0;
            }

            Volatile.Write(ref _pumpThreadId, 0);
            GC.KeepAlive(_wndProcDelegate);
        }
    }

    private nint WndProc(nint hwnd, uint msg, nuint wParam, nint lParam)
    {
        switch (msg)
        {
            case WmAppRunWork:
                while (_workQueue.TryDequeue(out var work))
                {
                    work();
                }

                return 0;

            case NativeMethods.WM_RENDERFORMAT:
                if ((uint)wParam == NativeMethods.CF_UNICODETEXT)
                {
                    RenderUnicodeTextForConsumer(recordRead: true);
                }

                return 0;

            case NativeMethods.WM_RENDERALLFORMATS:
                if (NativeMethods.GetClipboardOwner() == hwnd && Win32ClipboardBackend.TryOpenClipboardForHandle(hwnd))
                {
                    try
                    {
                        if (NativeMethods.GetClipboardOwner() == hwnd)
                        {
                            RenderUnicodeTextForConsumer(recordRead: false);
                        }
                    }
                    finally
                    {
                        _ = NativeMethods.CloseClipboard();
                    }
                }

                return 0;

            case NativeMethods.WM_DESTROYCLIPBOARD:
                ClearOffer();
                return 0;
        }

        return NativeMethods.DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    private void RenderUnicodeTextForConsumer(bool recordRead)
    {
        string? text;
        lock (_offerLock)
        {
            text = _pendingText;
        }

        if (recordRead)
        {
            uint readerPid = 0;
            nint readerHwnd = NativeMethods.GetOpenClipboardWindow();
            if (readerHwnd != 0)
            {
                _ = NativeMethods.GetWindowThreadProcessId(readerHwnd, out readerPid);
            }

            Volatile.Write(ref _lastReaderPid, unchecked((int)readerPid));
            Interlocked.Exchange(ref _lastReadAtMs, Environment.TickCount64);
        }

        if (text is null)
        {
            return;
        }

        // WHY: Inside WM_RENDERFORMAT the consumer already holds the clipboard open; call SetClipboardData directly
        // and update our tracked offer sequence number so delayed rendering does not look like an external copy.
        byte[] bytes = InMemoryClipboardBackend.EncodeNullTerminatedUtf16(text);
        if (Win32ClipboardBackend.WriteGlobalBytesLocked(NativeMethods.CF_UNICODETEXT, bytes))
        {
            Volatile.Write(ref _offerSequenceNumber, unchecked((int)NativeMethods.GetClipboardSequenceNumber()));
        }
    }

    public void Dispose()
    {
        Thread? thread;
        uint tid;
        lock (_lifecycleLock)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            thread = _pumpThread;
            tid = Volatile.Read(ref _pumpThreadId);
            _pumpThread = null;
        }

        ClearOffer();
        if (tid != 0)
        {
            _ = NativeMethods.PostThreadMessageW(tid, NativeMethods.WM_QUIT, 0, 0);
        }

        thread?.Join(TimeSpan.FromSeconds(2));
    }
}
