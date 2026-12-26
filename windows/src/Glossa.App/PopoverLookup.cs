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

    public async Task<SourceText?> ReadAsync(Glossa.Capture.TriggerAction action, PopoverViewModel vm, string shortcut,
        Action? reveal = null)
    {
        if (vm.IsEditableMode) _capture?.Cancel();
        else Cancel();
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
                var read = ReadSelectionOrPointerAsync(action.PhysicalCursor, pending.Token);
                if (!editing && reveal is not null && !read.IsCompleted)
                {
                    await Task.WhenAny(read, Task.Delay(25, pending.Token));
                    if (!read.IsCompleted && !pending.IsCancellationRequested && !vm.IsEditableMode)
                        reveal();
                }
                source = await read;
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

    private async Task<SourceText?> ReadSelectionOrPointerAsync(PhysicalPoint cursor, CancellationToken ct)
    {
        var selected = selection.ReadSelectedTextAsync(cursor, ct);
        if (!selected.IsCompleted)
            await Task.WhenAny(selected, Task.Delay(8, ct)).ConfigureAwait(false);

        if (selected.IsCompleted)
        {
            var result = await selected.ConfigureAwait(false);
            ct.ThrowIfCancellationRequested();
            return !string.IsNullOrWhiteSpace(result?.Text)
                ? result
                : await hover.ReadHoverTextAsync(cursor, ct).ConfigureAwait(false);
        }

        // WHY: Copy can take the full timeout. Read the pointer meanwhile, but
        // never start translating speculative text before selection is resolved.
        using var speculative = CancellationTokenSource.CreateLinkedTokenSource(ct);
        var token = speculative.Token;
        var pointer = Task.Run(() => hover.ReadHoverTextAsync(cursor, token), token);
        try
        {
            var result = await selected.ConfigureAwait(false);
            ct.ThrowIfCancellationRequested();
            return !string.IsNullOrWhiteSpace(result?.Text) ? result : await pointer.ConfigureAwait(false);
        }
        finally
        {
            speculative.Cancel();
            _ = pointer.ContinueWith(static task => _ = task.Exception, TaskContinuationOptions.OnlyOnFaulted);
        }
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

    public void UpdatePrivacy(Settings settings)
    {
        if (hover is HoverTextReader live)
            live.RegionCache.SetEnabled(settings.Privacy.ReuseTranslations && settings.Screenshots.KeepLastCapture);
    }

    public void Dispose()
    {
        Cancel();
        if (hover is HoverTextReader live) live.RegionCache.SetEnabled(false);
    }
}
