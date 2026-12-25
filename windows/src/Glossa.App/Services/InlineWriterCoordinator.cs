using System.Diagnostics;
using System.Runtime.ExceptionServices;
using System.Text;
using System.Windows.Threading;
using Glossa.App.Views;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.Services;

public sealed record PasteTarget(string AppName, Func<string, Task<WriteResult>> PasteAsync);

public sealed class InlineWriterCoordinator : IDisposable
{
    private readonly Dispatcher _dispatcher;
    private readonly IInputFieldLocator _locator;
    private readonly FieldWriter _fieldWriter;
    private readonly DraftWriter _draftWriter;
    private readonly Func<EngineKind> _getWritingEngine;
    private readonly Action<EngineKind> _setWritingEngine;
    private readonly Func<IReadOnlyList<EngineKind>> _getReadyEngines;
    private readonly Func<EngineKind, Translator> _createWritingTranslator;
    private readonly Func<bool> _isPopoverActiveDraft;
    private readonly Func<bool> _handlePopoverF8;
    private readonly Action<PhysicalPoint, PasteTarget?> _openComposer;
    private readonly Action _hidePopover;
    private readonly Action _showPopoverAgain;
    private readonly Func<bool> _isPopoverFocused;
    private readonly Action<string, PhysicalPoint, EngineKind> _openPopoverForSetup;
    private readonly Action _openEngineSettings;
    private readonly Action<bool> _onActiveCaptureChanged;
    private readonly WritingToastWindow _toast;

    private CancellationTokenSource? _activeCts;
    private bool _isRunning;
    private int _generation;
    // WHY: Memory only, and only the single latest replacement. Glossa keeps no history of what the user wrote.
    private ReplacementRecord? _lastReplacement;
    private (WritingDraft Original, WritingDraft Written, InputField Field)? _lastDraft;
    private bool _disposed;

    public InlineWriterCoordinator(
        Dispatcher dispatcher,
        IInputFieldLocator locator,
        FieldWriter fieldWriter,
        DraftWriter draftWriter,
        IAppClipboard appClipboard,
        Func<EngineKind> getWritingEngine,
        Action<EngineKind> setWritingEngine,
        Func<IReadOnlyList<EngineKind>> getReadyEngines,
        Func<EngineKind, Translator> createWritingTranslator,
        Func<bool> isPopoverActiveDraft,
        Func<bool> handlePopoverF8,
        Action<PhysicalPoint, PasteTarget?> openComposer,
        Action hidePopover,
        Action showPopoverAgain,
        Func<bool> isPopoverFocused,
        Action<string, PhysicalPoint, EngineKind> openPopoverForSetup,
        Action openEngineSettings,
        Action<bool> onActiveCaptureChanged)
    {
        _dispatcher = dispatcher;
        _locator = locator;
        _fieldWriter = fieldWriter;
        _draftWriter = draftWriter;
        _getWritingEngine = getWritingEngine;
        _setWritingEngine = setWritingEngine;
        _getReadyEngines = getReadyEngines;
        _createWritingTranslator = createWritingTranslator;
        _isPopoverActiveDraft = isPopoverActiveDraft;
        _handlePopoverF8 = handlePopoverF8;
        _openComposer = openComposer;
        _hidePopover = hidePopover;
        _showPopoverAgain = showPopoverAgain;
        _isPopoverFocused = isPopoverFocused;
        _openPopoverForSetup = openPopoverForSetup;
        _openEngineSettings = openEngineSettings;
        _onActiveCaptureChanged = onActiveCaptureChanged;
        _toast = new WritingToastWindow(appClipboard);
    }

    public bool HasActiveReplacement => _activeCts is not null && !_draftWriter.IsWriting;

    public Task WaitForIdleAsync() => _fieldWriter.WaitForIdleAsync();

    public Task FlushForExitAsync() => _fieldWriter.FlushAndWaitForIdleAsync();

    public bool TryCancelActiveReplacement()
    {
        var cts = _activeCts;
        if (cts is null || _draftWriter.IsWriting)
        {
            return false;
        }

        try
        {
            cts.Cancel();
        }
        catch (ObjectDisposedException)
        {
        }

        return true;
    }

    public void CancelIfActive()
    {
        _ = TryCancelActiveReplacement();
    }

    public async Task ComposeAsync(PhysicalPoint cursor, PasteTarget? existingTarget)
    {
        if (_isRunning)
        {
            return;
        }

        if (_isPopoverActiveDraft())
        {
            _openComposer(cursor, existingTarget);
            return;
        }

        // WHY: Opening the composer takes keyboard focus, so inspect the target field first.
        var field = await _locator.GetFocusedAsync(waitingForProcessId: null, CancellationToken.None);
        if (field is null || !field.AcceptsPaste)
        {
            _openComposer(cursor, null);
            return;
        }

        var target = new PasteTarget(field.AppName, async text =>
        {
            var result = await _fieldWriter.PasteAsync(
                text,
                field,
                revealTarget: () => _dispatcher.Invoke(_hidePopover),
                isGlossaFocused: () => _dispatcher.Invoke(_isPopoverFocused));

            if (result is WriteResult.Refused or WriteResult.Failed)
            {
                await _dispatcher.InvokeAsync(_showPopoverAgain);
            }

            return result;
        });

        _openComposer(cursor, target);
    }

    public void Replace(PhysicalPoint cursor) => StartReplacement(cursor, again: false);

    private void RetranslateWithEngine(EngineKind engine, PhysicalPoint cursor)
    {
        _setWritingEngine(engine);
        StartReplacement(cursor, again: true);
    }

    private void StartReplacement(PhysicalPoint cursor, bool again)
    {
        if (_disposed || _isRunning || _draftWriter.IsWriting)
        {
            return;
        }

        // WHY: Handle an active popover draft synchronously before entering the async guard so completion can never race the running flag.
        if (!again && _isPopoverActiveDraft() && _handlePopoverF8())
        {
            return;
        }

        var currentGen = unchecked(++_generation);
        // WHY: Capture the foreground PID immediately; the user may switch apps before async work starts.
        var appPid = _locator.GetForegroundProcessId();
        var cts = new CancellationTokenSource();
        _isRunning = true;
        _activeCts = cts;
        _onActiveCaptureChanged(true);

        _ = RunReplacementAsync(currentGen, appPid, cursor, again, cts);
    }

    private async Task RunReplacementAsync(
        int currentGen,
        uint appPid,
        PhysicalPoint cursor,
        bool again,
        CancellationTokenSource cts)
    {
        var ct = cts.Token;
        try
        {
            var cursorRect = new PixelRect(cursor.X, cursor.Y, 1, 1);
            using var noticeCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            // WHY: Waiting for a fresh browser/Electron app to build its UIA tree can take ~1-2 seconds; show working status quickly.
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(250, noticeCts.Token).ConfigureAwait(false);
                    if (!noticeCts.Token.IsCancellationRequested)
                    {
                        await _dispatcher.InvokeAsync(() =>
                        {
                            if (!noticeCts.Token.IsCancellationRequested && _generation == currentGen)
                            {
                                _toast.ShowState(WritingToastState.Working, cursorRect);
                            }
                        });
                    }
                }
                catch (OperationCanceledException)
                {
                }
            }, CancellationToken.None);

            var field = await _locator.GetFocusedAsync(waitingForProcessId: appPid, ct);
            noticeCts.Cancel();

            if (ct.IsCancellationRequested || _locator.GetForegroundProcessId() != appPid)
            {
                _toast.HideToast();
                return;
            }

            if (field is null)
            {
                _toast.ShowState(WritingToastState.Hint(UIStrings.Writing.Unreadable), cursorRect);
                return;
            }

            await ReplaceInFieldAsync(field, cursor, again, ct);
        }
        catch (OperationCanceledException)
        {
            _toast.HideToast();
        }
        finally
        {
            if (_generation == currentGen)
            {
                _isRunning = false;
                _activeCts = null;
                _onActiveCaptureChanged(false);
            }

            cts.Dispose();
        }
    }

    private async Task ReplaceInFieldAsync(InputField field, PhysicalPoint cursor, bool again, CancellationToken ct)
    {
        var anchor = await field.GetAnchorRectAsync(ct) ?? new PixelRect(cursor.X, cursor.Y, 1, 1);

        if (_lastReplacement is { } last &&
            await field.LocateAsync(last, ct) is { } written)
        {
            if (!again)
            {
                await RestorePlainAsync(last, written.Field, written.WholeField, anchor, ct);
                return;
            }

            await ReplacePlainAsync(last.Original, written.Field, written.WholeField, anchor, cursor, ct);
            return;
        }

        var route = field.Route;
        switch (route.Kind)
        {
            case WriteRouteKind.Ignore:
                _toast.HideToast();
                break;

            case WriteRouteKind.Replace when again:
                // WHY: Switching engine on the toast applies only to that message, not whatever has focus now.
                _toast.HideToast();
                break;

            case WriteRouteKind.Replace when route.Text is not null:
                await ReplacePlainAsync(route.Text, field, route.WholeField, anchor, cursor, ct);
                break;

            case WriteRouteKind.Compose when again && (_lastDraft?.Field.IsSameElement(field) != true):
                _toast.HideToast();
                break;

            case WriteRouteKind.Compose:
                if (field.Facts.IsElevated)
                {
                    _toast.ShowState(WritingToastState.Hint(UIStrings.Writing.ElevatedField), anchor);
                    return;
                }

                if (field.Facts.IsTerminal || field.Facts.IsWholeMessage)
                {
                    var draft = await _draftWriter.ReadAsync(field, ct);
                    if (draft is not null)
                    {
                        await ReplaceDraftAsync(draft, field, anchor, cursor, again, ct);
                        return;
                    }
                }

                ExplainObstacle(field, anchor);
                break;
        }
    }

    private async Task ReplacePlainAsync(
        string text,
        InputField field,
        bool wholeField,
        PixelRect anchor,
        PhysicalPoint cursor,
        CancellationToken ct)
    {
        var draft = new WritingDraft([WritingDraftPiece.Text(text)]);
        await TranslateAndWriteAsync(draft, anchor, cursor, ct, async translations =>
        {
            var result = await _fieldWriter.ReplaceAsync(translations[0], field, wholeField, ct);
            if (result is WriteResult.Written or WriteResult.Sent)
            {
                int? replacedStart = wholeField ? 0 : field.Facts.SelectionStart;
                string? prefixContext = null;
                string? suffixContext = null;
                if (!wholeField &&
                    replacedStart is { } start &&
                    field.Facts.Value is { Length: > 0 } originalValue &&
                    start >= 0 &&
                    start + text.Length <= originalValue.Length)
                {
                    int prefixLen = Math.Min(16, start);
                    prefixContext = prefixLen > 0 ? originalValue.Substring(start - prefixLen, prefixLen) : null;
                    int suffixStart = start + text.Length;
                    int suffixLen = Math.Min(16, originalValue.Length - suffixStart);
                    suffixContext = suffixLen > 0 ? originalValue.Substring(suffixStart, suffixLen) : null;
                }

                _lastReplacement = new ReplacementRecord(
                    field.RuntimeId,
                    field.FocusHwnd,
                    field.ProcessId,
                    text,
                    translations[0],
                    WholeField: wholeField,
                    ReplacedStart: replacedStart,
                    PrefixContext: prefixContext,
                    SuffixContext: suffixContext);
                _lastDraft = null;
            }

            return result;
        });
    }

    private async Task ReplaceDraftAsync(
        WritingDraft draft,
        InputField field,
        PixelRect anchor,
        PhysicalPoint cursor,
        bool again,
        CancellationToken ct)
    {
        var original = draft;
        if (_lastDraft is { } prev &&
            prev.Field.IsSameElement(field) &&
            draft.IsSame(prev.Written) &&
            draft.Pieces.Count == prev.Original.Pieces.Count)
        {
            if (!again)
            {
                var restoreResult = await _draftWriter.RewriteAsync(draft, prev.Original, field, ct);
                FinishRestoring(restoreResult, prev.Original.Text, anchor, ct);
                return;
            }

            original = prev.Original;
        }
        else if (again)
        {
            _toast.HideToast();
            return;
        }

        if (original.Chinese.Count == 0)
        {
            _toast.ShowState(WritingToastState.Hint(UIStrings.Writing.NoChinese), anchor);
            return;
        }

        await TranslateAndWriteAsync(original, anchor, cursor, ct, async translations =>
        {
            var written = original.ReplacingChinese(translations);
            // WHY: Two engines may produce the exact same English; skip rewriting when nothing changed.
            var result = written.IsSame(draft)
                ? WriteResult.Written
                : await _draftWriter.RewriteAsync(draft, written, field, ct);

            if (result is WriteResult.Written or WriteResult.Sent)
            {
                _lastDraft = (original, written, field);
                _lastReplacement = null;
            }

            return result;
        });
    }

    private async Task RestorePlainAsync(
        ReplacementRecord last,
        InputField field,
        bool wholeField,
        PixelRect anchor,
        CancellationToken ct)
    {
        var result = await _fieldWriter.ReplaceAsync(last.Original, field, wholeField, ct);
        FinishRestoring(result, last.Original, anchor, ct);
    }

    private void FinishRestoring(WriteResult result, string original, PixelRect anchor, CancellationToken ct)
    {
        switch (result)
        {
            case WriteResult.Written:
            case WriteResult.Sent:
                _lastReplacement = null;
                _lastDraft = null;
                _toast.ShowState(WritingToastState.Restored, anchor);
                break;

            case WriteResult.Refused:
            case WriteResult.Failed:
                if (ct.IsCancellationRequested && result != WriteResult.Failed)
                {
                    _toast.HideToast();
                    return;
                }

                _toast.ShowState(
                    WritingToastState.Kept(UIStrings.Writing.NotRestored, WritingToastCopyKind.Original, original),
                    anchor);
                break;
        }
    }

    private async Task TranslateAndWriteAsync(
        WritingDraft draft,
        PixelRect anchor,
        PhysicalPoint cursor,
        CancellationToken ct,
        Func<IReadOnlyList<string>, Task<WriteResult>> writeAsync)
    {
        var engine = _getWritingEngine();
        var sw = Stopwatch.StartNew();
        _toast.ShowState(WritingToastState.Working, anchor);

        var originals = draft.Chinese;
        var wholeOriginal = string.Join("\n", originals);
        var translations = new List<string>(originals.Count);
        var actualEngine = engine;

        try
        {
            if (draft.HasMarkers && engine.IsAi())
            {
                var markedResult = await TranslatePieceAsync(draft.Marked, engine, ct);
                actualEngine = markedResult.ActualEngine;
                var split = draft.ExtractChineseFromMarkedTranslation(markedResult.Text);
                if (split is not null)
                {
                    translations.AddRange(split);
                }
            }

            if (translations.Count == 0)
            {
                // WHY: Only stateless HTTP cloud engines safely fan out concurrently; OnDevice saturates CPU and ClaudeCode serializes on an internal lock whose queue time would eat into each Translator timeout.
                var supportsConcurrentPieces = originals.Count > 1 &&
                    engine is EngineKind.Gemini or EngineKind.ChatGpt or EngineKind.GoogleCloud or EngineKind.ApiKey;
                if (supportsConcurrentPieces)
                {
                    using var gate = new SemaphoreSlim(4, 4);
                    using var batchCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    Exception? firstError = null;
                    var tasks = originals.Select(async original =>
                    {
                        await gate.WaitAsync(batchCts.Token).ConfigureAwait(false);
                        try
                        {
                            batchCts.Token.ThrowIfCancellationRequested();
                            return await TranslatePieceAsync(original, engine, batchCts.Token).ConfigureAwait(false);
                        }
                        catch (Exception ex) when (ex is not OperationCanceledException || ct.IsCancellationRequested)
                        {
                            // WHY: Abort queued pieces on the first unrecoverable failure so we do not waste quota or delay error reporting.
                            if (Interlocked.CompareExchange(ref firstError, ex, null) is null)
                            {
                                try
                                {
                                    batchCts.Cancel();
                                }
                                catch (ObjectDisposedException)
                                {
                                }
                            }

                            throw;
                        }
                        finally
                        {
                            gate.Release();
                        }
                    }).ToArray();

                    try
                    {
                        var results = await Task.WhenAll(tasks);
                        foreach (var pieceResult in results)
                        {
                            actualEngine = pieceResult.ActualEngine;
                            translations.Add(pieceResult.Text);
                        }
                    }
                    catch when (firstError is not null && !ct.IsCancellationRequested)
                    {
                        ExceptionDispatchInfo.Capture(firstError).Throw();
                    }
                }
                else
                {
                    foreach (var original in originals)
                    {
                        var pieceResult = await TranslatePieceAsync(original, engine, ct);
                        actualEngine = pieceResult.ActualEngine;
                        translations.Add(pieceResult.Text);
                    }
                }
            }

            ct.ThrowIfCancellationRequested();
        }
        catch (OperationCanceledException)
        {
            _toast.HideToast();
            return;
        }
        catch (EngineException ex)
        {
            if (NeedsSetupRemedy(ex.Kind))
            {
                // WHY: The lookup popover already guides downloading offline packs or opening Engine Settings.
                _toast.HideToast();
                _openPopoverForSetup(wholeOriginal, cursor, engine);
                return;
            }

            _toast.ShowState(WritingToastState.Failed(ex.Message), anchor);
            return;
        }
        catch (Exception ex)
        {
            _toast.ShowState(WritingToastState.Failed(ex.Message), anchor);
            return;
        }

        var english = string.Join("\n", translations);
        bool allComplete = translations.Count == originals.Count;
        for (int i = 0; allComplete && i < originals.Count; i++)
        {
            if (!WritingText.IsComplete(translations[i], originals[i]))
            {
                allComplete = false;
            }
        }

        if (!allComplete)
        {
            _toast.ShowState(
                WritingToastState.Kept(UIStrings.Writing.ChangedCode, WritingToastCopyKind.Translation, english),
                anchor);
            return;
        }

        var translatedMs = sw.ElapsedMilliseconds;
        var result = await writeAsync(translations);
        var writeMs = sw.ElapsedMilliseconds - translatedMs;
        Debug.WriteLine($"[Glossa.Writing] result={result} chars={english.Length} engine={actualEngine} translate={translatedMs}ms write={writeMs}ms total={sw.ElapsedMilliseconds}ms");
        if (ct.IsCancellationRequested && result == WriteResult.Refused)
        {
            _toast.HideToast();
            return;
        }

        switch (result)
        {
            case WriteResult.Written:
            case WriteResult.Sent:
                var ready = _getReadyEngines().ToList();
                if (!ready.Contains(actualEngine))
                {
                    ready.Insert(0, actualEngine);
                }

                _toast.ShowState(
                    WritingToastState.Replaced(actualEngine, ready),
                    anchor,
                    chooseEngine: next => RetranslateWithEngine(next, cursor),
                    openEngines: _openEngineSettings);
                break;

            case WriteResult.Refused:
                _toast.ShowState(
                    WritingToastState.Kept(UIStrings.Writing.FieldChanged, WritingToastCopyKind.Translation, english),
                    anchor);
                break;

            case WriteResult.Failed:
                _toast.ShowState(
                    WritingToastState.Kept(UIStrings.Writing.NotTaken, WritingToastCopyKind.Original, wholeOriginal),
                    anchor);
                break;
        }
    }

    private async Task<(string Text, EngineKind ActualEngine)> TranslatePieceAsync(string original, EngineKind engine, CancellationToken ct)
    {
        var sb = new StringBuilder();
        var actualEngine = engine;
        var request = new TranslationRequest(
            Text: original,
            SourceLanguage: TargetLanguageRule.Chinese,
            TargetLanguage: TargetLanguageRule.English,
            IsTermLookup: false)
        {
            IsWriting = true,
        };

        var translator = _createWritingTranslator(engine);
        await foreach (var ev in translator.TranslateAsync(request, ct))
        {
            switch (ev)
            {
                case TranslationEvent.Started started:
                    actualEngine = started.Engine;
                    break;
                case TranslationEvent.Piece piece:
                    sb.Append(piece.Text);
                    break;
                case TranslationEvent.FellBack fellBack:
                    actualEngine = fellBack.To;
                    sb.Clear();
                    break;
            }
        }

        var result = sb.ToString();
        // WHY: Chat boxes turn added backticks into inline code formatting, changing what the user meant.
        var cleaned = original.Contains('`') ? result : result.Replace("`", string.Empty, StringComparison.Ordinal);
        return (cleaned, actualEngine);
    }

    private void ExplainObstacle(InputField field, PixelRect anchor)
    {
        var obstacle = InputField.ComputeObstacle(field.Facts);
        var message = obstacle switch
        {
            InputFieldObstacle.ElevatedWindow => UIStrings.Writing.ElevatedField,
            InputFieldObstacle.NoChinese => UIStrings.Writing.NoChinese,
            InputFieldObstacle.NeedsSelection => UIStrings.Writing.NeedsSelection,
            _ => UIStrings.Writing.Unreadable,
        };
        _toast.ShowState(WritingToastState.Hint(message), anchor);
    }

    private static bool NeedsSetupRemedy(EngineErrorKind kind) => kind is
        EngineErrorKind.NotConfigured or
        EngineErrorKind.LanguagePackMissing or
        EngineErrorKind.Unauthorized or
        EngineErrorKind.BillingRequired or
        EngineErrorKind.AccessDenied;

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;
        TryCancelActiveReplacement();
        _toast.Close();
        _fieldWriter.Dispose();
    }
}
