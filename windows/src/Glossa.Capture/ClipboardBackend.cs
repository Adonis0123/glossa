using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace Glossa.Capture;

// WHY: Temporary probes stay out of clipboard history and cloud sync.
public static class ClipboardPrivacyFormats
{
    public const string ExcludeFromMonitorProcessingName = "ExcludeClipboardContentFromMonitorProcessing";
    public const string CanIncludeInClipboardHistoryName = "CanIncludeInClipboardHistory";
    public const string CanUploadToCloudClipboardName = "CanUploadToCloudClipboard";
    public const string ClipboardViewerIgnoreName = "Clipboard Viewer Ignore";
    public const string PngFormatName = "PNG";
    public const string ChromiumWebCustomDataFormatName = "Chromium Web Custom MIME Data Format";

    private static readonly Lazy<uint> LazyExcludeId =
        new(() => RegisterSafe(ExcludeFromMonitorProcessingName));
    private static readonly Lazy<uint> LazyHistoryId =
        new(() => RegisterSafe(CanIncludeInClipboardHistoryName));
    private static readonly Lazy<uint> LazyCloudId =
        new(() => RegisterSafe(CanUploadToCloudClipboardName));
    private static readonly Lazy<uint> LazyViewerIgnoreId =
        new(() => RegisterSafe(ClipboardViewerIgnoreName));
    private static readonly Lazy<uint> LazyPngId =
        new(() => RegisterSafe(PngFormatName));
    private static readonly Lazy<uint> LazyChromiumCustomId =
        new(() => RegisterSafe(ChromiumWebCustomDataFormatName));

    public static uint ExcludeFromMonitorProcessingId => LazyExcludeId.Value;
    public static uint CanIncludeInClipboardHistoryId => LazyHistoryId.Value;
    public static uint CanUploadToCloudClipboardId => LazyCloudId.Value;
    public static uint ClipboardViewerIgnoreId => LazyViewerIgnoreId.Value;
    public static uint PngFormatId => LazyPngId.Value;
    public static uint ChromiumCustomDataFormatId => LazyChromiumCustomId.Value;

    public static ReadOnlySpan<byte> ExclusionDwordZero => [0, 0, 0, 0];

    public static bool IsPrivacyControlFormat(uint formatId, string? formatName = null)
    {
        if (formatName is ExcludeFromMonitorProcessingName or CanIncludeInClipboardHistoryName or CanUploadToCloudClipboardName or ClipboardViewerIgnoreName)
        {
            return true;
        }

        return (formatId != 0) &&
               (formatId == ExcludeFromMonitorProcessingId ||
                formatId == CanIncludeInClipboardHistoryId ||
                formatId == CanUploadToCloudClipboardId ||
                formatId == ClipboardViewerIgnoreId);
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

    private readonly Func<nint>? _ownerWindowProvider;
    private readonly Func<(int UpdateCount, uint LastSequenceNumber)>? _updateStateProvider;
    private readonly Func<bool>? _updateListenerActiveProvider;
    private readonly Func<bool>? _syncClipboardNotifications;
    private readonly object _baselineGate = new();
    private readonly Dictionary<uint, int> _baselineUpdateCounts = [];

    public Win32ClipboardBackend(
        Func<nint>? ownerWindowProvider = null,
        Func<(int UpdateCount, uint LastSequenceNumber)>? updateStateProvider = null,
        Func<bool>? updateListenerActiveProvider = null,
        Func<bool>? syncClipboardNotifications = null)
    {
        _ownerWindowProvider = ownerWindowProvider;
        _updateStateProvider = updateStateProvider;
        _updateListenerActiveProvider = updateListenerActiveProvider;
        _syncClipboardNotifications = syncClipboardNotifications;
    }

    // WHY: GlobalLock cannot serialize GDI, metafile, owner-display, or private handles as HGLOBAL memory blocks.
    internal static bool IsUnsupportedSnapshotFormat(uint format) => format is
        NativeMethods.CF_BITMAP or
        NativeMethods.CF_PALETTE or
        NativeMethods.CF_METAFILEPICT or
        NativeMethods.CF_ENHMETAFILE or
        (>= 0x0080 and <= 0x008F) or
        (>= 0x0200 and <= 0x03FF);

    internal static bool IsGdiSerializableSnapshotFormat(uint format) => format is
        NativeMethods.CF_BITMAP or
        NativeMethods.CF_PALETTE;

    // WHY: Per Win32 EnumClipboardFormats contract, real owner-placed formats always precede OS-synthesized formats.
    // Only skip CF_BITMAP/CF_PALETTE as redundant when CF_DIB or CF_DIBV5 was enumerated earlier in the format list;
    // when CF_BITMAP/CF_PALETTE comes first (or alone), serialize the GDI handle directly so restoration is bit-exact.
    // OleSetClipboard also exposes process-local COM pointer markers ("DataObject", "Ole Private Data") alongside real payloads.
    internal static bool ShouldSkipRedundantSnapshotFormat(
        uint format,
        int formatIndex,
        string? formatName,
        int firstDibIndex,
        bool hasConcretePayloadFormat)
    {
        if (format is NativeMethods.CF_BITMAP or NativeMethods.CF_PALETTE)
        {
            return firstDibIndex >= 0 && formatIndex > firstDibIndex;
        }

        if (IsOleInternalPointerFormatName(formatName))
        {
            return hasConcretePayloadFormat;
        }

        return false;
    }

    internal static bool IsOleInternalPointerFormatName(string? formatName) =>
        formatName is "DataObject" or "Ole Private Data";

    internal static bool CanSupportRestorePrerequisites(
        nint ownerWindowHandle,
        bool hasUpdateStateProvider,
        bool isUpdateListenerActive,
        bool hasNotificationSyncCallback,
        uint excludeFormatId,
        uint historyFormatId,
        uint cloudFormatId) =>
        ownerWindowHandle != 0 &&
        hasUpdateStateProvider &&
        isUpdateListenerActive &&
        hasNotificationSyncCallback &&
        excludeFormatId != 0 &&
        historyFormatId != 0 &&
        cloudFormatId != 0;

    internal static int ComputeWriteBursts(
        int? baselineUpdateCount,
        int? currentUpdateCount,
        uint observedSequenceNumber,
        uint? lastNotifiedSequenceNumber,
        bool notificationsSynced,
        bool sequenceStillUnchanged)
    {
        // WHY: Fail closed whenever clipboard notifications are unsynced, lag, miss, or disagree with the observed sequence number.
        if (!notificationsSynced ||
            !sequenceStillUnchanged ||
            !baselineUpdateCount.HasValue ||
            !currentUpdateCount.HasValue ||
            !lastNotifiedSequenceNumber.HasValue ||
            lastNotifiedSequenceNumber.Value != observedSequenceNumber)
        {
            return 2;
        }

        int delta = currentUpdateCount.Value - baselineUpdateCount.Value;
        return delta == 1 ? 1 : Math.Max(2, delta);
    }

    public uint GetSequenceNumber() => NativeMethods.GetClipboardSequenceNumber();

    public ClipboardSnapshot? TryCaptureSnapshot()
    {
        // WHY: Verify restore prerequisites before sending Ctrl+C so an unrecoverable probe never touches the user's clipboard.
        if (!CanSupportRestorePrerequisites(
                _ownerWindowProvider?.Invoke() ?? 0,
                _updateStateProvider is not null,
                _updateListenerActiveProvider?.Invoke() == true,
                _syncClipboardNotifications is not null,
                ClipboardPrivacyFormats.ExcludeFromMonitorProcessingId,
                ClipboardPrivacyFormats.CanIncludeInClipboardHistoryId,
                ClipboardPrivacyFormats.CanUploadToCloudClipboardId))
        {
            return null;
        }

        uint seqBefore = NativeMethods.GetClipboardSequenceNumber();
        if (!TryOpenClipboardWithRetry(requireOwnerWindow: true))
        {
            return null;
        }

        uint seqInside;
        List<ClipboardFormatEntry> entries;
        try
        {
            seqInside = NativeMethods.GetClipboardSequenceNumber();
            if (seqInside != seqBefore)
            {
                return null;
            }

            var allFormats = new List<uint>();
            uint format = 0;
            while ((format = NativeMethods.EnumClipboardFormats(format)) != 0)
            {
                allFormats.Add(format);
            }

            // WHY: EnumClipboardFormats returns 0 on both end-of-list (LastError == 0) and Win32 failure (LastError != 0).
            if (Marshal.GetLastPInvokeError() != 0)
            {
                return null;
            }

            int firstDibIndex = -1;
            var formatNames = new Dictionary<uint, string?>(allFormats.Count);
            bool hasConcretePayloadFormat = false;
            for (int idx = 0; idx < allFormats.Count; idx++)
            {
                uint fmt = allFormats[idx];
                if (firstDibIndex < 0 && fmt is NativeMethods.CF_DIB or NativeMethods.CF_DIBV5)
                {
                    firstDibIndex = idx;
                }

                string? name = GetRegisteredFormatName(fmt);
                formatNames[fmt] = name;
                if (!ClipboardPrivacyFormats.IsPrivacyControlFormat(fmt, name) &&
                    !IsOleInternalPointerFormatName(name) &&
                    (IsGdiSerializableSnapshotFormat(fmt) || !IsUnsupportedSnapshotFormat(fmt)))
                {
                    hasConcretePayloadFormat = true;
                }
            }

            entries = new List<ClipboardFormatEntry>(allFormats.Count);
            for (int idx = 0; idx < allFormats.Count; idx++)
            {
                uint fmt = allFormats[idx];
                string? formatName = formatNames[fmt];
                if (ClipboardPrivacyFormats.IsPrivacyControlFormat(fmt, formatName))
                {
                    continue;
                }

                if (ShouldSkipRedundantSnapshotFormat(fmt, idx, formatName, firstDibIndex, hasConcretePayloadFormat))
                {
                    continue;
                }

                if (!IsGdiSerializableSnapshotFormat(fmt) && IsUnsupportedSnapshotFormat(fmt))
                {
                    // WHY: Never clobber formats we cannot capture and restore losslessly.
                    return null;
                }

                nint hData = NativeMethods.GetClipboardData(fmt);
                if (hData == 0)
                {
                    return null;
                }

                if (fmt == NativeMethods.CF_BITMAP)
                {
                    byte[]? bmpBytes = TrySerializeHBitmapLocked(hData);
                    if (bmpBytes is null)
                    {
                        return null;
                    }

                    entries.Add(new ClipboardFormatEntry(fmt, formatName, bmpBytes));
                    continue;
                }

                if (fmt == NativeMethods.CF_PALETTE)
                {
                    byte[]? palBytes = TrySerializeHPaletteLocked(hData);
                    if (palBytes is null)
                    {
                        return null;
                    }

                    entries.Add(new ClipboardFormatEntry(fmt, formatName, palBytes));
                    continue;
                }

                nuint byteLength = NativeMethods.GlobalSize(hData);
                if (byteLength == 0 || byteLength > 64 * 1024 * 1024)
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
                    byte[] buffer = new byte[(int)byteLength];
                    Marshal.Copy(locked, buffer, 0, buffer.Length);
                    entries.Add(new ClipboardFormatEntry(fmt, formatName, buffer));
                }
                finally
                {
                    _ = NativeMethods.GlobalUnlock(hData);
                }
            }
        }
        finally
        {
            _ = NativeMethods.CloseClipboard();
        }

        if (_syncClipboardNotifications is null || !_syncClipboardNotifications())
        {
            return null;
        }

        if (NativeMethods.GetClipboardSequenceNumber() != seqInside)
        {
            return null;
        }

        int baselineCount = _updateStateProvider!().UpdateCount;
        lock (_baselineGate)
        {
            if (_baselineUpdateCounts.Count >= 16)
            {
                _baselineUpdateCounts.Clear();
            }

            _baselineUpdateCounts[seqInside] = baselineCount;
        }

        return new ClipboardSnapshot(entries, seqInside);
    }

    public ClipboardReadObservation? TryObserveChange(uint baselineSequenceNumber)
    {
        if (!TryOpenClipboardWithRetry(requireOwnerWindow: false))
        {
            return null;
        }

        uint seqNow;
        uint ownerPid = 0;
        string? plainText;
        bool isEmptySelectionCopy = false;

        try
        {
            seqNow = NativeMethods.GetClipboardSequenceNumber();
            if (seqNow == baselineSequenceNumber)
            {
                return null;
            }

            nint ownerHwnd = NativeMethods.GetClipboardOwner();
            if (ownerHwnd != 0)
            {
                _ = NativeMethods.GetWindowThreadProcessId(ownerHwnd, out ownerPid);
            }

            plainText = ReadUnicodeTextLocked();

            uint chromiumFormat = ClipboardPrivacyFormats.ChromiumCustomDataFormatId;
            if (chromiumFormat != 0)
            {
                byte[]? customBytes = ReadRawFormatLocked(chromiumFormat);
                if (customBytes is not null && ChromiumClipboardParser.IsMonacoEmptySelectionCopy(customBytes))
                {
                    isEmptySelectionCopy = true;
                }
            }
        }
        finally
        {
            _ = NativeMethods.CloseClipboard();
        }

        int? baselineUpdates = null;
        int? currentUpdates = null;
        uint? lastNotifiedSeq = null;
        bool notificationsSynced = false;
        if (_updateStateProvider is not null && _updateListenerActiveProvider?.Invoke() == true)
        {
            notificationsSynced = _syncClipboardNotifications is not null && _syncClipboardNotifications();
            if (notificationsSynced)
            {
                lock (_baselineGate)
                {
                    if (_baselineUpdateCounts.TryGetValue(baselineSequenceNumber, out int recorded))
                    {
                        baselineUpdates = recorded;
                    }
                }

                if (baselineUpdates.HasValue)
                {
                    var state = _updateStateProvider();
                    currentUpdates = state.UpdateCount;
                    lastNotifiedSeq = state.LastSequenceNumber;
                }
            }
        }

        bool sequenceStillUnchanged = NativeMethods.GetClipboardSequenceNumber() == seqNow;
        int bursts = ComputeWriteBursts(
            baselineUpdates,
            currentUpdates,
            seqNow,
            lastNotifiedSeq,
            notificationsSynced,
            sequenceStillUnchanged);

        return new ClipboardReadObservation(
            SequenceNumber: seqNow,
            OwnerProcessId: ownerPid,
            PlainText: plainText,
            IsEmptySelectionLineCopy: isEmptySelectionCopy,
            DistinctWriteBurstsSinceBaseline: bursts);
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

        if (attachPrivacyExclusions && (excludeId == 0 || historyId == 0 || cloudId == 0))
        {
            return false;
        }

        if (!TryOpenClipboardWithRetry(requireOwnerWindow: true))
        {
            return false;
        }

        try
        {
            // WHY: An atomic check inside the OpenClipboard lock prevents clobbering newer user copies.
            if (NativeMethods.GetClipboardSequenceNumber() != expectedSequenceNumber)
            {
                return false;
            }

            if (!NativeMethods.EmptyClipboard())
            {
                return false;
            }

            if (attachPrivacyExclusions && !WritePrivacyExclusionsLocked(excludeId, historyId, cloudId))
            {
                return false;
            }

            bool allWritten = true;
            foreach (var entry in snapshot.Entries)
            {
                uint formatId = entry.FormatId;
                if (formatId == 0 && !string.IsNullOrEmpty(entry.FormatName))
                {
                    formatId = NativeMethods.RegisterClipboardFormatW(entry.FormatName);
                }

                if (formatId == 0)
                {
                    allWritten = false;
                    continue;
                }

                if (formatId == NativeMethods.CF_BITMAP)
                {
                    allWritten &= WriteBitmapEntryLocked(entry.Data);
                }
                else if (formatId == NativeMethods.CF_PALETTE)
                {
                    allWritten &= WritePaletteEntryLocked(entry.Data);
                }
                else
                {
                    allWritten &= WriteGlobalBytesLocked(formatId, entry.Data);
                }
            }

            return allWritten;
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
        if (attachPrivacyExclusions && (excludeId == 0 || historyId == 0 || cloudId == 0))
        {
            return ClipboardImageCopyResult.Failed;
        }

        byte[]? dibBytes = sourceBitmap?.ToDibBytes();

        if (!TryOpenClipboardWithRetry(requireOwnerWindow: true))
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

            if (attachPrivacyExclusions && !WritePrivacyExclusionsLocked(excludeId, historyId, cloudId))
            {
                return ClipboardImageCopyResult.Failed;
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

    internal static ClipboardSnapshot? TryCaptureSnapshotWithOwner(nint ownerHwnd)
    {
        if (ownerHwnd == 0)
        {
            return null;
        }

        uint seqBefore = NativeMethods.GetClipboardSequenceNumber();
        if (!TryOpenClipboardForHandle(ownerHwnd))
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

            var entries = CaptureEntriesLocked();
            if (entries is null)
            {
                return null;
            }

            return new ClipboardSnapshot(entries, seqInside);
        }
        finally
        {
            _ = NativeMethods.CloseClipboard();
        }
    }

    internal static bool TryRestoreSnapshotWithOwner(
        nint ownerHwnd,
        ClipboardSnapshot snapshot,
        uint expectedSequenceNumber,
        bool attachPrivacyExclusions = true,
        Func<bool>? verifyInsideLock = null)
    {
        if (ownerHwnd == 0)
        {
            return false;
        }

        uint excludeId = ClipboardPrivacyFormats.ExcludeFromMonitorProcessingId;
        uint historyId = ClipboardPrivacyFormats.CanIncludeInClipboardHistoryId;
        uint cloudId = ClipboardPrivacyFormats.CanUploadToCloudClipboardId;
        if (attachPrivacyExclusions && (excludeId == 0 || historyId == 0 || cloudId == 0))
        {
            return false;
        }

        if (!TryOpenClipboardForHandle(ownerHwnd))
        {
            return false;
        }

        try
        {
            if (verifyInsideLock is not null)
            {
                if (!verifyInsideLock())
                {
                    return false;
                }
            }
            else if (NativeMethods.GetClipboardSequenceNumber() != expectedSequenceNumber)
            {
                return false;
            }

            if (!NativeMethods.EmptyClipboard())
            {
                return false;
            }

            if (attachPrivacyExclusions && !WritePrivacyExclusionsLocked(excludeId, historyId, cloudId))
            {
                return false;
            }

            return WriteEntriesLocked(snapshot.Entries);
        }
        finally
        {
            _ = NativeMethods.CloseClipboard();
        }
    }

    internal static bool TryOpenClipboardForHandle(nint ownerHwnd)
    {
        for (int attempt = 0; attempt < OpenRetryAttempts; attempt++)
        {
            if (NativeMethods.OpenClipboard(ownerHwnd))
            {
                return true;
            }

            Thread.Sleep(OpenRetryDelayMs);
        }

        return false;
    }

    internal static bool WritePrivacyExclusionsLocked(uint excludeId, uint historyId, uint cloudId)
    {
        if (excludeId == 0 || historyId == 0 || cloudId == 0)
        {
            return false;
        }

        byte[] zeroDword = [0, 0, 0, 0];
        bool ok = WriteGlobalBytesLocked(excludeId, zeroDword) &&
                  WriteGlobalBytesLocked(historyId, zeroDword) &&
                  WriteGlobalBytesLocked(cloudId, zeroDword);
        uint viewerIgnoreId = ClipboardPrivacyFormats.ClipboardViewerIgnoreId;
        if (ok && viewerIgnoreId != 0)
        {
            _ = WriteGlobalBytesLocked(viewerIgnoreId, zeroDword);
        }

        return ok;
    }

    internal static List<ClipboardFormatEntry>? CaptureEntriesLocked()
    {
        var allFormats = new List<uint>();
        uint format = 0;
        while ((format = NativeMethods.EnumClipboardFormats(format)) != 0)
        {
            allFormats.Add(format);
        }

        if (Marshal.GetLastPInvokeError() != 0)
        {
            return null;
        }

        int firstDibIndex = -1;
        var formatNames = new Dictionary<uint, string?>(allFormats.Count);
        bool hasConcretePayloadFormat = false;
        for (int idx = 0; idx < allFormats.Count; idx++)
        {
            uint fmt = allFormats[idx];
            if (firstDibIndex < 0 && fmt is NativeMethods.CF_DIB or NativeMethods.CF_DIBV5)
            {
                firstDibIndex = idx;
            }

            string? name = GetRegisteredFormatName(fmt);
            formatNames[fmt] = name;
            if (!ClipboardPrivacyFormats.IsPrivacyControlFormat(fmt, name) &&
                !IsOleInternalPointerFormatName(name) &&
                (IsGdiSerializableSnapshotFormat(fmt) || !IsUnsupportedSnapshotFormat(fmt)))
            {
                hasConcretePayloadFormat = true;
            }
        }

        var entries = new List<ClipboardFormatEntry>(allFormats.Count);
        for (int idx = 0; idx < allFormats.Count; idx++)
        {
            uint fmt = allFormats[idx];
            string? formatName = formatNames[fmt];
            if (ClipboardPrivacyFormats.IsPrivacyControlFormat(fmt, formatName))
            {
                continue;
            }

            if (ShouldSkipRedundantSnapshotFormat(fmt, idx, formatName, firstDibIndex, hasConcretePayloadFormat))
            {
                continue;
            }

            if (!IsGdiSerializableSnapshotFormat(fmt) && IsUnsupportedSnapshotFormat(fmt))
            {
                return null;
            }

            nint hData = NativeMethods.GetClipboardData(fmt);
            if (hData == 0)
            {
                return null;
            }

            if (fmt == NativeMethods.CF_BITMAP)
            {
                byte[]? bmpBytes = TrySerializeHBitmapLocked(hData);
                if (bmpBytes is null)
                {
                    return null;
                }

                entries.Add(new ClipboardFormatEntry(fmt, formatName, bmpBytes));
                continue;
            }

            if (fmt == NativeMethods.CF_PALETTE)
            {
                byte[]? palBytes = TrySerializeHPaletteLocked(hData);
                if (palBytes is null)
                {
                    return null;
                }

                entries.Add(new ClipboardFormatEntry(fmt, formatName, palBytes));
                continue;
            }

            nuint byteLength = NativeMethods.GlobalSize(hData);
            if (byteLength == 0 || byteLength > 64 * 1024 * 1024)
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
                byte[] buffer = new byte[(int)byteLength];
                Marshal.Copy(locked, buffer, 0, buffer.Length);
                entries.Add(new ClipboardFormatEntry(fmt, formatName, buffer));
            }
            finally
            {
                _ = NativeMethods.GlobalUnlock(hData);
            }
        }

        return entries;
    }

    internal static bool WriteEntriesLocked(IReadOnlyList<ClipboardFormatEntry> entries)
    {
        bool allWritten = true;
        foreach (var entry in entries)
        {
            uint formatId = entry.FormatId;
            if (formatId == 0 && !string.IsNullOrEmpty(entry.FormatName))
            {
                formatId = NativeMethods.RegisterClipboardFormatW(entry.FormatName);
            }

            if (formatId == 0)
            {
                allWritten = false;
                continue;
            }

            if (formatId == NativeMethods.CF_BITMAP)
            {
                allWritten &= WriteBitmapEntryLocked(entry.Data);
            }
            else if (formatId == NativeMethods.CF_PALETTE)
            {
                allWritten &= WritePaletteEntryLocked(entry.Data);
            }
            else
            {
                allWritten &= WriteGlobalBytesLocked(formatId, entry.Data);
            }
        }

        return allWritten;
    }

    internal static bool WriteGlobalBytesLocked(uint formatId, byte[] bytes)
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

    private const int SerializedBitmapHeaderBytes = 20;

    internal static unsafe byte[]? TrySerializeHBitmapLocked(nint hBitmap)
    {
        if (hBitmap == 0)
        {
            return null;
        }

        // WHY: CopyImage without LR_CREATEDIBSECTION normalizes both DDBs and DIBSections into a top-down DDB.
        nint hDdb = NativeMethods.CopyImage(hBitmap, NativeMethods.IMAGE_BITMAP, 0, 0, 0);
        if (hDdb == 0)
        {
            return null;
        }

        try
        {
            int got = NativeMethods.GetObjectW(hDdb, Marshal.SizeOf<NativeMethods.BITMAP>(), out var bm);
            if (got <= 0 || bm.bmWidth <= 0 || bm.bmHeight <= 0 || bm.bmWidthBytes <= 0 || bm.bmPlanes == 0 || bm.bmBitsPixel == 0)
            {
                return null;
            }

            long pixelByteCount = (long)bm.bmHeight * bm.bmWidthBytes * bm.bmPlanes;
            if (pixelByteCount <= 0 || pixelByteCount > 64 * 1024 * 1024)
            {
                return null;
            }

            int pixelLen = (int)pixelByteCount;
            byte[] buffer = new byte[SerializedBitmapHeaderBytes + pixelLen];
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(buffer.AsSpan(0, 4), bm.bmWidth);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(buffer.AsSpan(4, 4), bm.bmHeight);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(buffer.AsSpan(8, 4), bm.bmWidthBytes);
            System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(12, 2), bm.bmPlanes);
            System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(14, 2), bm.bmBitsPixel);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(buffer.AsSpan(16, 4), pixelLen);

            fixed (byte* pPixels = &buffer[SerializedBitmapHeaderBytes])
            {
                int copied = NativeMethods.GetBitmapBits(hDdb, pixelLen, (nint)pPixels);
                if (copied != pixelLen)
                {
                    return null;
                }
            }

            return buffer;
        }
        finally
        {
            _ = NativeMethods.DeleteObject(hDdb);
        }
    }

    internal static unsafe nint RecreateHBitmapFromBytes(ReadOnlySpan<byte> data)
    {
        if (data.Length <= SerializedBitmapHeaderBytes)
        {
            return 0;
        }

        int width = System.Buffers.Binary.BinaryPrimitives.ReadInt32LittleEndian(data[..4]);
        int height = System.Buffers.Binary.BinaryPrimitives.ReadInt32LittleEndian(data.Slice(4, 4));
        int widthBytes = System.Buffers.Binary.BinaryPrimitives.ReadInt32LittleEndian(data.Slice(8, 4));
        ushort planes = System.Buffers.Binary.BinaryPrimitives.ReadUInt16LittleEndian(data.Slice(12, 2));
        ushort bitsPixel = System.Buffers.Binary.BinaryPrimitives.ReadUInt16LittleEndian(data.Slice(14, 2));
        int pixelLen = System.Buffers.Binary.BinaryPrimitives.ReadInt32LittleEndian(data.Slice(16, 4));

        if (width <= 0 || height <= 0 || widthBytes <= 0 || planes == 0 || bitsPixel == 0 ||
            pixelLen <= 0 || data.Length != SerializedBitmapHeaderBytes + pixelLen ||
            (long)height * widthBytes * planes != pixelLen)
        {
            return 0;
        }

        // WHY: CreateBitmap requires 16-bit word-aligned scanlines; pad rows if the source DDB had odd byte stride.
        int alignedStride = ((width * bitsPixel + 15) / 16) * 2;
        ReadOnlySpan<byte> pixels = data.Slice(SerializedBitmapHeaderBytes, pixelLen);
        if (widthBytes == alignedStride)
        {
            fixed (byte* pPixels = pixels)
            {
                return NativeMethods.CreateBitmap(width, height, planes, bitsPixel, (nint)pPixels);
            }
        }

        long alignedTotal = (long)height * alignedStride * planes;
        if (alignedTotal <= 0 || alignedTotal > 64 * 1024 * 1024)
        {
            return 0;
        }

        byte[] alignedPixels = new byte[(int)alignedTotal];
        int copyRowBytes = Math.Min(widthBytes, alignedStride);
        int totalRows = height * planes;
        for (int r = 0; r < totalRows; r++)
        {
            pixels.Slice(r * widthBytes, copyRowBytes).CopyTo(alignedPixels.AsSpan(r * alignedStride, copyRowBytes));
        }

        fixed (byte* pAligned = alignedPixels)
        {
            return NativeMethods.CreateBitmap(width, height, planes, bitsPixel, (nint)pAligned);
        }
    }

    private static bool WriteBitmapEntryLocked(byte[] bytes)
    {
        nint hBitmap = RecreateHBitmapFromBytes(bytes);
        if (hBitmap == 0)
        {
            return false;
        }

        if (NativeMethods.SetClipboardData(NativeMethods.CF_BITMAP, hBitmap) == 0)
        {
            _ = NativeMethods.DeleteObject(hBitmap);
            return false;
        }

        return true;
    }

    internal static unsafe byte[]? TrySerializeHPaletteLocked(nint hPalette)
    {
        if (hPalette == 0)
        {
            return null;
        }

        uint count = NativeMethods.GetPaletteEntries(hPalette, 0, 0, 0);
        if (count == 0 || count > ushort.MaxValue)
        {
            return null;
        }

        byte[] logPalette = new byte[4 + (int)(count * 4)];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(logPalette.AsSpan(0, 2), 0x0300);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(logPalette.AsSpan(2, 2), (ushort)count);
        fixed (byte* pEntries = &logPalette[4])
        {
            uint read = NativeMethods.GetPaletteEntries(hPalette, 0, count, (nint)pEntries);
            if (read != count)
            {
                return null;
            }
        }

        return logPalette;
    }

    internal static unsafe nint RecreateHPaletteFromBytes(ReadOnlySpan<byte> logPalette)
    {
        if (logPalette.Length < 8 || ((logPalette.Length - 4) % 4) != 0)
        {
            return 0;
        }

        ushort version = System.Buffers.Binary.BinaryPrimitives.ReadUInt16LittleEndian(logPalette[..2]);
        ushort count = System.Buffers.Binary.BinaryPrimitives.ReadUInt16LittleEndian(logPalette.Slice(2, 2));
        if (version != 0x0300 || count == 0 || logPalette.Length != 4 + count * 4)
        {
            return 0;
        }

        fixed (byte* pLogPal = logPalette)
        {
            return NativeMethods.CreatePalette((nint)pLogPal);
        }
    }

    private static bool WritePaletteEntryLocked(byte[] bytes)
    {
        nint hPalette = RecreateHPaletteFromBytes(bytes);
        if (hPalette == 0)
        {
            return false;
        }

        if (NativeMethods.SetClipboardData(NativeMethods.CF_PALETTE, hPalette) == 0)
        {
            _ = NativeMethods.DeleteObject(hPalette);
            return false;
        }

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

    private bool TryOpenClipboardWithRetry(bool requireOwnerWindow)
    {
        nint ownerHwnd = _ownerWindowProvider?.Invoke() ?? 0;
        if (requireOwnerWindow && ownerHwnd == 0)
        {
            // WHY: EmptyClipboard requires a non-null owner window handle per Win32 contract.
            return false;
        }

        for (int attempt = 0; attempt < OpenRetryAttempts; attempt++)
        {
            if (NativeMethods.OpenClipboard(ownerHwnd))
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

    private const ushort VkA = 0x41;
    private const ushort VkC = 0x43;
    private const ushort VkE = 0x45;
    private const ushort VkK = 0x4B;
    private const ushort VkU = 0x55;
    private const ushort VkV = 0x56;
    private const ushort VkY = 0x59;

    private static readonly ushort[] AllModifierVks =
    [
        NativeMethods.VK_LSHIFT,
        NativeMethods.VK_RSHIFT,
        NativeMethods.VK_SHIFT,
        NativeMethods.VK_LCONTROL,
        NativeMethods.VK_RCONTROL,
        NativeMethods.VK_CONTROL,
        NativeMethods.VK_LMENU,
        NativeMethods.VK_RMENU,
        NativeMethods.VK_MENU,
        NativeMethods.VK_LWIN,
        NativeMethods.VK_RWIN,
    ];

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

    public static bool AreHeldKeysReleased()
    {
        if ((NativeMethods.GetAsyncKeyState(NativeMethods.VK_RETURN) & 0x8000) != 0)
        {
            return false;
        }

        for (int vk = NativeMethods.VK_F1; vk <= NativeMethods.VK_F24; vk++)
        {
            if ((NativeMethods.GetAsyncKeyState(vk) & 0x8000) != 0)
            {
                return false;
            }
        }

        foreach (ushort modVk in AllModifierVks)
        {
            if ((NativeMethods.GetAsyncKeyState(modVk) & 0x8000) != 0)
            {
                return false;
            }
        }

        return true;
    }

    public void SendCleanCtrlC() => SendCleanCtrlKey(VkC);

    public void SendCleanCtrlA() => SendCleanCtrlKey(VkA);

    public void SendCleanCtrlV() => SendCleanCtrlKey(VkV);

    public void SendCleanCtrlE() => SendCleanCtrlKey(VkE);

    public void SendCleanCtrlK(int repeat = 1) => SendCleanCtrlKey(VkK, repeat);

    public void SendCleanCtrlU() => SendCleanCtrlKey(VkU);

    public void SendCleanCtrlY() => SendCleanCtrlKey(VkY);

    public void SendCleanCtrlShiftV() => SendCleanCtrlShiftKey(VkV);

    public void SendCleanShiftInsert()
    {
        try
        {
            ReleaseModifiers(AllModifierVks);
            NativeMethods.INPUT[] chord =
            [
                MakeKeyInput(NativeMethods.VK_LSHIFT, keyUp: false),
                MakeKeyInput(NativeMethods.VK_INSERT, keyUp: false),
                MakeKeyInput(NativeMethods.VK_INSERT, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LSHIFT, keyUp: true),
            ];
            _ = NativeMethods.SendInput((uint)chord.Length, chord, Marshal.SizeOf<NativeMethods.INPUT>());
        }
        finally
        {
            NativeMethods.INPUT[] safety =
            [
                MakeKeyInput(NativeMethods.VK_INSERT, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LSHIFT, keyUp: true),
            ];
            _ = NativeMethods.SendInput((uint)safety.Length, safety, Marshal.SizeOf<NativeMethods.INPUT>());
        }
    }

    public void SendCleanKey(ushort vk, int repeat = 1)
    {
        if (repeat <= 0)
        {
            return;
        }

        ReleaseModifiers(AllModifierVks);
        var inputs = new NativeMethods.INPUT[repeat * 2];
        for (int i = 0; i < repeat; i++)
        {
            inputs[i * 2] = MakeKeyInput(vk, keyUp: false);
            inputs[i * 2 + 1] = MakeKeyInput(vk, keyUp: true);
        }

        _ = NativeMethods.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<NativeMethods.INPUT>());
    }

    public void SendCleanCtrlKey(ushort vk, int repeat = 1)
    {
        if (repeat <= 0)
        {
            return;
        }

        try
        {
            ReleaseModifiers(NonCtrlModifierVks);
            var inputs = new NativeMethods.INPUT[repeat * 4];
            for (int i = 0; i < repeat; i++)
            {
                inputs[i * 4] = MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: false);
                inputs[i * 4 + 1] = MakeKeyInput(vk, keyUp: false);
                inputs[i * 4 + 2] = MakeKeyInput(vk, keyUp: true);
                inputs[i * 4 + 3] = MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: true);
            }

            _ = NativeMethods.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<NativeMethods.INPUT>());
        }
        finally
        {
            // WHY: An interrupted injection must never leave a key or Control held down.
            NativeMethods.INPUT[] safetyKeyUps =
            [
                MakeKeyInput(vk, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: true),
            ];

            if ((NativeMethods.GetAsyncKeyState(NativeMethods.VK_RCONTROL) & 0x8000) != 0)
            {
                safetyKeyUps = [.. safetyKeyUps, MakeKeyInput(NativeMethods.VK_RCONTROL, keyUp: true)];
            }

            _ = NativeMethods.SendInput((uint)safetyKeyUps.Length, safetyKeyUps, Marshal.SizeOf<NativeMethods.INPUT>());
        }
    }

    public void SendCleanCtrlShiftKey(ushort vk)
    {
        try
        {
            ReleaseModifiers(AllModifierVks);
            NativeMethods.INPUT[] chord =
            [
                MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: false),
                MakeKeyInput(NativeMethods.VK_LSHIFT, keyUp: false),
                MakeKeyInput(vk, keyUp: false),
                MakeKeyInput(vk, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LSHIFT, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: true),
            ];
            _ = NativeMethods.SendInput((uint)chord.Length, chord, Marshal.SizeOf<NativeMethods.INPUT>());
        }
        finally
        {
            NativeMethods.INPUT[] safety =
            [
                MakeKeyInput(vk, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LSHIFT, keyUp: true),
                MakeKeyInput(NativeMethods.VK_LCONTROL, keyUp: true),
            ];
            _ = NativeMethods.SendInput((uint)safety.Length, safety, Marshal.SizeOf<NativeMethods.INPUT>());
        }
    }

    private static void ReleaseModifiers(ushort[] vks)
    {
        var releaseModifiers = new List<NativeMethods.INPUT>(vks.Length);
        foreach (ushort modVk in vks)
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
    }

    internal static NativeMethods.INPUT CreateTaggedKeyInput(ushort vk, bool keyUp) =>
        MakeKeyInput(vk, keyUp);

    private static NativeMethods.INPUT MakeKeyInput(ushort vk, bool keyUp)
    {
        uint flags = keyUp ? NativeMethods.KEYEVENTF_KEYUP : 0u;
        if (vk is NativeMethods.VK_RCONTROL or NativeMethods.VK_RMENU or NativeMethods.VK_LWIN or NativeMethods.VK_RWIN
            or NativeMethods.VK_INSERT or NativeMethods.VK_DELETE or NativeMethods.VK_HOME or NativeMethods.VK_END
            or NativeMethods.VK_PRIOR or NativeMethods.VK_NEXT or NativeMethods.VK_LEFT or NativeMethods.VK_UP
            or NativeMethods.VK_RIGHT or NativeMethods.VK_DOWN)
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
