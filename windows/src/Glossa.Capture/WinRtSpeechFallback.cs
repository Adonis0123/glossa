using System.Runtime.InteropServices;
using Glossa.Core;

namespace Glossa.Capture;

// WHY: Use official WinRT Windows.Media.SpeechSynthesis (OneCore) via COM interop so OneCore voices actually speak.
internal static unsafe class WinRtSpeechFallback
{
    private const string SpeechSynthesizerClass = "Windows.Media.SpeechSynthesis.SpeechSynthesizer";
    private const string BufferClass = "Windows.Storage.Streams.Buffer";

    private static readonly Guid IidIActivationFactory = new("00000035-0000-0000-C000-000000000046");
    private static readonly Guid IidIInstalledVoicesStatic = new("7D526ECC-7533-4C3F-85BE-888C2BAEEBDC");
    private static readonly Guid IidISpeechSynthesizer = new("CE9F7C76-97F4-4CED-AD68-D51C458E45C6");
    private static readonly Guid IidISpeechSynthesizer2 = new("A7C5ECB2-4339-4D6A-BBF8-C7A4F1544C2E");
    private static readonly Guid IidISpeechSynthesizerOptions = new("A0E237B2-2B2F-4926-A22C-A95B1C675E9E");
    private static readonly Guid IidISpeechSynthesizerOptions2 = new("1CBDBD83-EEBB-4A0C-A68F-1F53D9992D2E");
    private static readonly Guid IidIAsyncInfo = new("00000036-0000-0000-C000-000000000046");
    private static readonly Guid IidIRandomAccessStream = new("905A0FE1-BC53-11DF-8C49-001E4FC686DA");
    private static readonly Guid IidIInputStream = new("905A0FE2-BC53-11DF-8C49-001E4FC686DA");
    private static readonly Guid IidIBufferFactory = new("71AF914D-C10F-484B-BC50-14BC623B3A27");
    private static readonly Guid IidIBufferByteAccess = new("905A0FEF-BC53-11DF-8C49-001E4FC686DA");

    public static List<SpeechVoiceInfo> EnumerateVoices()
    {
        var result = new List<SpeechVoiceInfo>();
        nint hClass = 0;
        nint statics = 0;
        nint voicesView = 0;
        try
        {
            if (NativeMethods.WindowsCreateString(SpeechSynthesizerClass, (uint)SpeechSynthesizerClass.Length, out hClass) < 0 || hClass == 0)
            {
                return result;
            }

            Guid iid = IidIInstalledVoicesStatic;
            if (NativeMethods.RoGetActivationFactory(hClass, ref iid, out statics) < 0 || statics == 0)
            {
                return result;
            }

            nint* vt = *(nint**)statics;
            var getAllVoices = (delegate* unmanaged[Stdcall]<nint, nint*, int>)vt[6];
            if (getAllVoices(statics, &voicesView) < 0 || voicesView == 0) return result;

            nint* listVt = *(nint**)voicesView;
            var getSize = (delegate* unmanaged[Stdcall]<nint, uint*, int>)listVt[7];
            var getAt = (delegate* unmanaged[Stdcall]<nint, uint, nint*, int>)listVt[6];
            uint count = 0;
            if (getSize(voicesView, &count) < 0) return result;

            for (uint i = 0; i < count; i++)
            {
                nint voicePtr = 0;
                if (getAt(voicesView, i, &voicePtr) < 0 || voicePtr == 0) continue;
                try
                {
                    var info = ReadVoiceInfo(voicePtr);
                    if (info is not null) result.Add(info);
                }
                finally
                {
                    Marshal.Release(voicePtr);
                }
            }
        }
        catch
        {
        }
        finally
        {
            if (voicesView != 0) Marshal.Release(voicesView);
            if (statics != 0) Marshal.Release(statics);
            if (hClass != 0) NativeMethods.WindowsDeleteString(hClass);
        }

        return result;
    }

    public static SpeechAudioClip? TrySynthesizeToClip(string text, string? voiceId, double speakingRate, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        nint hClass = 0;
        nint factory = 0;
        nint synth = 0;
        nint synthIface = 0;
        nint hText = 0;
        nint asyncOp = 0;
        nint stream = 0;
        try
        {
            if (NativeMethods.WindowsCreateString(SpeechSynthesizerClass, (uint)SpeechSynthesizerClass.Length, out hClass) < 0 || hClass == 0)
            {
                return null;
            }

            Guid actIid = IidIActivationFactory;
            if (NativeMethods.RoGetActivationFactory(hClass, ref actIid, out factory) < 0 || factory == 0)
            {
                return null;
            }

            nint* factVt = *(nint**)factory;
            var activateInstance = (delegate* unmanaged[Stdcall]<nint, nint*, int>)factVt[6];
            if (activateInstance(factory, &synth) < 0 || synth == 0) return null;

            Guid synthIid = IidISpeechSynthesizer;
            if (Marshal.QueryInterface(synth, ref synthIid, out synthIface) < 0 || synthIface == 0) return null;

            if (!string.IsNullOrWhiteSpace(voiceId))
            {
                TryApplyVoice(hClass, synthIface, voiceId);
            }

            TryApplySpeakingRate(synth, speakingRate);

            if (NativeMethods.WindowsCreateString(text, (uint)text.Length, out hText) < 0 || hText == 0) return null;

            nint* synthVt = *(nint**)synthIface;
            var synthTextAsync = (delegate* unmanaged[Stdcall]<nint, nint, nint*, int>)synthVt[6];
            if (synthTextAsync(synthIface, hText, &asyncOp) < 0 || asyncOp == 0) return null;

            if (!WaitForAsync(asyncOp, ct)) return null;

            nint* opVt = *(nint**)asyncOp;
            var getResults = (delegate* unmanaged[Stdcall]<nint, nint*, int>)opVt[8];
            if (getResults(asyncOp, &stream) < 0 || stream == 0) return null;

            byte[]? wavBytes = ReadWinRtStream(stream, ct);
            if (wavBytes is null || wavBytes.Length <= 44) return null;
            return ParseWavToClip(wavBytes);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch
        {
            return null;
        }
        finally
        {
            if (stream != 0) Marshal.Release(stream);
            if (asyncOp != 0) Marshal.Release(asyncOp);
            if (hText != 0) NativeMethods.WindowsDeleteString(hText);
            if (synthIface != 0) Marshal.Release(synthIface);
            if (synth != 0) Marshal.Release(synth);
            if (factory != 0) Marshal.Release(factory);
            if (hClass != 0) NativeMethods.WindowsDeleteString(hClass);
        }
    }

    private static SpeechVoiceInfo? ReadVoiceInfo(nint voicePtr)
    {
        nint* vt = *(nint**)voicePtr;
        var getDisplayName = (delegate* unmanaged[Stdcall]<nint, nint*, int>)vt[6];
        var getId = (delegate* unmanaged[Stdcall]<nint, nint*, int>)vt[7];
        var getLanguage = (delegate* unmanaged[Stdcall]<nint, nint*, int>)vt[8];

        string name = ReadHString(voicePtr, getDisplayName);
        string id = ReadHString(voicePtr, getId);
        string lang = ReadHString(voicePtr, getLanguage);
        if (string.IsNullOrWhiteSpace(name) || string.IsNullOrWhiteSpace(lang)) return null;
        if (string.IsNullOrWhiteSpace(id)) id = name;
        return new SpeechVoiceInfo(
            Id: id,
            Name: name,
            CultureName: lang,
            NormalizedLanguageId: SpeechLanguageMapper.NormalizeLanguageTag(lang),
            IsDirectlySelectableInSapi: true);
    }

    private static string ReadHString(nint obj, delegate* unmanaged[Stdcall]<nint, nint*, int> getter)
    {
        nint h = 0;
        if (getter(obj, &h) < 0 || h == 0) return string.Empty;
        try
        {
            nint ptr = NativeMethods.WindowsGetStringRawBuffer(h, out uint len);
            return ptr == 0 || len == 0 ? string.Empty : Marshal.PtrToStringUni(ptr, (int)len) ?? string.Empty;
        }
        finally
        {
            NativeMethods.WindowsDeleteString(h);
        }
    }

    private static void TryApplyVoice(nint hClass, nint synthIface, string targetVoiceId)
    {
        nint statics = 0;
        nint voicesView = 0;
        try
        {
            Guid iid = IidIInstalledVoicesStatic;
            if (NativeMethods.RoGetActivationFactory(hClass, ref iid, out statics) < 0 || statics == 0) return;
            nint* vt = *(nint**)statics;
            var getAll = (delegate* unmanaged[Stdcall]<nint, nint*, int>)vt[6];
            if (getAll(statics, &voicesView) < 0 || voicesView == 0) return;
            nint* listVt = *(nint**)voicesView;
            var getSize = (delegate* unmanaged[Stdcall]<nint, uint*, int>)listVt[7];
            var getAt = (delegate* unmanaged[Stdcall]<nint, uint, nint*, int>)listVt[6];
            uint count = 0;
            if (getSize(voicesView, &count) < 0) return;

            for (uint i = 0; i < count; i++)
            {
                nint voicePtr = 0;
                if (getAt(voicesView, i, &voicePtr) < 0 || voicePtr == 0) continue;
                try
                {
                    var info = ReadVoiceInfo(voicePtr);
                    if (info is not null &&
                        (string.Equals(info.Id, targetVoiceId, StringComparison.OrdinalIgnoreCase) ||
                         string.Equals(info.Name, targetVoiceId, StringComparison.OrdinalIgnoreCase)))
                    {
                        nint* synthVt = *(nint**)synthIface;
                        var putVoice = (delegate* unmanaged[Stdcall]<nint, nint, int>)synthVt[8];
                        _ = putVoice(synthIface, voicePtr);
                        return;
                    }
                }
                finally
                {
                    Marshal.Release(voicePtr);
                }
            }
        }
        finally
        {
            if (voicesView != 0) Marshal.Release(voicesView);
            if (statics != 0) Marshal.Release(statics);
        }
    }

    private static void TryApplySpeakingRate(nint synth, double rate)
    {
        if (Math.Abs(rate - 1.0) < 0.01) return;
        nint synth2 = 0;
        nint options = 0;
        nint options2 = 0;
        try
        {
            Guid s2 = IidISpeechSynthesizer2;
            if (Marshal.QueryInterface(synth, ref s2, out synth2) < 0 || synth2 == 0) return;
            nint* s2Vt = *(nint**)synth2;
            var getOptions = (delegate* unmanaged[Stdcall]<nint, nint*, int>)s2Vt[6];
            if (getOptions(synth2, &options) < 0 || options == 0) return;
            Guid o2 = IidISpeechSynthesizerOptions2;
            if (Marshal.QueryInterface(options, ref o2, out options2) < 0 || options2 == 0) return;
            nint* o2Vt = *(nint**)options2;
            var putSpeakingRate = (delegate* unmanaged[Stdcall]<nint, double, int>)o2Vt[9];
            _ = putSpeakingRate(options2, Math.Clamp(rate, 0.5, 6.0));
        }
        finally
        {
            if (options2 != 0) Marshal.Release(options2);
            if (options != 0) Marshal.Release(options);
            if (synth2 != 0) Marshal.Release(synth2);
        }
    }

    private static byte[]? ReadWinRtStream(nint streamObj, CancellationToken ct)
    {
        nint ras = 0;
        nint inputStream = 0;
        nint hBufClass = 0;
        nint bufFactory = 0;
        nint winRtBuffer = 0;
        nint readOp = 0;
        nint resultBuf = 0;
        nint byteAccess = 0;
        try
        {
            Guid rasIid = IidIRandomAccessStream;
            if (Marshal.QueryInterface(streamObj, ref rasIid, out ras) < 0 || ras == 0) return null;
            nint* rasVt = *(nint**)ras;
            var getSize = (delegate* unmanaged[Stdcall]<nint, ulong*, int>)rasVt[6];
            var seek = (delegate* unmanaged[Stdcall]<nint, ulong, int>)rasVt[10];
            ulong size = 0;
            if (getSize(ras, &size) < 0 || size == 0 || size > 32 * 1024 * 1024) return null;
            _ = seek(ras, 0);

            Guid inIid = IidIInputStream;
            if (Marshal.QueryInterface(streamObj, ref inIid, out inputStream) < 0 || inputStream == 0) return null;

            if (NativeMethods.WindowsCreateString(BufferClass, (uint)BufferClass.Length, out hBufClass) < 0 || hBufClass == 0) return null;
            Guid bfIid = IidIBufferFactory;
            if (NativeMethods.RoGetActivationFactory(hBufClass, ref bfIid, out bufFactory) < 0 || bufFactory == 0) return null;
            nint* bfVt = *(nint**)bufFactory;
            var createBuf = (delegate* unmanaged[Stdcall]<nint, uint, nint*, int>)bfVt[6];
            if (createBuf(bufFactory, (uint)size, &winRtBuffer) < 0 || winRtBuffer == 0) return null;

            nint* inVt = *(nint**)inputStream;
            var readAsync = (delegate* unmanaged[Stdcall]<nint, nint, uint, uint, nint*, int>)inVt[6];
            if (readAsync(inputStream, winRtBuffer, (uint)size, 0, &readOp) < 0 || readOp == 0) return null;
            if (!WaitForAsync(readOp, ct)) return null;

            nint* opVt = *(nint**)readOp;
            var getResults = (delegate* unmanaged[Stdcall]<nint, nint*, int>)opVt[10];
            if (getResults(readOp, &resultBuf) < 0 || resultBuf == 0) return null;

            nint* bVt = *(nint**)resultBuf;
            var getLen = (delegate* unmanaged[Stdcall]<nint, uint*, int>)bVt[7];
            uint actualLen = 0;
            if (getLen(resultBuf, &actualLen) < 0 || actualLen == 0) return null;

            Guid baIid = IidIBufferByteAccess;
            if (Marshal.QueryInterface(resultBuf, ref baIid, out byteAccess) < 0 || byteAccess == 0) return null;
            nint* baVt = *(nint**)byteAccess;
            var getRawPtr = (delegate* unmanaged[Stdcall]<nint, nint*, int>)baVt[3];
            nint dataPtr = 0;
            if (getRawPtr(byteAccess, &dataPtr) < 0 || dataPtr == 0) return null;

            byte[] managed = new byte[actualLen];
            Marshal.Copy(dataPtr, managed, 0, (int)actualLen);
            return managed;
        }
        finally
        {
            if (byteAccess != 0) Marshal.Release(byteAccess);
            if (resultBuf != 0) Marshal.Release(resultBuf);
            if (readOp != 0) Marshal.Release(readOp);
            if (winRtBuffer != 0) Marshal.Release(winRtBuffer);
            if (bufFactory != 0) Marshal.Release(bufFactory);
            if (hBufClass != 0) NativeMethods.WindowsDeleteString(hBufClass);
            if (inputStream != 0) Marshal.Release(inputStream);
            if (ras != 0) Marshal.Release(ras);
        }
    }

    private static bool WaitForAsync(nint asyncOp, CancellationToken ct)
    {
        nint asyncInfo = 0;
        Guid infoIid = IidIAsyncInfo;
        if (Marshal.QueryInterface(asyncOp, ref infoIid, out asyncInfo) < 0 || asyncInfo == 0) return false;
        try
        {
            nint* vt = *(nint**)asyncInfo;
            var getStatus = (delegate* unmanaged[Stdcall]<nint, int*, int>)vt[7];
            var cancel = (delegate* unmanaged[Stdcall]<nint, int>)vt[9];
            var deadline = Environment.TickCount64 + 8000;
            while (Environment.TickCount64 < deadline)
            {
                if (ct.IsCancellationRequested)
                {
                    _ = cancel(asyncInfo);
                    ct.ThrowIfCancellationRequested();
                }
                int status = 0;
                if (getStatus(asyncInfo, &status) < 0) return false;
                if (status == 1) return true;
                if (status is 2 or 3) return false;
                Thread.Sleep(4);
            }
            _ = cancel(asyncInfo);
            return false;
        }
        finally
        {
            Marshal.Release(asyncInfo);
        }
    }

    internal static SpeechAudioClip? ParseWavToClip(ReadOnlySpan<byte> wav)
    {
        if (wav.Length < 44 || wav[0] != (byte)'R' || wav[1] != (byte)'I' || wav[2] != (byte)'F' || wav[3] != (byte)'F')
        {
            return null;
        }

        int channels = 1;
        int sampleRate = 16000;
        int bitsPerSample = 16;
        int offset = 12;

        while (offset + 8 <= wav.Length)
        {
            uint chunkSize = BitConverter.ToUInt32(wav.Slice(offset + 4, 4));
            bool isFmt = wav[offset] == (byte)'f' && wav[offset + 1] == (byte)'m' && wav[offset + 2] == (byte)'t' && wav[offset + 3] == (byte)' ';
            bool isData = wav[offset] == (byte)'d' && wav[offset + 1] == (byte)'a' && wav[offset + 2] == (byte)'t' && wav[offset + 3] == (byte)'a';
            int payloadStart = offset + 8;
            int payloadLen = (int)Math.Min(chunkSize, (uint)Math.Max(0, wav.Length - payloadStart));

            if (isFmt && payloadLen >= 16)
            {
                channels = BitConverter.ToUInt16(wav.Slice(payloadStart + 2, 2));
                sampleRate = (int)BitConverter.ToUInt32(wav.Slice(payloadStart + 4, 4));
                bitsPerSample = BitConverter.ToUInt16(wav.Slice(payloadStart + 14, 2));
            }
            else if (isData && payloadLen >= 2 && bitsPerSample == 16 && channels >= 1)
            {
                var data = wav.Slice(payloadStart, payloadLen);
                int frames = data.Length / (2 * channels);
                float[] samples = new float[frames];
                for (int i = 0; i < frames; i++)
                {
                    int byteIdx = i * 2 * channels;
                    short s = (short)(data[byteIdx] | (data[byteIdx + 1] << 8));
                    samples[i] = s / 32768.0f;
                }
                return new SpeechAudioClip(samples, sampleRate > 0 ? sampleRate : 16000);
            }

            offset = payloadStart + payloadLen + (payloadLen & 1);
        }

        return null;
    }
}
