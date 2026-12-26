using System.Runtime.InteropServices;
using Glossa.Core.Generated;

namespace Glossa.Capture;

public interface ISpeechAudioPlayer : IDisposable
{
    void Start(int sampleRate, Action onDrain);
    void Enqueue(ReadOnlySpan<float> samples);
    void FinishScheduling();
    void Stop();
}

// WHY: Stream PCM16 audio directly from RAM through Win32 waveOut with zero disk writes or extra NuGet packages.
public sealed unsafe class WaveOutPcmAudioPlayer : ISpeechAudioPlayer
{
    private const uint CallbackFunction = 0x00030000;
    private const uint WomDone = 0x3BD;
    private const uint WaveMapper = 0xFFFFFFFF;
    private const ushort WaveFormatPcm = 1;

    private readonly object _lock = new();
    private readonly WaveOutProc _callbackDelegate;
    private readonly Dictionary<nint, PendingBuffer> _inFlight = [];
    private nint _hWaveOut;
    private int _sampleRate;
    private long _sessionId;
    private bool _finishedScheduling;
    private bool _isFirstChunk;
    private Action? _onDrain;
    private bool _disposed;

    public WaveOutPcmAudioPlayer()
    {
        _callbackDelegate = OnWaveOutMessage;
    }

    public void Start(int sampleRate, Action onDrain)
    {
        if (sampleRate <= 0) throw new ArgumentOutOfRangeException(nameof(sampleRate));
        Stop();

        lock (_lock)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            _sessionId++;
            _finishedScheduling = false;
            _isFirstChunk = true;
            _onDrain = onDrain;

            if (_hWaveOut == 0 || _sampleRate != sampleRate)
            {
                CloseDeviceLocked();
                var fmt = new WaveFormatEx
                {
                    FormatTag = WaveFormatPcm,
                    Channels = 1,
                    SamplesPerSec = (uint)sampleRate,
                    BitsPerSample = 16,
                    BlockAlign = 2,
                    AvgBytesPerSec = (uint)(sampleRate * 2),
                    ExtraSize = 0,
                };
                int mm = waveOutOpen(
                    out nint handle,
                    WaveMapper,
                    ref fmt,
                    Marshal.GetFunctionPointerForDelegate(_callbackDelegate),
                    0,
                    CallbackFunction);
                if (mm != 0 || handle == 0)
                {
                    throw new InvalidOperationException($"waveOutOpen failed with code {mm}.");
                }
                _hWaveOut = handle;
                _sampleRate = sampleRate;
            }
        }
    }

    public void Enqueue(ReadOnlySpan<float> samples)
    {
        if (samples.IsEmpty) return;

        lock (_lock)
        {
            if (_disposed || _hWaveOut == 0) return;
            float[] copy = samples.ToArray();
            if (_isFirstChunk)
            {
                _isFirstChunk = false;
                ApplyFadeIn(copy, _sampleRate, durationMs: 5);
            }

            byte[] pcmBytes = FloatToPcm16Le(copy);
            var dataHandle = GCHandle.Alloc(pcmBytes, GCHandleType.Pinned);
            nint hdrPtr = Marshal.AllocHGlobal(Marshal.SizeOf<WaveHdr>());
            try
            {
                var hdr = new WaveHdr
                {
                    Data = dataHandle.AddrOfPinnedObject(),
                    BufferLength = (uint)pcmBytes.Length,
                };
                Marshal.StructureToPtr(hdr, hdrPtr, false);

                int prep = waveOutPrepareHeader(_hWaveOut, hdrPtr, (uint)Marshal.SizeOf<WaveHdr>());
                if (prep != 0) throw new InvalidOperationException($"waveOutPrepareHeader failed: {prep}");

                _inFlight[hdrPtr] = new PendingBuffer(_sessionId, dataHandle);
                int write = waveOutWrite(_hWaveOut, hdrPtr, (uint)Marshal.SizeOf<WaveHdr>());
                if (write != 0)
                {
                    _inFlight.Remove(hdrPtr);
                    waveOutUnprepareHeader(_hWaveOut, hdrPtr, (uint)Marshal.SizeOf<WaveHdr>());
                    throw new InvalidOperationException($"waveOutWrite failed: {write}");
                }
            }
            catch
            {
                if (dataHandle.IsAllocated) dataHandle.Free();
                Marshal.FreeHGlobal(hdrPtr);
                throw;
            }
        }
    }

    public void FinishScheduling()
    {
        Action? toInvoke = null;
        lock (_lock)
        {
            _finishedScheduling = true;
            if (_inFlight.Count == 0)
            {
                toInvoke = _onDrain;
                _onDrain = null;
            }
        }
        toInvoke?.Invoke();
    }

    public void Stop()
    {
        nint deviceToReset = 0;
        lock (_lock)
        {
            _sessionId++;
            _finishedScheduling = false;
            _onDrain = null;
            deviceToReset = _hWaveOut;
        }

        if (deviceToReset != 0)
        {
            // WHY: Call waveOutReset outside _lock because winmm synchronously delivers WOM_DONE callbacks.
            try { _ = waveOutReset(deviceToReset); } catch { }
        }
    }

    private void OnWaveOutMessage(nint hwo, uint uMsg, nuint dwInstance, nuint dwParam1, nuint dwParam2)
    {
        if (uMsg != WomDone || dwParam1 == 0) return;
        nint hdrPtr = (nint)dwParam1;

        PendingBuffer? completed = null;
        Action? toInvoke = null;
        lock (_lock)
        {
            if (_inFlight.Remove(hdrPtr, out var pending))
            {
                completed = pending;
                if (_finishedScheduling && _inFlight.Count == 0 && pending.SessionId == _sessionId)
                {
                    toInvoke = _onDrain;
                    _onDrain = null;
                }
            }
        }

        if (completed is not null)
        {
            try { _ = waveOutUnprepareHeader(hwo, hdrPtr, (uint)Marshal.SizeOf<WaveHdr>()); } catch { }
            if (completed.Value.DataHandle.IsAllocated) completed.Value.DataHandle.Free();
            Marshal.FreeHGlobal(hdrPtr);
        }

        if (toInvoke is not null)
        {
            ThreadPool.QueueUserWorkItem(_ => toInvoke());
        }
    }

    private void CloseDeviceLocked()
    {
        if (_hWaveOut == 0) return;
        nint old = _hWaveOut;
        _hWaveOut = 0;
        _sampleRate = 0;
        try { _ = waveOutReset(old); } catch { }
        try { _ = waveOutClose(old); } catch { }
    }

    public void Dispose()
    {
        nint device = 0;
        lock (_lock)
        {
            if (_disposed) return;
            _disposed = true;
            _sessionId++;
            _onDrain = null;
            device = _hWaveOut;
            _hWaveOut = 0;
        }
        if (device != 0)
        {
            try { _ = waveOutReset(device); } catch { }
            try { _ = waveOutClose(device); } catch { }
        }
    }

    public static void ApplyFadeIn(float[] samples, int sampleRate, int durationMs = 5)
    {
        int count = Math.Min(samples.Length, Math.Max(1, sampleRate * durationMs / 1000));
        if (count <= 1) return;
        for (int i = 0; i < count; i++) samples[i] *= (float)i / count;
    }

    public static void ApplyFadeOut(float[] samples, int sampleRate, int durationMs = EngineDefaults.SpeechFadeOutMs)
    {
        int count = Math.Min(samples.Length, Math.Max(1, sampleRate * durationMs / 1000));
        if (count <= 1) return;
        int start = samples.Length - count;
        for (int i = 0; i < count; i++) samples[start + i] *= (float)(count - 1 - i) / count;
    }

    public static byte[] FloatToPcm16Le(ReadOnlySpan<float> samples)
    {
        byte[] bytes = new byte[samples.Length * 2];
        for (int i = 0; i < samples.Length; i++)
        {
            float clamped = Math.Clamp(samples[i], -1.0f, 1.0f);
            short s = (short)Math.Round(clamped * 32767.0f);
            bytes[i * 2] = (byte)(s & 0xFF);
            bytes[i * 2 + 1] = (byte)((s >> 8) & 0xFF);
        }
        return bytes;
    }

    private readonly record struct PendingBuffer(long SessionId, GCHandle DataHandle);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate void WaveOutProc(nint hwo, uint uMsg, nuint dwInstance, nuint dwParam1, nuint dwParam2);

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct WaveFormatEx
    {
        public ushort FormatTag;
        public ushort Channels;
        public uint SamplesPerSec;
        public uint AvgBytesPerSec;
        public ushort BlockAlign;
        public ushort BitsPerSample;
        public ushort ExtraSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WaveHdr
    {
        public nint Data;
        public uint BufferLength;
        public uint BytesRecorded;
        public nuint User;
        public uint Flags;
        public uint Loops;
        public nint Next;
        public nuint Reserved;
    }

    [DllImport("winmm.dll")]
    private static extern int waveOutOpen(out nint phwo, uint uDeviceID, ref WaveFormatEx pwfx, nint dwCallback, nuint dwInstance, uint fdwOpen);

    [DllImport("winmm.dll")]
    private static extern int waveOutPrepareHeader(nint hwo, nint pwh, uint cbwh);

    [DllImport("winmm.dll")]
    private static extern int waveOutUnprepareHeader(nint hwo, nint pwh, uint cbwh);

    [DllImport("winmm.dll")]
    private static extern int waveOutWrite(nint hwo, nint pwh, uint cbwh);

    [DllImport("winmm.dll")]
    private static extern int waveOutReset(nint hwo);

    [DllImport("winmm.dll")]
    private static extern int waveOutClose(nint hwo);
}
