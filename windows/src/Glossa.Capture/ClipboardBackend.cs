using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace Glossa.Capture;

// WHY: ADR-0004 excludes temporary probes from clipboard history and cloud sync.
public static class ClipboardPrivacyFormats
{
    public const string ExcludeFromMonitorProcessingName = "ExcludeClipboardContentFromMonitorProcessing";
    public const string CanIncludeInClipboardHistoryName = "CanIncludeInClipboardHistory";
    public const string CanUploadToCloudClipboardName = "CanUploadToCloudClipboard";
    public const string PngFormatName = "PNG";
    public const string ChromiumWebCustomDataFormatName = "Chromium Web Custom MIME Data Format";

    private static readonly Lazy<uint> LazyExcludeId =
        new(() => RegisterSafe(ExcludeFromMonitorProcessingName));
    private static readonly Lazy<uint> LazyHistoryId =
        new(() => RegisterSafe(CanIncludeInClipboardHistoryName));
    private static readonly Lazy<uint> LazyCloudId =
        new(() => RegisterSafe(CanUploadToCloudClipboardName));
    private static readonly Lazy<uint> LazyPngId =
        new(() => RegisterSafe(PngFormatName));
    private static readonly Lazy<uint> LazyChromiumCustomId =
        new(() => RegisterSafe(ChromiumWebCustomDataFormatName));

    public static uint ExcludeFromMonitorProcessingId => LazyExcludeId.Value;
    public static uint CanIncludeInClipboardHistoryId => LazyHistoryId.Value;
    public static uint CanUploadToCloudClipboardId => LazyCloudId.Value;
    public static uint PngFormatId => LazyPngId.Value;
    public static uint ChromiumCustomDataFormatId => LazyChromiumCustomId.Value;

    public static ReadOnlySpan<byte> ExclusionDwordZero => [0, 0, 0, 0];

    public static bool IsPrivacyControlFormat(uint formatId, string? formatName = null)
    {
        if (formatName is ExcludeFromMonitorProcessingName or CanIncludeInClipboardHistoryName or CanUploadToCloudClipboardName)
        {
            return true;
        }

        return (formatId != 0) &&
               (formatId == ExcludeFromMonitorProcessingId ||
                formatId == CanIncludeInClipboardHistoryId ||
                formatId == CanUploadToCloudClipboardId);
    }

    private static uint RegisterSafe(string name)
    {
        if (!OperatingSystem.IsWindows())
        {
            return 0;
        }

        return NativeMethods.RegisterClipboardFormatW(name);
    }
}

public sealed record ClipboardFormatEntry(uint FormatId, string? FormatName, byte[] Data);

public sealed class ClipboardSnapshot
{
    public IReadOnlyList<ClipboardFormatEntry> Entries { get; }
    public uint CapturedAtSequenceNumber { get; }

    public ClipboardSnapshot(IReadOnlyList<ClipboardFormatEntry> entries, uint capturedAtSequenceNumber)
    {
        Entries = entries;
        CapturedAtSequenceNumber = capturedAtSequenceNumber;
    }

    public bool IsEmpty => Entries.Count == 0;
}

public readonly record struct ClipboardReadObservation(
    uint SequenceNumber,
    uint OwnerProcessId,
    string? PlainText,
    bool IsEmptySelectionLineCopy,
    int DistinctWriteBurstsSinceBaseline);

public interface IClipboardBackend
{
    uint GetSequenceNumber();
    ClipboardSnapshot? TryCaptureSnapshot();

    ClipboardReadObservation? TryObserveChange(uint baselineSequenceNumber);

    // WHY: Recheck the sequence under the clipboard lock to avoid overwriting a newer user copy.
    bool TryRestoreSnapshot(ClipboardSnapshot snapshot, uint expectedSequenceNumber, bool attachPrivacyExclusions = true);

    // WHY: The user may have copied other data while the PNG was encoding.
    ClipboardImageCopyResult TryWritePngIfUnchanged(
        byte[] pngBytes,
        CapturedBitmap? sourceBitmap,
        uint expectedSequenceNumber,
        bool attachPrivacyExclusions = false);
}

public interface IKeyboardInputSender
{
    void SendCleanCtrlC();
}

public sealed class Win32ClipboardBackend : IClipboardBackend
{
    private const int OpenRetryAttempts = 8;
    private const int OpenRetryDelayMs = 4;

    // WHY: GlobalLock cannot read GDI handles. CF_DIB, CF_DIBV5 and PNG preserve bitmap data.
    private static bool IsNonMemoryHandleFormat(uint format) => format is
        NativeMethods.CF_BITMAP or
        NativeMethods.CF_PALETTE or
        NativeMethods.CF_METAFILEPICT or
        NativeMethods.CF_ENHMETAFILE or
        0x0082 /* CF_DSPBITMAP */ or
        0x0083 /* CF_DSPMETAFILEPICT */ or
        0x008E /* CF_DSPENHMETAFILE */;

    public uint GetSequenceNumber() => NativeMethods.GetClipboardSequenceNumber();

    public ClipboardSnapshot? TryCaptureSnapshot()
    {
        uint seqBefore = NativeMethods.GetClipboardSequenceNumber();
        if (!TryOpenClipboardWithRetry())
        {
            return null;
        }

        try
        {
            uint seqInside = NativeMethods.GetClipboardSequenceNumber();
            if (seqInside != seqBefore)
            {
                return null;
            }

            var entries = new List<ClipboardFormatEntry>();
            uint format = 0;
            while ((format = NativeMethods.EnumClipboardFormats(format)) != 0)
            {
                if (IsNonMemoryHandleFormat(format))
                {
                    continue;
                }

                string? formatName = GetRegisteredFormatName(format);
                if (ClipboardPrivacyFormats.IsPrivacyControlFormat(format, formatName))
                {
                    continue;
                }

                nint hData = NativeMethods.GetClipboardData(format);
                if (hData == 0)
                {
                    continue;
                }

                nuint byteLength = NativeMethods.GlobalSize(hData);
                if (byteLength == 0 || byteLength > 64 * 1024 * 1024)
                {
                    continue;
                }

                nint locked = NativeMethods.GlobalLock(hData);
                if (locked == 0)
                {
                    continue;
                }

                try
                {
                    byte[] buffer = new byte[(int)byteLength];
                    Marshal.Copy(locked, buffer, 0, buffer.Length);
                    entries.Add(new ClipboardFormatEntry(format, formatName, buffer));
                }
                finally
                {
                    _ = NativeMethods.GlobalUnlock(hData);
                }
            }

            return new ClipboardSnapshot(entries, seqInside);
        }
        finally
        {
            _ = NativeMethods.CloseClipboard();
        }
    }

    public ClipboardReadObservation? TryObserveChange(uint baselineSequenceNumber)
    {
        if (!TryOpenClipboardWithRetry())
        {
            return null;
        }

        try
        {
            uint seqNow = NativeMethods.GetClipboardSequenceNumber();
            if (seqNow == baselineSequenceNumber)
            {
                return null;
            }

            nint ownerHwnd = NativeMethods.GetClipboardOwner();
            uint ownerPid = 0;
            if (ownerHwnd != 0)
            {
                _ = NativeMethods.GetWindowThreadProcessId(ownerHwnd, out ownerPid);
            }

            string? plainText = ReadUnicodeTextLocked();
            bool isEmptySelectionCopy = false;

            uint chromiumFormat = ClipboardPrivacyFormats.ChromiumCustomDataFormatId;
            if (chromiumFormat != 0)
            {
                byte[]? customBytes = ReadRawFormatLocked(chromiumFormat);
                if (customBytes is not null && ChromiumClipboardParser.IsMonacoEmptySelectionCopy(customBytes))
                {
                    isEmptySelectionCopy = true;
                }
            }

            // WHY: Windows increments the clipboard sequence per write session, not per format.
            return new ClipboardReadObservation(
                SequenceNumber: seqNow,
                OwnerProcessId: ownerPid,
                PlainText: plainText,
                IsEmptySelectionLineCopy: isEmptySelectionCopy,
                DistinctWriteBurstsSinceBaseline: 1);
        }
        finally
        {
            _ = NativeMethods.CloseClipboard();
        }
    }

    public bool TryRestoreSnapshot(
        ClipboardSnapshot snapshot,
        uint expectedSequenceNumber,
        bool attachPrivacyExclusions = true)
    {
        ArgumentNullException.ThrowIfNull(snapshot);

        uint excludeId = ClipboardPrivacyFormats.ExcludeFromMonitorProcessingId;
        uint historyId = ClipboardPrivacyFormats.CanIncludeInClipboardHistoryId;
        uint cloudId = ClipboardPrivacyFormats.CanUploadToCloudClipboardId;

        if (!TryOpenClipboardWithRetry())
        {
            return false;
        }

        try
        {
            // CRITICAL ADR-0004 atomic check inside OpenClipboard lock:
            // If any newer write happened since we observed expectedSequenceNumber, NEVER clobber it!
            if (NativeMethods.GetClipboardSequenceNumber() != expectedSequenceNumber)
            {
                return false;
            }

            if (!NativeMethods.EmptyClipboard())
            {
                return false;
            }

            if (attachPrivacyExclusions)
            {
                WritePrivacyExclusionsLocked(excludeId, historyId, cloudId);
            }

            foreach (var entry in snapshot.Entries)
            {
                uint formatId = entry.FormatId;
                if (formatId == 0 && !string.IsNullOrEmpty(entry.FormatName))
                {
                    formatId = NativeMethods.RegisterClipboardFormatW(entry.FormatName);
                }

                if (formatId != 0)
                {
                    _ = WriteGlobalBytesLocked(formatId, entry.Data);
                }
            }

            return true;
        }
        finally
        {
            _ = NativeMethods.CloseClipboard();
        }
    }

    public ClipboardImageCopyResult TryWritePngIfUnchanged(
        byte[] pngBytes,
        CapturedBitmap? sourceBitmap,
        uint expectedSequenceNumber,
        bool attachPrivacyExclusions = false)
    {
        if (pngBytes is null || pngBytes.Length == 0)
        {
            return ClipboardImageCopyResult.Failed;
        }

        uint pngFormat = ClipboardPrivacyFormats.PngFormatId;
        uint excludeId = ClipboardPrivacyFormats.ExcludeFromMonitorProcessingId;
        uint historyId = ClipboardPrivacyFormats.CanIncludeInClipboardHistoryId;
        uint cloudId = ClipboardPrivacyFormats.CanUploadToCloudClipboardId;
        byte[]? dibBytes = sourceBitmap?.ToDibBytes();

        if (!TryOpenClipboardWithRetry())
        {
            return ClipboardImageCopyResult.Failed;
        }

        try
        {
            if (NativeMethods.GetClipboardSequenceNumber() != expectedSequenceNumber)
            {
                return ClipboardImageCopyResult.Superseded;
            }

            if (!NativeMethods.EmptyClipboard())
            {
                return ClipboardImageCopyResult.Failed;
            }

            if (attachPrivacyExclusions)
            {
                WritePrivacyExclusionsLocked(excludeId, historyId, cloudId);
            }

            bool wrotePng = pngFormat != 0 && WriteGlobalBytesLocked(pngFormat, pngBytes);
            bool wroteDib = dibBytes is not null && WriteGlobalBytesLocked(NativeMethods.CF_DIB, dibBytes);

            return (wrotePng || wroteDib)
                ? ClipboardImageCopyResult.Copied
                : ClipboardImageCopyResult.Failed;
        }
        finally
        {
            _ = NativeMethods.CloseClipboard();
        }
    }

    private static void WritePrivacyExclusionsLocked(uint excludeId, uint historyId, uint cloudId)
    {
        byte[] zeroDword = [0, 0, 0, 0];
        if (excludeId != 0) _ = WriteGlobalBytesLocked(excludeId, zeroDword);
        if (historyId != 0) _ = WriteGlobalBytesLocked(historyId, zeroDword);
        if (cloudId != 0) _ = WriteGlobalBytesLocked(cloudId, zeroDword);
    }

    private static bool WriteGlobalBytesLocked(uint formatId, byte[] bytes)
    {
        nuint allocSize = (nuint)Math.Max(bytes.Length, 1);
        nint hGlobal = NativeMethods.GlobalAlloc(
            NativeMethods.GMEM_MOVEABLE | NativeMethods.GMEM_ZEROINIT,
            allocSize);
        if (hGlobal == 0)
        {
            return false;
        }

        nint locked = NativeMethods.GlobalLock(hGlobal);
        if (locked == 0)
        {
            _ = NativeMethods.GlobalFree(hGlobal);
            return false;
        }

        try
        {
            if (bytes.Length > 0)
            {
                Marshal.Copy(bytes, 0, locked, bytes.Length);
            }
        }
        finally
        {
            _ = NativeMethods.GlobalUnlock(hGlobal);
        }

        if (NativeMethods.SetClipboardData(formatId, hGlobal) == 0)
        {
            _ = NativeMethods.GlobalFree(hGlobal);
            return false;
        }

        // WHY: SetClipboardData transfers ownership of the handle to Windows only on success.
        return true;
    }

    private static unsafe string? ReadUnicodeTextLocked()
    {
        nint hData = NativeMethods.GetClipboardData(NativeMethods.CF_UNICODETEXT);
        if (hData == 0)
        {
            return null;
        }

        nuint byteSize = NativeMethods.GlobalSize(hData);
        if (byteSize < sizeof(char) || byteSize > 16 * 1024 * 1024)
        {
            return null;
        }

        nint locked = NativeMethods.GlobalLock(hData);
        if (locked == 0)
        {
            return null;
        }

        try
        {
            int maxChars = (int)(byteSize / sizeof(char));
            var chars = new ReadOnlySpan<char>((void*)locked, maxChars);
            int nullIdx = chars.IndexOf('\0');
            if (nullIdx >= 0)
            {
                chars = chars[..nullIdx];
            }

            return new string(chars);
        }
        finally
        {
            _ = NativeMethods.GlobalUnlock(hData);
        }
    }

    private static byte[]? ReadRawFormatLocked(uint format)
    {
        nint hData = NativeMethods.GetClipboardData(format);
        if (hData == 0)
        {
            return null;
        }

        nuint size = NativeMethods.GlobalSize(hData);
        if (size == 0 || size > 16 * 1024 * 1024)
        {
            return null;
        }

        nint locked = NativeMethods.GlobalLock(hData);
        if (locked == 0)
        {
            return null;
        }

        try
        {
            byte[] data = new byte[(int)size];
            Marshal.Copy(locked, data, 0, data.Length);
            return data;
        }
        finally
        {
            _ = NativeMethods.GlobalUnlock(hData);
        }
    }

    private static string? GetRegisteredFormatName(uint format)
    {
        if (format < 0xC000)
        {
            return null;
        }

        var sb = new StringBuilder(256);
        int len = NativeMethods.GetClipboardFormatNameW(format, sb, sb.Capacity);
        return len > 0 ? sb.ToString(0, len) : null;
    }

    private static bool TryOpenClipboardWithRetry()
    {
        for (int attempt = 0; attempt < OpenRetryAttempts; attempt++)
        {
            if (NativeMethods.OpenClipboard(0))
            {
                return true;
            }

            Thread.Sleep(OpenRetryDelayMs);
        }

        return false;
    }
}

public sealed class Win32KeyboardInputSender : IKeyboardInputSender
{
    public const nuint SelfInjectedExtraInfo = 0x474C4F53; // "GLOS"

    private const ushort VkC = 0x43;

    private static readonly ushort[] NonCtrlModifierVks =
    [
        NativeMethods.VK_LSHIFT,
        NativeMethods.VK_RSHIFT,
        NativeMethods.VK_SHIFT,
        NativeMethods.VK_LMENU,
        NativeMethods.VK_RMENU,
        NativeMethods.VK_MENU,
        NativeMethods.VK_LWIN,
        NativeMethods.VK_RWIN,
    ];

    public void SendCleanCtrlC()
    {
        try
        {
            var releaseModifiers = new List<NativeMethods.INPUT>(8);
            foreach (ushort modVk in NonCtrlModifierVks)
            {
                if ((NativeMethods.GetAsyncKeyState(modVk) & 0x8000) != 0)
                {
                    releaseModifiers.Add(MakeKeyInput(modVk, keyUp: true));
                }
            }

            if (releaseModifiers.Count > 0)
            {
                var arr = releaseModifiers.ToArray();
                _ = NativeMethods.SendInput((uint)arr.Length, arr, Marshal.SizeOf<NativeMethods.INPUT>());
            }

            NativeMethods.INPUT[] copyChord =
            [
                MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: false),
                MakeKeyInput(VkC, keyUp: false),
                MakeKeyInput(VkC, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: true),
            ];
            _ = NativeMethods.SendInput((uint)copyChord.Length, copyChord, Marshal.SizeOf<NativeMethods.INPUT>());
        }
        finally
        {
            // WHY: An interrupted injection must never leave C or Control held down.
            NativeMethods.INPUT[] safetyKeyUps =
            [
                MakeKeyInput(VkC, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: true),
            ];

            if ((NativeMethods.GetAsyncKeyState(NativeMethods.VK_RCONTROL) & 0x8000) != 0)
            {
                safetyKeyUps = [.. safetyKeyUps, MakeKeyInput(NativeMethods.VK_RCONTROL, keyUp: true)];
            }

            _ = NativeMethods.SendInput((uint)safetyKeyUps.Length, safetyKeyUps, Marshal.SizeOf<NativeMethods.INPUT>());
        }
    }

    internal static NativeMethods.INPUT CreateTaggedKeyInput(ushort vk, bool keyUp) =>
        MakeKeyInput(vk, keyUp);

    private static NativeMethods.INPUT MakeKeyInput(ushort vk, bool keyUp)
    {
        uint flags = keyUp ? NativeMethods.KEYEVENTF_KEYUP : 0u;
        if (vk is NativeMethods.VK_RCONTROL or NativeMethods.VK_RMENU or NativeMethods.VK_LWIN or NativeMethods.VK_RWIN)
        {
            flags |= NativeMethods.KEYEVENTF_EXTENDEDKEY;
        }

        return new NativeMethods.INPUT
        {
            type = NativeMethods.INPUT_KEYBOARD,
            U = new NativeMethods.INPUTUNION
            {
                ki = new NativeMethods.KEYBDINPUT
                {
                    wVk = vk,
                    wScan = 0,
                    dwFlags = flags,
                    time = 0,
                    dwExtraInfo = SelfInjectedExtraInfo,
                },
            },
        };
    }
}

/// <summary>
/// Deterministic in-memory clipboard backend for `--stubs` preview mode and unit testing ADR-0004 race scenarios.
/// </summary>
public sealed class InMemoryClipboardBackend : IClipboardBackend
{
    private readonly object _lock = new();
    private List<ClipboardFormatEntry> _entries = [];
    private uint _sequenceNumber = 1;
    private uint _ownerProcessId;
    private int _writeCommits;
    private readonly Dictionary<uint, int> _baselineCommitMap = [];

    public bool CanCaptureSnapshot { get; set; } = true;
    public List<string> OperationLog { get; } = [];
    public bool LastWriteIncludedPrivacyExclusions { get; private set; }

    public InMemoryClipboardBackend(IEnumerable<ClipboardFormatEntry>? initialEntries = null)
    {
        if (initialEntries is not null)
        {
            _entries = [.. initialEntries];
        }
    }

    public uint GetSequenceNumber()
    {
        lock (_lock)
        {
            return _sequenceNumber;
        }
    }

    public IReadOnlyList<ClipboardFormatEntry> CurrentEntries
    {
        get
        {
            lock (_lock)
            {
                return [.. _entries];
            }
        }
    }

    public string? GetPlainText()
    {
        lock (_lock)
        {
            var entry = _entries.FirstOrDefault(e => e.FormatId == NativeMethods.CF_UNICODETEXT);
            return entry is null ? null : DecodeNullTerminatedUtf16(entry.Data);
        }
    }

    public void SimulateExternalWrite(
        string text,
        uint ownerProcessId = 0,
        IEnumerable<ClipboardFormatEntry>? extraEntries = null)
    {
        lock (_lock)
        {
            var next = new List<ClipboardFormatEntry>
            {
                new(NativeMethods.CF_UNICODETEXT, null, EncodeNullTerminatedUtf16(text)),
            };
            if (extraEntries is not null)
            {
                next.AddRange(extraEntries);
            }

            _entries = next;
            _ownerProcessId = ownerProcessId;
            _sequenceNumber++;
            _writeCommits++;
            LastWriteIncludedPrivacyExclusions = false;
            OperationLog.Add($"write:{text}");
        }
    }

    public ClipboardSnapshot? TryCaptureSnapshot()
    {
        lock (_lock)
        {
            if (!CanCaptureSnapshot)
            {
                return null;
            }

            _baselineCommitMap[_sequenceNumber] = _writeCommits;
            var cloned = _entries
                .Where(e => !ClipboardPrivacyFormats.IsPrivacyControlFormat(e.FormatId, e.FormatName))
                .Select(e => new ClipboardFormatEntry(e.FormatId, e.FormatName, [.. e.Data]))
                .ToList();
            return new ClipboardSnapshot(cloned, _sequenceNumber);
        }
    }

    public ClipboardReadObservation? TryObserveChange(uint baselineSequenceNumber)
    {
        lock (_lock)
        {
            if (_sequenceNumber == baselineSequenceNumber)
            {
                return null;
            }

            int baseCommits = _baselineCommitMap.TryGetValue(baselineSequenceNumber, out int c)
                ? c
                : (int)baselineSequenceNumber;
            int bursts = Math.Max(1, _writeCommits - baseCommits);

            string? plainText = GetPlainText();
            var chromium = _entries.FirstOrDefault(e =>
                e.FormatName == ClipboardPrivacyFormats.ChromiumWebCustomDataFormatName ||
                (ClipboardPrivacyFormats.ChromiumCustomDataFormatId != 0 &&
                 e.FormatId == ClipboardPrivacyFormats.ChromiumCustomDataFormatId));

            bool emptySel = chromium is not null && ChromiumClipboardParser.IsMonacoEmptySelectionCopy(chromium.Data);

            return new ClipboardReadObservation(
                SequenceNumber: _sequenceNumber,
                OwnerProcessId: _ownerProcessId,
                PlainText: plainText,
                IsEmptySelectionLineCopy: emptySel,
                DistinctWriteBurstsSinceBaseline: bursts);
        }
    }

    public bool TryRestoreSnapshot(
        ClipboardSnapshot snapshot,
        uint expectedSequenceNumber,
        bool attachPrivacyExclusions = true)
    {
        lock (_lock)
        {
            if (_sequenceNumber != expectedSequenceNumber)
            {
                return false;
            }

            var restored = snapshot.Entries
                .Select(e => new ClipboardFormatEntry(e.FormatId, e.FormatName, [.. e.Data]))
                .ToList();

            if (attachPrivacyExclusions)
            {
                byte[] zero = [0, 0, 0, 0];
                restored.Add(new ClipboardFormatEntry(
                    ClipboardPrivacyFormats.ExcludeFromMonitorProcessingId,
                    ClipboardPrivacyFormats.ExcludeFromMonitorProcessingName,
                    zero));
                restored.Add(new ClipboardFormatEntry(
                    ClipboardPrivacyFormats.CanIncludeInClipboardHistoryId,
                    ClipboardPrivacyFormats.CanIncludeInClipboardHistoryName,
                    zero));
                restored.Add(new ClipboardFormatEntry(
                    ClipboardPrivacyFormats.CanUploadToCloudClipboardId,
                    ClipboardPrivacyFormats.CanUploadToCloudClipboardName,
                    zero));
            }

            _entries = restored;
            _sequenceNumber++;
            _writeCommits++;
            LastWriteIncludedPrivacyExclusions = attachPrivacyExclusions;
            OperationLog.Add("restore");
            return true;
        }
    }

    public ClipboardImageCopyResult TryWritePngIfUnchanged(
        byte[] pngBytes,
        CapturedBitmap? sourceBitmap,
        uint expectedSequenceNumber,
        bool attachPrivacyExclusions = false)
    {
        if (pngBytes is null || pngBytes.Length == 0)
        {
            return ClipboardImageCopyResult.Failed;
        }

        lock (_lock)
        {
            if (_sequenceNumber != expectedSequenceNumber)
            {
                return ClipboardImageCopyResult.Superseded;
            }

            var next = new List<ClipboardFormatEntry>
            {
                new(ClipboardPrivacyFormats.PngFormatId, ClipboardPrivacyFormats.PngFormatName, [.. pngBytes]),
            };

            if (attachPrivacyExclusions)
            {
                byte[] zero = [0, 0, 0, 0];
                next.Add(new ClipboardFormatEntry(
                    ClipboardPrivacyFormats.ExcludeFromMonitorProcessingId,
                    ClipboardPrivacyFormats.ExcludeFromMonitorProcessingName,
                    zero));
            }

            _entries = next;
            _sequenceNumber++;
            _writeCommits++;
            LastWriteIncludedPrivacyExclusions = attachPrivacyExclusions;
            OperationLog.Add("write-png");
            return ClipboardImageCopyResult.Copied;
        }
    }

    public static byte[] EncodeNullTerminatedUtf16(string text)
    {
        byte[] utf16 = Encoding.Unicode.GetBytes(text);
        byte[] buffer = new byte[utf16.Length + 2];
        Buffer.BlockCopy(utf16, 0, buffer, 0, utf16.Length);
        return buffer;
    }

    private static string DecodeNullTerminatedUtf16(byte[] bytes)
    {
        int len = bytes.Length;
        while (len >= 2 && bytes[len - 2] == 0 && bytes[len - 1] == 0)
        {
            len -= 2;
        }

        return Encoding.Unicode.GetString(bytes, 0, len);
    }
}

// WHY: Chromium serializes editor metadata inside a custom clipboard pickle.
public static class ChromiumClipboardParser
{
    public static IReadOnlyDictionary<string, string> ParseCustomDataEntries(ReadOnlySpan<byte> data)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        int offset = 0;

        if (!TryReadUInt32(data, ref offset, out _) || !TryReadUInt32(data, ref offset, out uint count) || count >= 10_000)
        {
            return result;
        }

        for (uint i = 0; i < count; i++)
        {
            if (!TryReadPickleString16(data, ref offset, out string? key) ||
                !TryReadPickleString16(data, ref offset, out string? value))
            {
                break;
            }

            result[key!] = value!;
        }

        return result;
    }

    public static bool IsMonacoEmptySelectionCopy(ReadOnlySpan<byte> data)
    {
        var entries = ParseCustomDataEntries(data);
        if (!entries.TryGetValue("vscode-editor-data", out string? json) || string.IsNullOrWhiteSpace(json))
        {
            return false;
        }

        try
        {
            using var doc = JsonDocument.Parse(json);
            return doc.RootElement.TryGetProperty("isFromEmptySelection", out var prop) &&
                   prop.ValueKind == JsonValueKind.True;
        }
        catch
        {
            return false;
        }
    }

    private static bool TryReadUInt32(ReadOnlySpan<byte> data, ref int offset, out uint value)
    {
        if (offset + 4 > data.Length)
        {
            value = 0;
            return false;
        }

        value = BitConverter.ToUInt32(data.Slice(offset, 4));
        offset += 4;
        return true;
    }

    private static bool TryReadPickleString16(ReadOnlySpan<byte> data, ref int offset, out string? text)
    {
        text = null;
        if (!TryReadUInt32(data, ref offset, out uint charCount) || charCount > 1_000_000)
        {
            return false;
        }

        int byteLen = (int)(charCount * 2);
        if (offset + byteLen > data.Length)
        {
            return false;
        }

        text = Encoding.Unicode.GetString(data.Slice(offset, byteLen));
        offset += (byteLen + 3) & ~3;
        return offset <= data.Length;
    }
}
