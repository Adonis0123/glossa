using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using Glossa.Core;

namespace Glossa.Capture;

public enum WriteRouteKind
{
    Ignore,
    Compose,
    Replace,
}

public readonly record struct WriteRoute(
    WriteRouteKind Kind,
    string? Text = null,
    bool WholeField = false,
    bool Pastes = false)
{
    public static readonly WriteRoute Ignore = new(WriteRouteKind.Ignore);
    public static WriteRoute Compose(bool pastes) => new(WriteRouteKind.Compose, Pastes: pastes);
    public static WriteRoute Replace(string text, bool wholeField) => new(WriteRouteKind.Replace, Text: text, WholeField: wholeField);
}

public enum InputFieldObstacle
{
    Unreadable,
    NoChinese,
    NeedsSelection,
    ElevatedWindow,
}

public enum TerminalKind
{
    None,
    WindowsTerminal,
    Conhost,
    Xterm,
    Mintty,
    Alacritty,
    WezTerm,
    Other,
}

public sealed record InputFieldFacts
{
    public string? ControlType { get; init; }
    public string? ClassName { get; init; }
    public string? WindowClassName { get; init; }
    public string? FocusClassName { get; init; }
    public string? AriaRole { get; init; }
    public string? AutomationId { get; init; }
    public bool IsPassword { get; init; }
    public bool IsReadOnly { get; init; }
    public bool IsElevated { get; init; }
    public TerminalKind TerminalKind { get; init; }
    public bool AcceptsText { get; init; }
    public bool IsClassicWin32Edit { get; init; }
    public bool IsPlainWin32Edit { get; init; }
    public string? Value { get; init; }
    public string? Placeholder { get; init; }
    public string? SelectedText { get; init; }
    public int? SelectionStart { get; init; }
    public int? SelectionLength { get; init; }
    public bool HasSelectionInfo { get; init; }
    public bool IsSelectionTruncated { get; init; }
    public bool IsValueTruncated { get; init; }
    public bool HasAttachments { get; init; }
    public WritingDraft? Draft { get; init; }

    public bool IsSecure => IsPassword;
    public bool IsTerminal => TerminalKind != TerminalKind.None;

    // WHY: Windows Terminal, Conhost, and web xterm report a caret rectangle inside the terminal viewport.
    public bool ReportsCaret => TerminalKind is TerminalKind.WindowsTerminal or TerminalKind.Conhost or TerminalKind.Xterm;

    // WHY: Chromium answers with the whole page, window, or pane until its accessibility tree is ready.
    public bool IsStillLoading =>
        !AcceptsText &&
        !IsTerminal &&
        !IsSecure &&
        !IsElevated &&
        (string.IsNullOrEmpty(ControlType) ||
         string.Equals(ControlType, "ControlType.Window", StringComparison.OrdinalIgnoreCase) ||
         string.Equals(ControlType, "ControlType.Pane", StringComparison.OrdinalIgnoreCase) ||
         string.Equals(ControlType, "ControlType.Document", StringComparison.OrdinalIgnoreCase));

    public bool IsWholeMessage
    {
        get
        {
            if (IsSelectionTruncated)
            {
                return false;
            }

            if (string.IsNullOrEmpty(SelectedText))
            {
                return HasNoSelection;
            }

            if (!HasAttachments || Draft is null)
            {
                return false;
            }

            // WHY: Require the selection to match the entire message rather than a partial selection spanning an inline attachment.
            var selectedPlain = WritingText.Plain(SelectedText);
            if (selectedPlain.Length == 0)
            {
                return false;
            }

            if (!string.IsNullOrEmpty(Value) &&
                !IsValueTruncated &&
                string.Equals(selectedPlain, WritingText.Plain(Value), StringComparison.Ordinal))
            {
                return true;
            }

            if (string.Equals(selectedPlain, WritingText.Plain(Draft.Text), StringComparison.Ordinal))
            {
                return true;
            }

            var textOnlyPlain = WritingText.Plain(string.Concat(Draft.Pieces.Where(static p => p.IsText).Select(static p => p.Value)));
            return textOnlyPlain.Length > 0 && string.Equals(selectedPlain, textOnlyPlain, StringComparison.Ordinal);
        }
    }

    private bool HasNoSelection =>
        HasSelectionInfo &&
        string.IsNullOrEmpty(SelectedText) &&
        (SelectionLength ?? 0) == 0;
}

public sealed record ReplacementRecord(
    int[]? RuntimeId,
    nint Hwnd,
    uint ProcessId,
    string Original,
    string Translation,
    bool WholeField = true,
    int? ReplacedStart = null,
    string? PrefixContext = null,
    string? SuffixContext = null);

public sealed record LocatedReplacement(InputField Field, bool WholeField);

public interface IInputFieldHandle
{
    uint ProcessId { get; }
    nint WindowHwnd { get; }
    nint FocusHwnd { get; }
    int[]? RuntimeId { get; }
    string AppName { get; }
    InputFieldFacts Facts { get; }

    bool IsSameElement(IInputFieldHandle? other);
    bool MatchesRecord(ReplacementRecord record);
    bool IsFrontmost();
    Task<bool> VerifyStillFocusedAsync(CancellationToken ct = default);
    Task<InputField?> RefreshCurrentAsync(CancellationToken ct = default);
    // WHY: Landing polls only need the live text value, skipping selection prefix cloning, ancestor walks, and PE disk lookups.
    async Task<string?> ReadCurrentValueAsync(CancellationToken ct = default) =>
        (await RefreshCurrentAsync(ct).ConfigureAwait(false))?.Facts.Value;
    // WHY: In documents truncated past MaxReadCharacters, verify replacement landing around the live TextPattern caret instead of the truncated prefix.
    Task<string?> ReadCaretWindowAsync(int lookbackChars, CancellationToken ct = default) =>
        Task.FromResult<string?>(null);
    Task<PixelRect?> GetAnchorRectAsync(CancellationToken ct = default);
    Task<PixelRect?> GetCaretRectAsync(CancellationToken ct = default);
    Task<bool> TrySelectRangeAsync(int start, int length, CancellationToken ct = default);
    Task<bool> TrySelectAllViaPatternAsync(CancellationToken ct = default);
    Task<InputField?> TrySelectRunAsync(string run, int pieceIndex, CancellationToken ct = default);
    Task<(string ScreenText, int? Columns)?> TryReadTerminalScreenDirectAsync(CancellationToken ct = default);
}

public sealed class InputField
{
    // WHY: Replacing a whole document by accident is worse than asking for a selection.
    public const int WholeFieldLimit = 2000;
    internal const int MaxReadCharacters = 16384;

    private static readonly HashSet<string> ProseControlTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        "ControlType.Group",
        "ControlType.Text",
        "ControlType.List",
        "ControlType.ListItem",
        "ControlType.Document",
        "ControlType.Pane",
        "ControlType.Edit",
    };

    private static readonly string[] AttachmentClassTokens =
    [
        "mention",
        "chip",
        "pill",
        "token",
        "skill",
        "attachment",
        "emoji",
    ];

    private readonly IInputFieldHandle _handle;

    internal IInputFieldHandle Handle => _handle;

    public InputField(IInputFieldHandle handle)
    {
        _handle = handle ?? throw new ArgumentNullException(nameof(handle));
    }

    public uint ProcessId => _handle.ProcessId;
    public nint WindowHwnd => _handle.WindowHwnd;
    public nint FocusHwnd => _handle.FocusHwnd;
    public int[]? RuntimeId => _handle.RuntimeId;
    public string AppName => _handle.AppName;
    public InputFieldFacts Facts => _handle.Facts;

    public WriteRoute Route => ComputeRoute(Facts);

    // WHY: Pasting over a selection Glossa cannot read, or one in another language, would delete text nobody asked to replace.
    public bool AcceptsPaste => Route.Kind switch
    {
        WriteRouteKind.Ignore => false,
        WriteRouteKind.Compose => Route.Pastes,
        WriteRouteKind.Replace => true,
        _ => false,
    };

    public bool IsSameElement(InputField? other) => other is not null && _handle.IsSameElement(other._handle);
    public bool MatchesRecord(ReplacementRecord record) => _handle.MatchesRecord(record);
    public bool IsFrontmost() => _handle.IsFrontmost();
    public Task<bool> VerifyStillFocusedAsync(CancellationToken ct = default) => _handle.VerifyStillFocusedAsync(ct);

    public Task<InputField?> CurrentAsync(CancellationToken ct = default) => _handle.RefreshCurrentAsync(ct);
    public Task<string?> ReadCurrentValueAsync(CancellationToken ct = default) => _handle.ReadCurrentValueAsync(ct);
    public Task<string?> ReadCaretWindowAsync(int lookbackChars, CancellationToken ct = default) => _handle.ReadCaretWindowAsync(lookbackChars, ct);
    public Task<PixelRect?> GetAnchorRectAsync(CancellationToken ct = default) => _handle.GetAnchorRectAsync(ct);
    public Task<PixelRect?> GetCaretRectAsync(CancellationToken ct = default) => _handle.GetCaretRectAsync(ct);
    public Task<bool> TrySelectRangeAsync(int start, int length, CancellationToken ct = default) => _handle.TrySelectRangeAsync(start, length, ct);
    public Task<bool> TrySelectAllViaPatternAsync(CancellationToken ct = default) => _handle.TrySelectAllViaPatternAsync(ct);
    public Task<InputField?> TrySelectRunAsync(string run, int pieceIndex, CancellationToken ct = default) => _handle.TrySelectRunAsync(run, pieceIndex, ct);
    public Task<(string ScreenText, int? Columns)?> TryReadTerminalScreenDirectAsync(CancellationToken ct = default) => _handle.TryReadTerminalScreenDirectAsync(ct);

    public async Task<bool> IsStillFocusedAsync(CancellationToken ct = default) =>
        await CurrentAsync(ct).ConfigureAwait(false) is not null;

    // WHY: The user may go back and select other text while the composer is open. A paste would delete it.
    public async Task<bool> IsReadyForPasteAsync(CancellationToken ct = default)
    {
        var now = await CurrentAsync(ct).ConfigureAwait(false);
        if (now is null)
        {
            return false;
        }

        return now.Facts.IsTerminal ||
               (now.Facts.HasSelectionInfo &&
                !now.Facts.IsSelectionTruncated &&
                (string.IsNullOrEmpty(now.Facts.SelectedText) ||
                 string.Equals(now.Facts.SelectedText, Facts.SelectedText, StringComparison.Ordinal)));
    }

    public async Task<bool> IsUnchangedAsync(CancellationToken ct = default)
    {
        var now = await CurrentAsync(ct).ConfigureAwait(false);
        if (now is null)
        {
            return false;
        }

        return string.Equals(now.Facts.Value, Facts.Value, StringComparison.Ordinal) &&
               now.Facts.SelectionStart == Facts.SelectionStart &&
               now.Facts.SelectionLength == Facts.SelectionLength &&
               string.Equals(now.Facts.SelectedText, Facts.SelectedText, StringComparison.Ordinal) &&
               now.Facts.HasAttachments == Facts.HasAttachments;
    }

    public async Task<LocatedReplacement?> LocateAsync(ReplacementRecord last, CancellationToken ct = default)
    {
        if (!MatchesRecord(last))
        {
            return null;
        }

        if (Holds(last.Translation, Facts) is { Kind: WriteRouteKind.Replace } direct)
        {
            if (direct.WholeField)
            {
                return last.WholeField ? new LocatedReplacement(this, WholeField: true) : null;
            }

            if (!last.WholeField &&
                (!last.ReplacedStart.HasValue ||
                 !Facts.SelectionStart.HasValue ||
                 Facts.SelectionStart.Value == last.ReplacedStart.Value))
            {
                return new LocatedReplacement(this, WholeField: false);
            }

            return null;
        }

        // WHY: After part of a message is replaced, only restore at the verified original offset so moving the caret to another occurrence cannot overwrite it.
        var translationLength = last.Translation.Length;
        if (!last.WholeField &&
            last.ReplacedStart is { } expectedStart &&
            Facts.HasSelectionInfo &&
            !Facts.IsSelectionTruncated &&
            Facts.SelectionStart is { } caret &&
            (Facts.SelectionLength ?? -1) == 0 &&
            caret - translationLength == expectedStart &&
            MatchesExpectedRangeAndContext(Facts.Value, expectedStart, last.Translation, last.PrefixContext, last.SuffixContext))
        {
            if (await TrySelectRangeAsync(expectedStart, translationLength, ct).ConfigureAwait(false))
            {
                await Task.Delay(40, CancellationToken.None).ConfigureAwait(false);
                var now = await CurrentAsync(ct).ConfigureAwait(false);
                if (now is not null &&
                    Holds(last.Translation, now.Facts) is { Kind: WriteRouteKind.Replace, WholeField: false } &&
                    (!now.Facts.SelectionStart.HasValue || now.Facts.SelectionStart.Value == expectedStart))
                {
                    return new LocatedReplacement(now, WholeField: false);
                }

                await TrySelectRangeAsync(caret, 0, CancellationToken.None).ConfigureAwait(false);
            }
        }

        return null;
    }

    internal static bool MatchesExpectedRangeAndContext(
        string? value,
        int expectedStart,
        string translation,
        string? prefixContext,
        string? suffixContext)
    {
        if (string.IsNullOrEmpty(value) ||
            expectedStart < 0 ||
            expectedStart + translation.Length > value.Length ||
            !string.Equals(value.Substring(expectedStart, translation.Length), translation, StringComparison.Ordinal))
        {
            return false;
        }

        if (!string.IsNullOrEmpty(prefixContext))
        {
            int prefixStart = expectedStart - prefixContext.Length;
            if (prefixStart < 0 || !string.Equals(value.Substring(prefixStart, prefixContext.Length), prefixContext, StringComparison.Ordinal))
            {
                return false;
            }
        }

        if (!string.IsNullOrEmpty(suffixContext))
        {
            int suffixStart = expectedStart + translation.Length;
            if (suffixStart + suffixContext.Length > value.Length ||
                !string.Equals(value.Substring(suffixStart, suffixContext.Length), suffixContext, StringComparison.Ordinal))
            {
                return false;
            }
        }

        return true;
    }

    public static WriteRoute ComputeRoute(InputFieldFacts? facts)
    {
        if (facts is null)
        {
            return WriteRoute.Compose(pastes: false);
        }

        if (facts.IsSecure)
        {
            return WriteRoute.Ignore;
        }

        if (facts.IsElevated)
        {
            return WriteRoute.Compose(pastes: false);
        }

        if (facts.IsTerminal)
        {
            return WriteRoute.Compose(pastes: true);
        }

        if (!facts.AcceptsText)
        {
            return WriteRoute.Compose(pastes: false);
        }

        if (facts.IsSelectionTruncated)
        {
            return WriteRoute.Compose(pastes: false);
        }

        if (!string.IsNullOrEmpty(facts.SelectedText))
        {
            // WHY: A selection that spans an image or attachment would take the attachment with it.
            if (facts.HasAttachments &&
                (facts.Draft is null ||
                 facts.SelectedText.Contains('\uFFFC') ||
                 !facts.Draft.Pieces.Any(piece => piece.IsText && piece.Value.Contains(facts.SelectedText, StringComparison.Ordinal))))
            {
                return WriteRoute.Compose(pastes: false);
            }

            return WritingText.HasChinese(facts.SelectedText)
                ? WriteRoute.Replace(facts.SelectedText, wholeField: false)
                : WriteRoute.Compose(pastes: false);
        }

        // WHY: Without knowing whether something is selected, a paste could delete it.
        if (!facts.HasSelectionInfo || (facts.SelectionLength ?? 0) != 0)
        {
            return WriteRoute.Compose(pastes: false);
        }

        var value = facts.Value;
        if (string.IsNullOrEmpty(value) ||
            facts.IsValueTruncated ||
            !WritingText.HasChinese(value) ||
            string.Equals(value, facts.Placeholder, StringComparison.Ordinal) ||
            facts.HasAttachments ||
            value.Contains('\uFFFC') ||
            value.Length > WholeFieldLimit)
        {
            return WriteRoute.Compose(pastes: true);
        }

        return WriteRoute.Replace(value, wholeField: true);
    }

    public static InputFieldObstacle ComputeObstacle(InputFieldFacts facts)
    {
        if (facts.IsElevated)
        {
            return InputFieldObstacle.ElevatedWindow;
        }

        if (!facts.AcceptsText || facts.IsTerminal)
        {
            return InputFieldObstacle.Unreadable;
        }

        if (!string.IsNullOrEmpty(facts.SelectedText))
        {
            return InputFieldObstacle.NoChinese;
        }

        if (!string.IsNullOrEmpty(facts.Value) &&
            !string.Equals(facts.Value, facts.Placeholder, StringComparison.Ordinal) &&
            WritingText.HasChinese(facts.Value))
        {
            return InputFieldObstacle.NeedsSelection;
        }

        return InputFieldObstacle.NoChinese;
    }

    public static WriteRoute? Holds(string translation, InputFieldFacts facts)
    {
        var expected = WritingText.Plain(translation);
        if (string.IsNullOrEmpty(expected) || facts.IsTerminal || facts.IsSecure || facts.IsElevated)
        {
            return null;
        }

        if (!string.IsNullOrEmpty(facts.SelectedText))
        {
            return string.Equals(WritingText.Plain(facts.SelectedText), expected, StringComparison.Ordinal)
                ? WriteRoute.Replace(facts.SelectedText, wholeField: false)
                : null;
        }

        if (!string.IsNullOrEmpty(facts.Value) &&
            facts.HasSelectionInfo &&
            (facts.SelectionLength ?? -1) == 0 &&
            !facts.HasAttachments &&
            string.Equals(WritingText.Plain(facts.Value), expected, StringComparison.Ordinal))
        {
            return WriteRoute.Replace(facts.Value, wholeField: true);
        }

        return null;
    }

    // WHY: Rich editors draw inline chips as styled groups or non-prose controls.
    public static bool IsAttachment(string? controlType, string? className, string? ariaRole = null)
    {
        if (string.IsNullOrEmpty(controlType) || !ProseControlTypes.Contains(controlType))
        {
            return true;
        }

        if (string.Equals(controlType, "ControlType.Group", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(controlType, "ControlType.Pane", StringComparison.OrdinalIgnoreCase))
        {
            if (HasAttachmentClassToken(className) || HasAttachmentClassToken(ariaRole))
            {
                return true;
            }
        }

        return false;
    }

    private static bool HasAttachmentClassToken(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return false;
        }

        foreach (var token in raw.Split([' ', '\t', ','], StringSplitOptions.RemoveEmptyEntries))
        {
            if (token.StartsWith("node-", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }

            foreach (var needle in AttachmentClassTokens)
            {
                if (token.Contains(needle, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
        }

        return false;
    }

    public static TerminalKind ClassifyTerminal(string? windowClass, string? focusClass, string? uiaClassName, string? automationId = null)
    {
        bool Matches(string? s, string needle) => !string.IsNullOrEmpty(s) && s.Contains(needle, StringComparison.OrdinalIgnoreCase);

        if (Matches(windowClass, "CASCADIA_HOSTING_WINDOW_CLASS") ||
            Matches(focusClass, "CASCADIA_HOSTING_WINDOW_CLASS") ||
            string.Equals(uiaClassName, "TermControl", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(focusClass, "TermControl", StringComparison.OrdinalIgnoreCase))
        {
            return TerminalKind.WindowsTerminal;
        }

        if (Matches(windowClass, "ConsoleWindowClass") ||
            Matches(focusClass, "ConsoleWindowClass") ||
            Matches(windowClass, "PseudoConsoleWindow") ||
            Matches(focusClass, "PseudoConsoleWindow"))
        {
            return TerminalKind.Conhost;
        }

        if (Matches(uiaClassName, "xterm") || Matches(automationId, "xterm"))
        {
            return TerminalKind.Xterm;
        }

        if (Matches(windowClass, "mintty") || Matches(focusClass, "mintty"))
        {
            return TerminalKind.Mintty;
        }

        if (string.Equals(windowClass, "Alacritty", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(focusClass, "Alacritty", StringComparison.OrdinalIgnoreCase))
        {
            return TerminalKind.Alacritty;
        }

        if (Matches(windowClass, "wezterm") || Matches(focusClass, "wezterm"))
        {
            return TerminalKind.WezTerm;
        }

        if (string.Equals(windowClass, "PuTTY", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(windowClass, "KiTTY", StringComparison.OrdinalIgnoreCase) ||
            Matches(windowClass, "VirtualConsoleClass"))
        {
            return TerminalKind.Other;
        }

        return TerminalKind.None;
    }
}

public interface IInputFieldLocator
{
    uint GetForegroundProcessId();
    Task<InputField?> GetFocusedAsync(uint? waitingForProcessId = null, CancellationToken ct = default);
}

public sealed class Win32InputFieldLocator : IInputFieldLocator
{
    private static readonly Guid IidIAccessible = new("618736E0-3C3D-11CF-810C-00AA00389B71");
    private static readonly ConcurrentDictionary<uint, long> WarmupTimestampsMs = new();
    private static readonly ConcurrentDictionary<uint, string> FriendlyAppNameCache = new();

    public uint GetForegroundProcessId()
    {
        nint fg = NativeMethods.GetForegroundWindow();
        if (fg == 0)
        {
            return 0;
        }

        _ = NativeMethods.GetWindowThreadProcessId(fg, out uint pid);
        return pid;
    }

    // WHY: The first F8 press in a browser-engine app (Chrome, Edge, Electron, Orca, Feishu) often meets an unfinished UIA tree.
    // Wake accessibility and poll briefly only while the user stays in that same app.
    public async Task<InputField?> GetFocusedAsync(uint? waitingForProcessId = null, CancellationToken ct = default)
    {
        return await Task.Run(async () =>
        {
            var startedMs = Environment.TickCount64;
            var warmed = false;

            while (true)
            {
                if (ct.IsCancellationRequested)
                {
                    return null;
                }

                nint fgHwnd = NativeMethods.GetForegroundWindow();
                uint fgPid = 0;
                if (fgHwnd != 0)
                {
                    _ = NativeMethods.GetWindowThreadProcessId(fgHwnd, out fgPid);
                }

                if (waitingForProcessId is { } expectedPid && fgPid != expectedPid)
                {
                    return null;
                }

                var field = ProbeFocusedNow(fgHwnd, fgPid);
                if (field is not null && !field.Facts.IsStillLoading)
                {
                    return field;
                }

                if (waitingForProcessId is not { } targetPid ||
                    targetPid == 0 ||
                    targetPid == (uint)Environment.ProcessId ||
                    fgHwnd == 0 ||
                    !IsWebEngineWindow(fgHwnd))
                {
                    return field;
                }

                if (!warmed)
                {
                    warmed = true;
                    WarmupWebEngineAccessibility(fgHwnd, targetPid);
                }

                var budgetMs = GetTreeWaitBudgetMs(targetPid);
                if (Environment.TickCount64 - startedMs >= budgetMs)
                {
                    return field;
                }

                try
                {
                    await Task.Delay(30, ct).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    return null;
                }
            }
        }, CancellationToken.None).ConfigureAwait(false);
    }

    internal static InputField? ProbeFocusedNow(nint fgHwnd, uint fgPid)
    {
        if (fgHwnd == 0 || fgPid == 0 || fgPid == (uint)Environment.ProcessId)
        {
            return null;
        }

        uint fgThreadId = NativeMethods.GetWindowThreadProcessId(fgHwnd, out _);
        var guiInfo = new NativeMethods.GUITHREADINFO { cbSize = Marshal.SizeOf<NativeMethods.GUITHREADINFO>() };
        bool hasGuiInfo = fgThreadId != 0 && NativeMethods.GetGUIThreadInfo(fgThreadId, ref guiInfo);
        nint focusHwnd = hasGuiInfo && guiInfo.hwndFocus != 0 ? guiInfo.hwndFocus : fgHwnd;
        string fgClass = NativeMethods.GetWindowClassName(fgHwnd);
        string focusClass = NativeMethods.GetWindowClassName(focusHwnd);
        string appName = ResolveFriendlyAppName(fgHwnd, fgPid);

        if (UipiInspector.IsBlockedByUipi(fgHwnd))
        {
            var elevatedFacts = new InputFieldFacts
            {
                WindowClassName = fgClass,
                FocusClassName = focusClass,
                IsElevated = true,
            };
            return new InputField(new Win32InputFieldHandle(null, fgHwnd, focusHwnd, fgPid, null, appName, elevatedFacts));
        }

        AutomationElement? focused = null;
        try
        {
            focused = AutomationElement.FocusedElement;
        }
        catch
        {
        }

        if (focused is not null)
        {
            try
            {
                var elPid = (uint)focused.Current.ProcessId;
                if (elPid == (uint)Environment.ProcessId)
                {
                    return null;
                }

                var runtimeId = focused.GetRuntimeId();
                var facts = ReadFacts(focused, fgHwnd, focusHwnd, fgClass, focusClass, hasGuiInfo ? guiInfo : null);
                return new InputField(new Win32InputFieldHandle(focused, fgHwnd, focusHwnd, elPid != 0 ? elPid : fgPid, runtimeId, appName, facts));
            }
            catch
            {
            }
        }

        // WHY: Fallback when UIA FocusedElement throws (e.g. classic terminal or Win32 control during redraw).
        var fallbackTerminal = InputField.ClassifyTerminal(fgClass, focusClass, null);
        if (fallbackTerminal != TerminalKind.None)
        {
            var termFacts = new InputFieldFacts
            {
                WindowClassName = fgClass,
                FocusClassName = focusClass,
                TerminalKind = fallbackTerminal,
                AcceptsText = false,
            };
            return new InputField(new Win32InputFieldHandle(null, fgHwnd, focusHwnd, fgPid, null, appName, termFacts));
        }

        return null;
    }

    private static InputFieldFacts ReadFacts(
        AutomationElement element,
        nint fgHwnd,
        nint focusHwnd,
        string fgClass,
        string focusClass,
        NativeMethods.GUITHREADINFO? guiInfo)
    {
        var current = element.Current;
        string? controlType = current.ControlType?.ProgrammaticName;
        string? uiaClass = current.ClassName;
        string? automationId = current.AutomationId;
        string? helpText = current.HelpText;
        bool isPassword = current.IsPassword || IsWin32PasswordEdit(focusHwnd, focusClass);

        if (isPassword)
        {
            return new InputFieldFacts
            {
                ControlType = controlType,
                ClassName = uiaClass,
                WindowClassName = fgClass,
                FocusClassName = focusClass,
                AutomationId = automationId,
                IsPassword = true,
            };
        }

        var terminalKind = InputField.ClassifyTerminal(fgClass, focusClass, uiaClass, automationId);
        // WHY: Only browser/Electron hosts embed xterm.js; skip the 8-level parent UIA walk for native Win32/WPF windows.
        if (terminalKind == TerminalKind.None && IsPotentialWebHostClass(fgClass) && IsXtermElementOrAncestor(element, fgClass, current.Name))
        {
            terminalKind = TerminalKind.Xterm;
        }

        if (terminalKind != TerminalKind.None)
        {
            // WHY: A terminal's value is its whole screen buffer; DraftWriter reads the message box directly.
            return new InputFieldFacts
            {
                ControlType = controlType,
                ClassName = uiaClass,
                WindowClassName = fgClass,
                FocusClassName = focusClass,
                AutomationId = automationId,
                TerminalKind = terminalKind,
            };
        }

        bool hasValuePattern = false;
        bool? isValueReadOnly = null;
        string? valueFromPattern = null;
        if (element.TryGetCurrentPattern(ValuePattern.Pattern, out object? vpObj) && vpObj is ValuePattern vp)
        {
            hasValuePattern = true;
            try
            {
                isValueReadOnly = vp.Current.IsReadOnly;
                valueFromPattern = vp.Current.Value;
            }
            catch
            {
            }
        }

        bool hasTextPattern = false;
        bool? isTextReadOnly = null;
        string? valueFromText = null;
        string? selectedText = null;
        int? selectionStart = null;
        int? selectionLength = null;
        bool hasSelectionInfo = false;
        bool isSelectionTruncated = false;
        bool isValueTruncated = false;

        if (element.TryGetCurrentPattern(TextPattern.Pattern, out object? tpObj) && tpObj is TextPattern tp)
        {
            hasTextPattern = true;
            try
            {
                var docRange = tp.DocumentRange;
                if (docRange is not null)
                {
                    object? roAttr = docRange.GetAttributeValue(TextPattern.IsReadOnlyAttribute);
                    if (roAttr is bool roBool)
                    {
                        isTextReadOnly = roBool;
                    }

                    string rawDoc = docRange.GetText(InputField.MaxReadCharacters + 1);
                    if (rawDoc.Length > InputField.MaxReadCharacters)
                    {
                        isValueTruncated = true;
                        rawDoc = rawDoc[..InputField.MaxReadCharacters];
                    }

                    valueFromText = NormalizeExtractedText(rawDoc);

                    TextPatternRange[]? selRanges = tp.GetSelection();
                    if (selRanges is { Length: > 0 })
                    {
                        var firstSel = selRanges[0];
                        string rawSel = firstSel.GetText(InputField.MaxReadCharacters + 1);
                        if (rawSel.Length > InputField.MaxReadCharacters)
                        {
                            isSelectionTruncated = true;
                            selectedText = null;
                            selectionLength = null;
                            hasSelectionInfo = false;
                        }
                        else
                        {
                            selectedText = NormalizeExtractedText(rawSel);
                            selectionLength = selectedText.Length;
                            hasSelectionInfo = true;

                            try
                            {
                                var prefix = docRange.Clone();
                                prefix.MoveEndpointByRange(TextPatternRangeEndpoint.End, firstSel, TextPatternRangeEndpoint.Start);
                                selectionStart = TryComputeTextPatternSelectionStart(prefix.GetText(InputField.MaxReadCharacters + 1));
                            }
                            catch
                            {
                            }
                        }
                    }
                }
            }
            catch
            {
                hasSelectionInfo = false;
                selectedText = null;
                selectionStart = null;
                selectionLength = null;
            }
        }

        bool isClassicEdit = IsClassicWin32EditClass(focusClass) || IsClassicWin32EditClass(uiaClass);
        bool isPlainEdit = IsPlainWin32EditClass(focusClass) || IsPlainWin32EditClass(uiaClass);
        string? rawValueFromPattern = valueFromPattern;
        string? value = valueFromText ?? NormalizeNullable(rawValueFromPattern);

        // WHY: Plain Win32 Edit controls report EM_GETSEL offsets in raw CRLF coordinates; share the exact selection resolver with TryRefreshElementFast so long classic edits never disagree.
        if (isClassicEdit && focusHwnd != 0 && value is not null &&
            (!hasSelectionInfo || (selectionStart is null && !isSelectionTruncated)) &&
            TryGetWin32EditSelection(focusHwnd, out int emStart, out int emEnd))
        {
            ResolveClassicEditSelection(
                focusHwnd,
                isPlainEdit,
                rawValueFromPattern,
                value,
                isValueTruncated,
                emStart,
                emEnd,
                ref hasSelectionInfo,
                ref isSelectionTruncated,
                ref selectionStart,
                ref selectionLength,
                ref selectedText);
        }

        bool hasCaret = guiInfo is { } gi &&
                        ((gi.flags & NativeMethods.GUI_CARETBLINKING) != 0 || gi.hwndCaret != 0);

        bool isReadOnly = isValueReadOnly == true || isTextReadOnly == true;
        bool acceptsText = !isReadOnly && DetermineAcceptsText(controlType, hasValuePattern, isValueReadOnly, hasTextPattern, isTextReadOnly, hasCaret, isClassicEdit);

        string? placeholder = !string.IsNullOrEmpty(helpText) ? helpText : null;
        if (placeholder is null && !string.IsNullOrEmpty(value) &&
            string.Equals(value, current.Name, StringComparison.Ordinal) &&
            string.Equals(controlType, "ControlType.Edit", StringComparison.OrdinalIgnoreCase))
        {
            // WHY: Some custom controls mirror placeholder text into both Name and Value when empty.
            placeholder = null;
        }

        var (hasAttachments, draft) = acceptsText ? CollectRichContents(element, value) : (false, null);

        return new InputFieldFacts
        {
            ControlType = controlType,
            ClassName = uiaClass,
            WindowClassName = fgClass,
            FocusClassName = focusClass,
            AutomationId = automationId,
            IsPassword = false,
            IsReadOnly = isReadOnly,
            IsElevated = false,
            TerminalKind = TerminalKind.None,
            AcceptsText = acceptsText,
            IsClassicWin32Edit = isClassicEdit,
            IsPlainWin32Edit = isPlainEdit,
            Value = value,
            Placeholder = placeholder,
            SelectedText = selectedText,
            SelectionStart = selectionStart,
            SelectionLength = selectionLength,
            HasSelectionInfo = hasSelectionInfo,
            IsSelectionTruncated = isSelectionTruncated,
            IsValueTruncated = isValueTruncated,
            HasAttachments = hasAttachments,
            Draft = draft,
        };
    }

    private static bool DetermineAcceptsText(
        string? controlType,
        bool hasValuePattern,
        bool? isValueReadOnly,
        bool hasTextPattern,
        bool? isTextReadOnly,
        bool hasCaret,
        bool isClassicEdit)
    {
        if (isClassicEdit)
        {
            return isValueReadOnly != true;
        }

        if (string.Equals(controlType, "ControlType.Edit", StringComparison.OrdinalIgnoreCase))
        {
            return isValueReadOnly != true;
        }

        if (string.Equals(controlType, "ControlType.ComboBox", StringComparison.OrdinalIgnoreCase))
        {
            return (hasValuePattern && isValueReadOnly == false) || hasCaret;
        }

        if (string.Equals(controlType, "ControlType.Document", StringComparison.OrdinalIgnoreCase))
        {
            if (isValueReadOnly == false || isTextReadOnly == false)
            {
                return true;
            }

            return isTextReadOnly != true && isValueReadOnly != true && hasCaret;
        }

        if (hasValuePattern && isValueReadOnly == false)
        {
            return true;
        }

        if (hasTextPattern && isTextReadOnly == false)
        {
            return true;
        }

        return false;
    }

    private static (bool HasAttachments, WritingDraft? Draft) CollectRichContents(AutomationElement element, string? textValue)
    {
        bool hasEmbeddedChar = !string.IsNullOrEmpty(textValue) && textValue.Contains('\uFFFC');
        var pieces = new List<(WritingDraftPiece Piece, AutomationElement Element)>();
        if (!CollectRichPieces(element, pieces))
        {
            return (true, null);
        }

        var draft = new WritingDraft(pieces.Select(static p => p.Piece));
        if (draft.HasMarkers)
        {
            return (true, draft);
        }

        return (hasEmbeddedChar, null);
    }

    internal static bool CollectRichPieces(
        AutomationElement container,
        List<(WritingDraftPiece Piece, AutomationElement Element)> pieces)
    {
        TreeWalker walker = TreeWalker.ControlViewWalker;
        AutomationElement? child;
        try
        {
            child = walker.GetFirstChild(container);
        }
        catch
        {
            return true;
        }

        while (child is not null)
        {
            // WHY: A field with 200+ UIA children is a full document, not a short chat draft.
            if (pieces.Count >= 200)
            {
                return false;
            }

            try
            {
                var cur = child.Current;
                var ctName = cur.ControlType?.ProgrammaticName;
                var cls = cur.ClassName;
                if (InputField.IsAttachment(ctName, cls))
                {
                    pieces.Add((WritingDraftPiece.Marker(ExtractChipLabel(child)), child));
                }
                else if (string.Equals(ctName, "ControlType.Text", StringComparison.OrdinalIgnoreCase))
                {
                    pieces.Add((WritingDraftPiece.Text(cur.Name ?? string.Empty), child));
                }
                else if (!CollectRichPieces(child, pieces))
                {
                    return false;
                }
            }
            catch
            {
            }

            try
            {
                child = walker.GetNextSibling(child);
            }
            catch
            {
                break;
            }
        }

        return true;
    }

    private static string ExtractChipLabel(AutomationElement chip)
    {
        try
        {
            if (!string.IsNullOrEmpty(chip.Current.Name))
            {
                return chip.Current.Name;
            }
        }
        catch
        {
        }

        var sb = new StringBuilder();
        var walker = TreeWalker.ControlViewWalker;
        try
        {
            for (var c = walker.GetFirstChild(chip); c is not null; c = walker.GetNextSibling(c))
            {
                if (!string.IsNullOrEmpty(c.Current.Name))
                {
                    sb.Append(c.Current.Name);
                }
            }
        }
        catch
        {
        }

        return sb.Length > 0 ? sb.ToString() : "[Attachment]";
    }

    private static bool IsXtermElementOrAncestor(AutomationElement element, string fgClass, string? elementName)
    {
        if (fgClass.Contains("Chrome_WidgetWin", StringComparison.OrdinalIgnoreCase) &&
            !string.IsNullOrEmpty(elementName) &&
            (elementName.Equals("Terminal input", StringComparison.OrdinalIgnoreCase) ||
             elementName.StartsWith("Terminal ", StringComparison.OrdinalIgnoreCase)))
        {
            return true;
        }

        try
        {
            var walker = TreeWalker.ControlViewWalker;
            var cursor = element;
            int pid = element.Current.ProcessId;
            for (int depth = 0; depth < 8 && cursor is not null; depth++)
            {
                if (cursor == AutomationElement.RootElement)
                {
                    break;
                }

                var cur = cursor.Current;
                if (pid != 0 && cur.ProcessId != 0 && cur.ProcessId != pid)
                {
                    break;
                }

                if ((!string.IsNullOrEmpty(cur.ClassName) && cur.ClassName.Contains("xterm", StringComparison.OrdinalIgnoreCase)) ||
                    (!string.IsNullOrEmpty(cur.AutomationId) && cur.AutomationId.Contains("xterm", StringComparison.OrdinalIgnoreCase)))
                {
                    return true;
                }

                cursor = walker.GetParent(cursor);
            }
        }
        catch
        {
        }

        return false;
    }

    private static bool IsPlainWin32EditClass(string? className) =>
        !string.IsNullOrEmpty(className) &&
        className.Equals("Edit", StringComparison.OrdinalIgnoreCase);

    private static bool IsClassicWin32EditClass(string? className) =>
        !string.IsNullOrEmpty(className) &&
        (className.Equals("Edit", StringComparison.OrdinalIgnoreCase) ||
         className.StartsWith("RichEdit", StringComparison.OrdinalIgnoreCase) ||
         className.StartsWith("RICHEDIT", StringComparison.OrdinalIgnoreCase));

    private static bool IsWin32PasswordEdit(nint hwnd, string? className)
    {
        if (hwnd == 0 || !IsClassicWin32EditClass(className))
        {
            return false;
        }

        nint style = NativeMethods.GetWindowLongPtr(hwnd, NativeMethods.GWL_STYLE);
        return (style & NativeMethods.ES_PASSWORD) != 0;
    }

    private static bool TryGetWin32EditSelection(nint hwnd, out int start, out int end)
    {
        start = 0;
        end = 0;
        if (hwnd == 0)
        {
            return false;
        }

        // WHY: Initialize sentinels to uint.MaxValue so controls that ignore pointer arguments cannot fake a (0, 0) empty selection;
        // standard Edit/RichEdit overwrite both 32-bit DWORDs even past 65,535 chars.
        uint rawStart = uint.MaxValue;
        uint rawEnd = uint.MaxValue;
        nint res = NativeMethods.SendMessageTimeoutW(
            hwnd,
            NativeMethods.EM_GETSEL,
            ref rawStart,
            ref rawEnd,
            NativeMethods.SMTO_ABORTIFHUNG,
            100,
            out _);

        return res != 0 && TryNormalizeWin32EditSelectionBounds(rawStart, rawEnd, out start, out end);
    }

    public static bool TryNormalizeWin32EditSelectionBounds(uint rawStart, uint rawEnd, out int start, out int end)
    {
        if (rawStart == uint.MaxValue || rawEnd == uint.MaxValue ||
            rawStart > int.MaxValue || rawEnd > int.MaxValue ||
            rawEnd < rawStart)
        {
            start = 0;
            end = 0;
            return false;
        }

        start = (int)rawStart;
        end = (int)rawEnd;
        return true;
    }

    private static string NormalizeExtractedText(string raw)
    {
        if (string.IsNullOrEmpty(raw))
        {
            return string.Empty;
        }

        var normalized = raw.Replace("\r\n", "\n", StringComparison.Ordinal);
        // WHY: Classic RichEdit appends a trailing '\r' paragraph sentinel at the end of DocumentRange.
        if (normalized.EndsWith('\r'))
        {
            normalized = normalized[..^1];
        }

        return normalized.Replace('\r', '\n');
    }

    private static string? NormalizeNullable(string? raw) =>
        raw is null ? null : NormalizeExtractedText(raw);

    private static bool IsPotentialWebHostClass(string cls) =>
        cls.Contains("Chrome_WidgetWin", StringComparison.OrdinalIgnoreCase) ||
        cls.Contains("Chrome_RenderWidgetHostHWND", StringComparison.OrdinalIgnoreCase) ||
        cls.Contains("MozillaWindowClass", StringComparison.OrdinalIgnoreCase) ||
        cls.Contains("WebView", StringComparison.OrdinalIgnoreCase) ||
        cls.Contains("CefBrowserWindow", StringComparison.OrdinalIgnoreCase);

    // WHY: Even in documents truncated past MaxReadCharacters, selections within 0..MaxReadCharacters still resolve exact SelectionStart
    // without reading unbounded document prefixes, distinguishing identical text at two different offsets.
    public static int? TryComputeTextPatternSelectionStart(string? rawPrefix) =>
        rawPrefix is not null && rawPrefix.Length <= InputField.MaxReadCharacters
            ? NormalizeExtractedText(rawPrefix).Length
            : null;

    // WHY: EM_GETSEL reports offsets against the raw CRLF buffer and can exceed MaxReadCharacters in long documents;
    // compute selection on the raw text before normalizing line breaks and preserve truncation flags so selections past the cap are refused.
    public readonly record struct Win32EditSelection(
        string? SelectedText,
        int? SelectionStart,
        int? SelectionLength,
        bool HasSelectionInfo,
        bool IsSelectionTruncated);

    public static Win32EditSelection ComputeWin32EditSelection(
        string rawText,
        bool isValueTruncated,
        int emStart,
        int emEnd)
    {
        if (emStart < 0 || emEnd < emStart)
        {
            return new Win32EditSelection(null, null, null, HasSelectionInfo: false, IsSelectionTruncated: false);
        }

        if (emStart > rawText.Length || emEnd > rawText.Length || (emEnd - emStart) > InputField.MaxReadCharacters)
        {
            return new Win32EditSelection(null, null, null, HasSelectionInfo: false, IsSelectionTruncated: true);
        }

        var rawPrefix = rawText[..emStart];
        var rawSelected = emEnd > emStart ? rawText.Substring(emStart, emEnd - emStart) : string.Empty;
        var normSelected = NormalizeExtractedText(rawSelected);
        var normStart = NormalizeExtractedText(rawPrefix).Length;
        return new Win32EditSelection(
            SelectedText: normSelected,
            SelectionStart: normStart,
            SelectionLength: normSelected.Length,
            HasSelectionInfo: true,
            IsSelectionTruncated: false);
    }

    // WHY: Keep initial probe and fast refresh selection offset resolution identical for classic Edit controls exposing both ValuePattern and truncated TextPattern.
    internal static void ResolveClassicEditSelection(
        nint focusHwnd,
        bool isPlainEdit,
        string? rawValueFromPattern,
        string fallbackNormalizedValue,
        bool isValueTruncated,
        int emStart,
        int emEnd,
        ref bool hasSelectionInfo,
        ref bool isSelectionTruncated,
        ref int? selectionStart,
        ref int? selectionLength,
        ref string? selectedText)
    {
        string? rawForSelection = rawValueFromPattern;
        bool rawTruncated = rawValueFromPattern is null && isValueTruncated;
        if (rawForSelection is null && isPlainEdit && !isValueTruncated && focusHwnd != 0 &&
            TryReadWin32EditText(focusHwnd, out var editRaw, out bool editTruncated) &&
            editRaw is not null)
        {
            rawForSelection = editRaw;
            rawTruncated = editTruncated;
        }

        if (rawForSelection is null && hasSelectionInfo)
        {
            return;
        }

        var sel = ComputeWin32EditSelection(rawForSelection ?? fallbackNormalizedValue, rawTruncated, emStart, emEnd);
        if (!hasSelectionInfo)
        {
            hasSelectionInfo = sel.HasSelectionInfo;
            isSelectionTruncated = sel.IsSelectionTruncated;
            selectionStart = sel.SelectionStart;
            selectionLength = sel.SelectionLength;
            selectedText = sel.SelectedText;
        }
        else if (sel.HasSelectionInfo && string.Equals(sel.SelectedText, selectedText, StringComparison.Ordinal))
        {
            selectionStart = sel.SelectionStart;
        }
    }

    // WHY: Map LF-normalized offsets back to raw CRLF coordinates before sending EM_SETSEL so multiline restore lands on the exact span.
    public static (int RawStart, int RawEnd) MapNormalizedRangeToRaw(string rawText, int normalizedStart, int normalizedLength)
    {
        if (string.IsNullOrEmpty(rawText) || normalizedStart < 0 || normalizedLength < 0)
        {
            return (Math.Max(0, normalizedStart), Math.Max(0, normalizedStart + normalizedLength));
        }

        int targetStart = normalizedStart;
        int targetEnd = normalizedStart + normalizedLength;
        int normIndex = 0;
        int rawIndex = 0;
        int rawStart = rawText.Length;
        int rawEnd = rawText.Length;
        bool foundStart = false;
        bool foundEnd = false;

        while (rawIndex < rawText.Length)
        {
            if (!foundStart && normIndex >= targetStart)
            {
                rawStart = rawIndex;
                foundStart = true;
            }

            if (!foundEnd && normIndex >= targetEnd)
            {
                rawEnd = rawIndex;
                foundEnd = true;
                break;
            }

            if (rawText[rawIndex] == '\r' && rawIndex + 1 < rawText.Length && rawText[rawIndex + 1] == '\n')
            {
                rawIndex += 2;
            }
            else
            {
                rawIndex++;
            }

            normIndex++;
        }

        if (!foundStart)
        {
            rawStart = rawText.Length;
        }

        if (!foundEnd)
        {
            rawEnd = rawText.Length;
        }

        return (rawStart, Math.Max(rawStart, rawEnd));
    }

    // WHY: Refuse native EM_SETSEL writeback when raw CRLF text cannot be read or is truncated so normalized LF offsets never shift the selection.
    public static bool TryMapNormalizedRangeToRaw(
        string? rawText,
        bool isTruncated,
        int normalizedStart,
        int normalizedLength,
        out int rawStart,
        out int rawEnd)
    {
        rawStart = 0;
        rawEnd = 0;
        if (rawText is null || isTruncated || normalizedStart < 0 || normalizedLength < 0)
        {
            return false;
        }

        var normalizedLen = NormalizeExtractedText(rawText).Length;
        if (normalizedStart + normalizedLength > normalizedLen)
        {
            return false;
        }

        (rawStart, rawEnd) = MapNormalizedRangeToRaw(rawText, normalizedStart, normalizedLength);
        return true;
    }

    private static bool TryReadWin32EditText(nint hwnd, out string? rawText, out bool isTruncated, int maxChars = InputField.MaxReadCharacters)
    {
        rawText = null;
        isTruncated = false;
        if (hwnd == 0)
        {
            return false;
        }

        if (NativeMethods.SendMessageTimeoutW(
                hwnd,
                NativeMethods.WM_GETTEXTLENGTH,
                0,
                0,
                NativeMethods.SMTO_ABORTIFHUNG,
                80,
                out nuint lenRaw) == 0)
        {
            return false;
        }

        if (lenRaw == 0)
        {
            rawText = string.Empty;
            return true;
        }

        isTruncated = lenRaw > (nuint)maxChars;
        int readCap = (int)Math.Min(lenRaw, (nuint)maxChars);
        var sb = new StringBuilder(readCap + 1);
        if (NativeMethods.SendMessageTimeoutW(
                hwnd,
                NativeMethods.WM_GETTEXT,
                (nuint)(readCap + 1),
                sb,
                NativeMethods.SMTO_ABORTIFHUNG,
                80,
                out nuint copied) == 0)
        {
            return false;
        }

        rawText = sb.ToString(0, (int)Math.Min((nuint)sb.Length, copied));
        return true;
    }

    private static bool IsWebEngineWindow(nint fgHwnd)
    {
        string cls = NativeMethods.GetWindowClassName(fgHwnd);
        if (IsPotentialWebHostClass(cls))
        {
            return true;
        }

        bool foundWebChild = false;
        NativeMethods.EnumChildWindows(fgHwnd, (child, _) =>
        {
            string childClass = NativeMethods.GetWindowClassName(child);
            if (childClass.Contains("Chrome_RenderWidgetHostHWND", StringComparison.OrdinalIgnoreCase) ||
                childClass.Contains("Chrome_WidgetWin", StringComparison.OrdinalIgnoreCase))
            {
                foundWebChild = true;
                return false;
            }

            return true;
        }, 0);
        return foundWebChild;
    }

    private static long GetTreeWaitBudgetMs(uint pid)
    {
        var now = Environment.TickCount64;
        if (WarmupTimestampsMs.TryGetValue(pid, out var since) && now - since > 3000)
        {
            return 700;
        }

        return 2500;
    }

    private static void WarmupWebEngineAccessibility(nint fgHwnd, uint pid)
    {
        WarmupTimestampsMs.TryAdd(pid, Environment.TickCount64);
        WakeHwndAccessibility(fgHwnd);

        NativeMethods.EnumChildWindows(fgHwnd, (child, _) =>
        {
            string cls = NativeMethods.GetWindowClassName(child);
            if (cls.Contains("Chrome_RenderWidgetHostHWND", StringComparison.OrdinalIgnoreCase) ||
                cls.Contains("Chrome_WidgetWin", StringComparison.OrdinalIgnoreCase))
            {
                WakeHwndAccessibility(child);
            }

            return true;
        }, 0);
    }

    private static void WakeHwndAccessibility(nint hwnd)
    {
        if (hwnd == 0)
        {
            return;
        }

        try
        {
            Guid iid = IidIAccessible;
            _ = NativeMethods.AccessibleObjectFromWindow(hwnd, NativeMethods.OBJID_CLIENT, ref iid, out _);
            _ = NativeMethods.SendMessageTimeoutW(hwnd, NativeMethods.WM_GETOBJECT, 0, unchecked((nint)NativeMethods.OBJID_CLIENT), NativeMethods.SMTO_ABORTIFHUNG, 80, out _);
            _ = NativeMethods.SendMessageTimeoutW(hwnd, NativeMethods.WM_GETOBJECT, 0, NativeMethods.UiaRootObjectId, NativeMethods.SMTO_ABORTIFHUNG, 80, out _);
        }
        catch
        {
        }
    }

    private static string ResolveFriendlyAppName(nint fgHwnd, uint pid)
    {
        if (pid != 0 && FriendlyAppNameCache.TryGetValue(pid, out var cached))
        {
            return cached;
        }

        var resolved = string.Empty;
        try
        {
            using var process = Process.GetProcessById((int)pid);
            string? desc = process.MainModule?.FileVersionInfo.FileDescription;
            if (!string.IsNullOrWhiteSpace(desc))
            {
                resolved = desc.Trim();
            }
            else if (!string.IsNullOrWhiteSpace(process.ProcessName))
            {
                resolved = process.ProcessName;
            }
        }
        catch
        {
        }

        if (resolved.Length > 0 && pid != 0)
        {
            if (FriendlyAppNameCache.Count > 256)
            {
                FriendlyAppNameCache.Clear();
            }

            FriendlyAppNameCache[pid] = resolved;
            return resolved;
        }

        var title = new StringBuilder(128);
        int len = NativeMethods.GetWindowTextW(fgHwnd, title, title.Capacity);
        return len > 0 ? title.ToString(0, len) : string.Empty;
    }

    private sealed class Win32InputFieldHandle : IInputFieldHandle
    {
        private readonly AutomationElement? _element;

        public Win32InputFieldHandle(
            AutomationElement? element,
            nint windowHwnd,
            nint focusHwnd,
            uint processId,
            int[]? runtimeId,
            string appName,
            InputFieldFacts facts)
        {
            _element = element;
            WindowHwnd = windowHwnd;
            FocusHwnd = focusHwnd;
            ProcessId = processId;
            RuntimeId = runtimeId;
            AppName = appName;
            Facts = facts;
        }

        public uint ProcessId { get; }
        public nint WindowHwnd { get; }
        public nint FocusHwnd { get; }
        public int[]? RuntimeId { get; }
        public string AppName { get; }
        public InputFieldFacts Facts { get; }

        public bool IsSameElement(IInputFieldHandle? other)
        {
            if (other is null || ProcessId != other.ProcessId)
            {
                return false;
            }

            if (RuntimeId is { Length: > 0 } a && other.RuntimeId is { Length: > 0 } b)
            {
                return a.SequenceEqual(b);
            }

            return FocusHwnd != 0 && FocusHwnd == other.FocusHwnd;
        }

        public bool MatchesRecord(ReplacementRecord record)
        {
            if (ProcessId != record.ProcessId)
            {
                return false;
            }

            if (RuntimeId is { Length: > 0 } a && record.RuntimeId is { Length: > 0 } b)
            {
                return a.SequenceEqual(b);
            }

            return FocusHwnd != 0 && FocusHwnd == record.Hwnd;
        }

        public bool IsFrontmost()
        {
            nint fg = NativeMethods.GetForegroundWindow();
            if (fg == 0)
            {
                return false;
            }

            if (fg == WindowHwnd)
            {
                return true;
            }

            _ = NativeMethods.GetWindowThreadProcessId(fg, out uint fgPid);
            return fgPid == ProcessId;
        }

        // WHY: In Windows Terminal split panes or multi-field windows, foreground HWND stays the same when focus moves;
        // verify the live UIA RuntimeId / focus HWND before sending any destructive keystrokes.
        public Task<bool> VerifyStillFocusedAsync(CancellationToken ct = default)
        {
            return Task.Run(() =>
            {
                if (ct.IsCancellationRequested || !IsFrontmost())
                {
                    return false;
                }

                nint fg = NativeMethods.GetForegroundWindow();
                if (fg == 0 || (WindowHwnd != 0 && fg != WindowHwnd))
                {
                    return false;
                }

                _ = NativeMethods.GetWindowThreadProcessId(fg, out uint fgPid);
                if (fgPid != ProcessId)
                {
                    return false;
                }

                try
                {
                    var focused = AutomationElement.FocusedElement;
                    if (focused is not null)
                    {
                        int[]? liveRuntimeId = null;
                        try { liveRuntimeId = focused.GetRuntimeId(); } catch { }
                        if (RuntimeId is { Length: > 0 } && liveRuntimeId is { Length: > 0 })
                        {
                            return RuntimeId.SequenceEqual(liveRuntimeId);
                        }

                        var liveHwnd = (nint)focused.Current.NativeWindowHandle;
                        if (FocusHwnd != 0 && liveHwnd != 0)
                        {
                            return FocusHwnd == liveHwnd;
                        }
                    }
                }
                catch
                {
                }

                uint fgThread = NativeMethods.GetWindowThreadProcessId(fg, out _);
                if (fgThread != 0 && FocusHwnd != 0)
                {
                    var gi = new NativeMethods.GUITHREADINFO
                    {
                        cbSize = Marshal.SizeOf<NativeMethods.GUITHREADINFO>(),
                    };
                    if (NativeMethods.GetGUIThreadInfo(fgThread, ref gi) && gi.hwndFocus != 0)
                    {
                        return gi.hwndFocus == FocusHwnd;
                    }
                }

                return false;
            }, CancellationToken.None);
        }

        public Task<InputField?> RefreshCurrentAsync(CancellationToken ct = default)
        {
            return Task.Run(() =>
            {
                if (ct.IsCancellationRequested)
                {
                    return null;
                }

                nint fg = NativeMethods.GetForegroundWindow();
                if (fg == 0)
                {
                    return null;
                }

                uint fgThread = NativeMethods.GetWindowThreadProcessId(fg, out uint fgPid);
                if (fgPid != ProcessId)
                {
                    return null;
                }

                // WHY: Plain Win32 Edit (never RichEdit, which can embed attachments and supports TextPattern at arbitrary offsets)
                // avoids cross-process UIA COM RPCs via synchronous WM_GETTEXT/EM_GETSEL when the document fits within MaxReadCharacters.
                // Documents above MaxReadCharacters fall through to UIA ValuePattern so valid selections past 16,384 chars remain readable.
                if (Facts.IsPlainWin32Edit && !Facts.HasAttachments && FocusHwnd != 0 && fgThread != 0)
                {
                    var gi = new NativeMethods.GUITHREADINFO { cbSize = Marshal.SizeOf<NativeMethods.GUITHREADINFO>() };
                    if (NativeMethods.GetGUIThreadInfo(fgThread, ref gi) &&
                        gi.hwndFocus == FocusHwnd &&
                        !IsWin32PasswordEdit(FocusHwnd, Facts.FocusClassName) &&
                        TryReadWin32EditText(FocusHwnd, out var rawEditText, out bool editTruncated) &&
                        rawEditText is not null &&
                        !editTruncated)
                    {
                        var editValue = NormalizeExtractedText(rawEditText);
                        bool gotSel = TryGetWin32EditSelection(FocusHwnd, out int emStart, out int emEnd);
                        var sel = gotSel
                            ? ComputeWin32EditSelection(rawEditText, isValueTruncated: false, emStart, emEnd)
                            : new Win32EditSelection(null, null, null, HasSelectionInfo: false, IsSelectionTruncated: false);

                        var updatedFacts = Facts with
                        {
                            Value = editValue,
                            SelectedText = sel.SelectedText,
                            SelectionStart = sel.SelectionStart,
                            SelectionLength = sel.SelectionLength,
                            HasSelectionInfo = sel.HasSelectionInfo,
                            IsSelectionTruncated = sel.IsSelectionTruncated,
                            IsValueTruncated = false,
                        };
                        return new InputField(new Win32InputFieldHandle(_element, fg, FocusHwnd, ProcessId, RuntimeId, AppName, updatedFacts));
                    }
                }

                // WHY: Avoid re-running disk PE reads, UIPI token checks, and 8-level xterm ancestor walks on every poll.
                if (_element is not null && !Facts.IsTerminal)
                {
                    var fast = TryRefreshElementFast(fg);
                    if (fast is not null)
                    {
                        return fast;
                    }
                }

                var now = ProbeFocusedNow(fg, fgPid);
                if (now is null || now.Facts.IsSecure || !IsSameElement(now.Handle))
                {
                    return null;
                }

                return now;
            }, CancellationToken.None);
        }

        public Task<string?> ReadCurrentValueAsync(CancellationToken ct = default)
        {
            return Task.Run(() =>
            {
                if (ct.IsCancellationRequested || !IsFrontmost())
                {
                    return null;
                }

                if (Facts.IsPlainWin32Edit && FocusHwnd != 0 &&
                    TryReadWin32EditText(FocusHwnd, out var rawEditText, out bool editTruncated) &&
                    rawEditText is not null &&
                    !editTruncated)
                {
                    return NormalizeExtractedText(rawEditText);
                }

                if (_element is not null && !Facts.IsTerminal)
                {
                    try
                    {
                        if (_element.TryGetCurrentPattern(TextPattern.Pattern, out object? tpObj) && tpObj is TextPattern tp)
                        {
                            var docRange = tp.DocumentRange;
                            if (docRange is not null)
                            {
                                string rawDoc = docRange.GetText(InputField.MaxReadCharacters + 1);
                                if (rawDoc.Length > InputField.MaxReadCharacters)
                                {
                                    rawDoc = rawDoc[..InputField.MaxReadCharacters];
                                }

                                return NormalizeExtractedText(rawDoc);
                            }
                        }

                        if (_element.TryGetCurrentPattern(ValuePattern.Pattern, out object? vpObj) && vpObj is ValuePattern vp)
                        {
                            return NormalizeNullable(vp.Current.Value);
                        }
                    }
                    catch
                    {
                    }
                }

                return null;
            }, CancellationToken.None);
        }

        public Task<string?> ReadCaretWindowAsync(int lookbackChars, CancellationToken ct = default)
        {
            return Task.Run(() =>
            {
                if (ct.IsCancellationRequested || !IsFrontmost() || _element is null || Facts.IsTerminal)
                {
                    return null;
                }

                try
                {
                    if (_element.TryGetCurrentPattern(TextPattern.Pattern, out object? tpObj) && tpObj is TextPattern tp)
                    {
                        var selRanges = tp.GetSelection();
                        if (selRanges is { Length: > 0 })
                        {
                            // WHY: Anchor the window at the selection end before expanding backward so merely collapsing the selection
                            // without pasting cannot change window length and fake landing on adjacent text.
                            var window = selRanges[0].Clone();
                            window.MoveEndpointByRange(TextPatternRangeEndpoint.Start, window, TextPatternRangeEndpoint.End);
                            var back = Math.Max(64, lookbackChars);
                            _ = window.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -back);
                            _ = window.MoveEndpointByUnit(TextPatternRangeEndpoint.End, TextUnit.Character, 32);
                            return NormalizeExtractedText(window.GetText(back + 64));
                        }
                    }
                }
                catch
                {
                }

                return null;
            }, CancellationToken.None);
        }

        private InputField? TryRefreshElementFast(nint fgHwnd)
        {
            try
            {
                var focused = AutomationElement.FocusedElement;
                if (focused is null)
                {
                    return null;
                }

                var liveRuntimeId = focused.GetRuntimeId();
                var same = RuntimeId is { Length: > 0 } && liveRuntimeId is { Length: > 0 }
                    ? RuntimeId.SequenceEqual(liveRuntimeId)
                    : (FocusHwnd != 0 && (nint)focused.Current.NativeWindowHandle == FocusHwnd);
                if (!same || focused.Current.IsPassword)
                {
                    return null;
                }

                string? valueFromText = null;
                string? valueFromPattern = null;
                string? selectedText = null;
                int? selectionStart = null;
                int? selectionLength = null;
                bool hasSelectionInfo = false;
                bool isSelectionTruncated = false;
                bool isValueTruncated = false;

                if (focused.TryGetCurrentPattern(ValuePattern.Pattern, out object? vpObj) && vpObj is ValuePattern vp)
                {
                    valueFromPattern = vp.Current.Value;
                }

                if (focused.TryGetCurrentPattern(TextPattern.Pattern, out object? tpObj) && tpObj is TextPattern tp)
                {
                    var docRange = tp.DocumentRange;
                    if (docRange is not null)
                    {
                        string rawDoc = docRange.GetText(InputField.MaxReadCharacters + 1);
                        if (rawDoc.Length > InputField.MaxReadCharacters)
                        {
                            isValueTruncated = true;
                            rawDoc = rawDoc[..InputField.MaxReadCharacters];
                        }

                        valueFromText = NormalizeExtractedText(rawDoc);

                        TextPatternRange[]? selRanges = tp.GetSelection();
                        if (selRanges is { Length: > 0 })
                        {
                            var firstSel = selRanges[0];
                            string rawSel = firstSel.GetText(InputField.MaxReadCharacters + 1);
                            if (rawSel.Length > InputField.MaxReadCharacters)
                            {
                                isSelectionTruncated = true;
                            }
                            else
                            {
                                selectedText = NormalizeExtractedText(rawSel);
                                selectionLength = selectedText.Length;
                                hasSelectionInfo = true;
                                try
                                {
                                    var prefix = docRange.Clone();
                                    prefix.MoveEndpointByRange(TextPatternRangeEndpoint.End, firstSel, TextPatternRangeEndpoint.Start);
                                    selectionStart = TryComputeTextPatternSelectionStart(prefix.GetText(InputField.MaxReadCharacters + 1));
                                }
                                catch
                                {
                                }
                            }
                        }
                    }
                }

                string? value = valueFromText ?? NormalizeNullable(valueFromPattern);
                if (Facts.IsClassicWin32Edit && FocusHwnd != 0 && value is not null &&
                    (!hasSelectionInfo || (selectionStart is null && !isSelectionTruncated)) &&
                    TryGetWin32EditSelection(FocusHwnd, out int emStart, out int emEnd))
                {
                    ResolveClassicEditSelection(
                        FocusHwnd,
                        Facts.IsPlainWin32Edit,
                        valueFromPattern,
                        value,
                        isValueTruncated,
                        emStart,
                        emEnd,
                        ref hasSelectionInfo,
                        ref isSelectionTruncated,
                        ref selectionStart,
                        ref selectionLength,
                        ref selectedText);
                }

                // WHY: RichEdit and web/Electron editors can receive pasted images/chips during translation; only plain Win32 Edit cannot hold attachments.
                bool hasAttachments = false;
                WritingDraft? draft = null;
                if (!Facts.IsPlainWin32Edit)
                {
                    (hasAttachments, draft) = CollectRichContents(focused, value);
                }

                var updatedFacts = Facts with
                {
                    Value = value,
                    SelectedText = selectedText,
                    SelectionStart = selectionStart,
                    SelectionLength = selectionLength,
                    HasSelectionInfo = hasSelectionInfo,
                    IsSelectionTruncated = isSelectionTruncated,
                    IsValueTruncated = isValueTruncated,
                    HasAttachments = hasAttachments,
                    Draft = draft,
                };
                return new InputField(new Win32InputFieldHandle(focused, fgHwnd, FocusHwnd, ProcessId, liveRuntimeId ?? RuntimeId, AppName, updatedFacts));
            }
            catch
            {
                return null;
            }
        }

        public Task<PixelRect?> GetAnchorRectAsync(CancellationToken ct = default)
        {
            return Task.Run<PixelRect?>(() =>
            {
                if (ct.IsCancellationRequested)
                {
                    return null;
                }

                // WHY: In terminals and tall editors, anchoring near the caret keeps the toast right beside what the user wrote.
                if (Facts.IsTerminal)
                {
                    var caretRect = ReadCaretRectSync();
                    if (caretRect is { IsEmpty: false })
                    {
                        return caretRect;
                    }
                }

                if (_element is not null)
                {
                    try
                    {
                        var rect = _element.Current.BoundingRectangle;
                        if (ToPixelRect(rect) is { IsEmpty: false } px)
                        {
                            if (px.Height > 360)
                            {
                                var caret = ReadCaretRectSync();
                                if (caret is { IsEmpty: false })
                                {
                                    return caret;
                                }
                            }

                            return px;
                        }
                    }
                    catch
                    {
                    }
                }

                if (WindowHwnd != 0 && NativeMethods.GetWindowRect(WindowHwnd, out var winRc) && winRc.Width > 0 && winRc.Height > 0)
                {
                    return new PixelRect(winRc.Left, winRc.Top, winRc.Width, winRc.Height);
                }

                return null;
            }, CancellationToken.None);
        }

        public Task<PixelRect?> GetCaretRectAsync(CancellationToken ct = default)
        {
            return Task.Run<PixelRect?>(() => ct.IsCancellationRequested ? null : ReadCaretRectSync(), CancellationToken.None);
        }

        public Task<bool> TrySelectRangeAsync(int start, int length, CancellationToken ct = default)
        {
            return Task.Run(() =>
            {
                if (ct.IsCancellationRequested || start < 0 || length < 0)
                {
                    return false;
                }

                if (Facts.IsClassicWin32Edit && FocusHwnd != 0)
                {
                    // WHY: Stop native EM_SETSEL writeback if the raw CRLF buffer cannot be read so normalized LF offsets never select the wrong character.
                    if (!TryReadWin32EditText(FocusHwnd, out var rawEditText, out bool isTruncated, maxChars: 262_144) ||
                        !TryMapNormalizedRangeToRaw(rawEditText, isTruncated, start, length, out int rawStart, out int rawEnd))
                    {
                        return false;
                    }

                    nint res = NativeMethods.SendMessageTimeoutW(
                        FocusHwnd,
                        NativeMethods.EM_SETSEL,
                        (nuint)rawStart,
                        (nint)rawEnd,
                        NativeMethods.SMTO_ABORTIFHUNG,
                        100,
                        out _);
                    return res != 0;
                }

                if (_element is not null &&
                    _element.TryGetCurrentPattern(TextPattern.Pattern, out object? tpObj) &&
                    tpObj is TextPattern tp)
                {
                    try
                    {
                        var range = tp.DocumentRange.Clone();
                        range.MoveEndpointByRange(TextPatternRangeEndpoint.End, range, TextPatternRangeEndpoint.Start);
                        if (start > 0)
                        {
                            _ = range.Move(TextUnit.Character, start);
                        }

                        if (length > 0)
                        {
                            _ = range.MoveEndpointByUnit(TextPatternRangeEndpoint.End, TextUnit.Character, length);
                        }

                        range.Select();
                        return true;
                    }
                    catch
                    {
                    }
                }

                return false;
            }, CancellationToken.None);
        }

        public Task<bool> TrySelectAllViaPatternAsync(CancellationToken ct = default)
        {
            return Task.Run(() =>
            {
                if (ct.IsCancellationRequested)
                {
                    return false;
                }

                if (Facts.IsClassicWin32Edit && FocusHwnd != 0)
                {
                    return NativeMethods.SendMessageTimeoutW(
                        FocusHwnd,
                        NativeMethods.EM_SETSEL,
                        0,
                        new nint(-1),
                        NativeMethods.SMTO_ABORTIFHUNG,
                        100,
                        out _) != 0;
                }

                if (_element is not null &&
                    _element.TryGetCurrentPattern(TextPattern.Pattern, out object? tpObj) &&
                    tpObj is TextPattern tp)
                {
                    try
                    {
                        tp.DocumentRange.Select();
                        return true;
                    }
                    catch
                    {
                    }
                }

                return false;
            }, CancellationToken.None);
        }

        public async Task<InputField?> TrySelectRunAsync(string run, int pieceIndex, CancellationToken ct = default)
        {
            var selected = await Task.Run(() =>
            {
                if (ct.IsCancellationRequested || _element is null)
                {
                    return false;
                }

                if (!_element.TryGetCurrentPattern(TextPattern.Pattern, out object? tpObj) || tpObj is not TextPattern tp)
                {
                    return false;
                }

                var pieces = new List<(WritingDraftPiece Piece, AutomationElement Element)>();
                if (!CollectRichPieces(_element, pieces) ||
                    pieceIndex < 0 ||
                    pieceIndex >= pieces.Count ||
                    pieces[pieceIndex].Piece != WritingDraftPiece.Text(run))
                {
                    return false;
                }

                try
                {
                    var range = tp.RangeFromChild(pieces[pieceIndex].Element);
                    if (range is null)
                    {
                        return false;
                    }

                    range.Select();
                    return true;
                }
                catch
                {
                    return false;
                }
            }, CancellationToken.None).ConfigureAwait(false);

            if (!selected)
            {
                return null;
            }

            for (int attempt = 0; attempt < 8; attempt++)
            {
                await Task.Delay(25, CancellationToken.None).ConfigureAwait(false);
                var now = await RefreshCurrentAsync(ct).ConfigureAwait(false);
                if (now is not null && string.Equals(now.Facts.SelectedText, run, StringComparison.Ordinal))
                {
                    return now;
                }
            }

            if (Facts.SelectionStart is { } caret)
            {
                await TrySelectRangeAsync(caret, Facts.SelectionLength ?? 0, CancellationToken.None).ConfigureAwait(false);
            }

            return null;
        }

        // WHY: Windows Terminal and Conhost expose the exact live viewport via UIA TextPattern.GetVisibleRanges()
        // in ~2 ms with zero screen flash and zero clipboard interaction.
        public Task<(string ScreenText, int? Columns)?> TryReadTerminalScreenDirectAsync(CancellationToken ct = default)
        {
            return Task.Run<(string ScreenText, int? Columns)?>(() =>
            {
                if (ct.IsCancellationRequested || _element is null)
                {
                    return null;
                }

                if (Facts.TerminalKind is TerminalKind.WindowsTerminal or TerminalKind.Conhost)
                {
                    var tp = FindTextPattern(_element);
                    if (tp is not null)
                    {
                        try
                        {
                            TextPatternRange[]? visible = tp.GetVisibleRanges();
                            if (visible is { Length: > 0 })
                            {
                                var sb = new StringBuilder();
                                foreach (var range in visible)
                                {
                                    var text = range.GetText(-1);
                                    if (!string.IsNullOrEmpty(text))
                                    {
                                        if (sb.Length > 0) sb.Append('\n');
                                        sb.Append(text);
                                    }
                                }

                                if (sb.Length > 0)
                                {
                                    return (sb.ToString(), null);
                                }
                            }
                        }
                        catch
                        {
                        }
                    }
                }
                else if (Facts.TerminalKind == TerminalKind.Xterm)
                {
                    var xtermText = TryReadXtermAccessibilityRows(_element);
                    if (!string.IsNullOrWhiteSpace(xtermText))
                    {
                        return (xtermText, null);
                    }
                }

                return null;
            }, CancellationToken.None);
        }

        private PixelRect? ReadCaretRectSync()
        {
            if (_element is not null)
            {
                var tp = FindTextPattern(_element);
                if (tp is not null)
                {
                    try
                    {
                        var sel = tp.GetSelection();
                        if (sel is { Length: > 0 })
                        {
                            var range = sel[0].Clone();
                            Rect[] rects = range.GetBoundingRectangles();
                            if (rects.Length == 0)
                            {
                                // WHY: Windows Terminal returns an empty array for a degenerate caret range until expanded to one character.
                                range.ExpandToEnclosingUnit(TextUnit.Character);
                                rects = range.GetBoundingRectangles();
                            }

                            if (rects.Length == 0)
                            {
                                var prev = sel[0].Clone();
                                if (prev.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -1) != 0)
                                {
                                    rects = prev.GetBoundingRectangles();
                                    if (rects is { Length: > 0 } && ToPixelRect(rects[^1]) is { IsEmpty: false } lastPx)
                                    {
                                        return new PixelRect(lastPx.Right, lastPx.Y, 2, lastPx.Height);
                                    }
                                }
                            }

                            if (rects is { Length: > 0 } && ToPixelRect(rects[0]) is { IsEmpty: false } px)
                            {
                                return px;
                            }
                        }
                    }
                    catch
                    {
                    }
                }
            }

            if (WindowHwnd != 0)
            {
                uint tid = NativeMethods.GetWindowThreadProcessId(WindowHwnd, out _);
                var gui = new NativeMethods.GUITHREADINFO { cbSize = Marshal.SizeOf<NativeMethods.GUITHREADINFO>() };
                if (tid != 0 && NativeMethods.GetGUIThreadInfo(tid, ref gui) && gui.hwndCaret != 0 && gui.rcCaret.Height > 0)
                {
                    var pt = new NativeMethods.POINT { X = gui.rcCaret.Left, Y = gui.rcCaret.Top };
                    if (NativeMethods.ClientToScreen(gui.hwndCaret, ref pt))
                    {
                        return new PixelRect(pt.X, pt.Y, Math.Max(2, gui.rcCaret.Width), gui.rcCaret.Height);
                    }
                }
            }

            return null;
        }

        private static TextPattern? FindTextPattern(AutomationElement start)
        {
            var walker = TreeWalker.ControlViewWalker;
            var cursor = start;
            int pid = 0;
            try { pid = start.Current.ProcessId; } catch { }

            for (int depth = 0; depth < 6 && cursor is not null; depth++)
            {
                if (cursor == AutomationElement.RootElement)
                {
                    break;
                }

                try
                {
                    if (pid != 0 && cursor.Current.ProcessId != 0 && cursor.Current.ProcessId != pid)
                    {
                        break;
                    }

                    if (cursor.TryGetCurrentPattern(TextPattern.Pattern, out object? obj) && obj is TextPattern tp)
                    {
                        return tp;
                    }

                    cursor = walker.GetParent(cursor);
                }
                catch
                {
                    break;
                }
            }

            return null;
        }

        private static string? TryReadXtermAccessibilityRows(AutomationElement start)
        {
            try
            {
                var walker = TreeWalker.ControlViewWalker;
                var cursor = start;
                AutomationElement? xtermRoot = null;
                for (int depth = 0; depth < 8 && cursor is not null; depth++)
                {
                    var cls = cursor.Current.ClassName ?? string.Empty;
                    if (cls.Contains("xterm", StringComparison.OrdinalIgnoreCase) &&
                        !cls.Contains("helper-textarea", StringComparison.OrdinalIgnoreCase))
                    {
                        xtermRoot = cursor;
                        if (cls.Equals("xterm", StringComparison.OrdinalIgnoreCase) ||
                            cls.Contains("xterm ", StringComparison.OrdinalIgnoreCase))
                        {
                            break;
                        }
                    }

                    cursor = walker.GetParent(cursor);
                }

                if (xtermRoot is null)
                {
                    return null;
                }

                var listCondition = new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem);
                var items = xtermRoot.FindAll(TreeScope.Descendants, listCondition);
                if (items is null || items.Count == 0)
                {
                    return null;
                }

                var sb = new StringBuilder();
                int limit = Math.Min(items.Count, 120);
                for (int i = 0; i < limit; i++)
                {
                    if (i > 0) sb.Append('\n');
                    sb.Append(items[i].Current.Name ?? string.Empty);
                }

                return sb.ToString();
            }
            catch
            {
                return null;
            }
        }

        private static PixelRect? ToPixelRect(Rect rect)
        {
            if (rect.IsEmpty ||
                !double.IsFinite(rect.Left) ||
                !double.IsFinite(rect.Top) ||
                !double.IsFinite(rect.Width) ||
                !double.IsFinite(rect.Height) ||
                rect.Width <= 0 ||
                rect.Height <= 0)
            {
                return null;
            }

            return new PixelRect(
                (int)Math.Floor(rect.Left),
                (int)Math.Floor(rect.Top),
                Math.Max(1, (int)Math.Ceiling(rect.Width)),
                Math.Max(1, (int)Math.Ceiling(rect.Height)));
        }
    }
}
