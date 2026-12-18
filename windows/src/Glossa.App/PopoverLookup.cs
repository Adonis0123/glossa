using Glossa.App.ViewModels;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App;

// WHY: A capture can fail without superseding the translation already visible in the editor.
internal sealed class PopoverLookup(ISelectionTextReader selection, IHoverTextReader hover) : IDisposable
{
    private CancellationTokenSource? _capture;
    private CancellationTokenSource? _translation;

    public async Task<SourceText?> ReadAsync(Glossa.Capture.TriggerAction action, PopoverViewModel vm, string shortcut)
    {
        _capture?.Cancel();
        using var pending = new CancellationTokenSource();
        _capture = pending;
        var editing = vm.IsEditableMode;
        var draft = vm.DraftText;
        var elevated = action.IsTargetElevated;
        SourceText? source = null;
        try
        {
            if (!elevated)
            {
                var selectionTask = selection.ReadSelectedTextAsync(action.PhysicalCursor, pending.Token);
                if (selectionTask.IsCompleted)
                {
                    source = await selectionTask;
                    pending.Token.ThrowIfCancellationRequested();
                    if (string.IsNullOrWhiteSpace(source?.Text))
                    {
                        source = await hover.ReadHoverTextAsync(action.PhysicalCursor, pending.Token);
                    }
                }
                else
                {
                    // WHY: Overlap Hover capture when selection falls back to Ctrl+C polling so empty-selection hovers pay zero sequential wait.
                    var fastCheck = await Task.WhenAny(selectionTask, Task.Delay(8, pending.Token));
                    if (ReferenceEquals(fastCheck, selectionTask))
                    {
                        source = await selectionTask;
                        pending.Token.ThrowIfCancellationRequested();
                        if (string.IsNullOrWhiteSpace(source?.Text))
                        {
                            source = await hover.ReadHoverTextAsync(action.PhysicalCursor, pending.Token);
                        }
                    }
                    else
                    {
                        using var hoverCts = CancellationTokenSource.CreateLinkedTokenSource(pending.Token);
                        var hoverToken = hoverCts.Token;
                        var hoverTask = Task.Run(() => hover.ReadHoverTextAsync(action.PhysicalCursor, hoverToken), hoverToken);
                        try
                        {
                            source = await selectionTask;
                            pending.Token.ThrowIfCancellationRequested();
                            if (!string.IsNullOrWhiteSpace(source?.Text))
                            {
                                hoverCts.Cancel();
                            }
                            else
                            {
                                source = await hoverTask;
                            }
                        }
                        finally
                        {
                            hoverCts.Cancel();
                            _ = hoverTask.ContinueWith(static t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
                        }
                    }
                }
            }
        }
        catch (UipiBlockedException)
        {
            elevated = true;
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception)
        {
            // WHY: UI Automation can lose its target while the user switches windows.
            source = null;
        }
        finally
        {
            if (_capture == pending) _capture = null;
        }

        pending.Token.ThrowIfCancellationRequested();
        // WHY: Only cancel if the user entered editable mode or modified an open draft while capture was running;
        // non-activating capture placeholders (BeginCapturing) must never discard the new capture result.
        if (editing != vm.IsEditableMode || (editing && draft != vm.DraftText)) throw new OperationCanceledException();
        if (!string.IsNullOrWhiteSpace(source?.Text)) return source;

        var message = elevated ? UIStrings.Errors.ElevatedWindow : UIStrings.Popover.NoTextHint(shortcut);
        if (vm.IsEditableMode && vm.CanSubmitDraft)
        {
            vm.CaptureNotice = message;
        }
        else
        {
            Cancel();
            vm.IsEditableMode = false;
            vm.ConfigureError(string.Empty, message, UIStrings.Menu.TranslateImage, PopoverErrorActionKind.CaptureScreenRegion);
        }
        return null;
    }

    public CancellationToken BeginTranslation()
    {
        Cancel();
        _translation = new CancellationTokenSource();
        return _translation.Token;
    }

    public void Cancel()
    {
        _capture?.Cancel();
        var previous = _translation;
        _translation = null;
        previous?.Cancel();
        previous?.Dispose();
    }

    public Task WaitForIdleAsync() => selection is SelectionTextReader live ? live.WaitForIdleAsync() : Task.CompletedTask;

    public void Dispose() => Cancel();
}
