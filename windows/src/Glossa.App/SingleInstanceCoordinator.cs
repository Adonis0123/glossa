using System.Collections.Concurrent;
using System.IO;
using System.IO.MemoryMappedFiles;
using System.Text;
using System.Text.Json;

namespace Glossa.App;

public sealed record SingleInstanceLaunchCommand(
    bool OpenSettings,
    bool OpenEngines,
    bool OpenComposer,
    string? OpenImagePath)
{
    public static SingleInstanceLaunchCommand FromOptions(CliOptions options) => new(
        OpenSettings: options.OpenSettingsOnLaunch,
        OpenEngines: options.OpenEnginesOnLaunch,
        OpenComposer: options.OpenComposerOnLaunch,
        OpenImagePath: options.OpenImagePath);
}

public sealed class SingleInstanceCoordinator : IDisposable
{
    public const string DefaultProductionPrefix = @"Local\Glossa.Production.v1";
    public const string DefaultPreviewPrefix = @"Local\Glossa.Preview.v1";
    private static readonly ConcurrentDictionary<string, byte> InProcessLocks = new(StringComparer.Ordinal);

    private readonly string? _lockedPrefix;
    private readonly Mutex? _mutex;
    private readonly bool _ownsMutex;
    private readonly EventWaitHandle? _signalEvent;
    private readonly MemoryMappedFile? _commandMmf;
    private readonly CancellationTokenSource _cts = new();
    private Thread? _listenerThread;
    private bool _disposed;

    public bool IsPrimaryInstance { get; }
    public bool IsIsolatedPreview { get; }

    private SingleInstanceCoordinator(
        string? lockedPrefix,
        Mutex? mutex,
        bool ownsMutex,
        EventWaitHandle? signalEvent,
        MemoryMappedFile? commandMmf,
        bool isPrimary,
        bool isIsolatedPreview)
    {
        _lockedPrefix = lockedPrefix;
        _mutex = mutex;
        _ownsMutex = ownsMutex;
        _signalEvent = signalEvent;
        _commandMmf = commandMmf;
        IsPrimaryInstance = isPrimary;
        IsIsolatedPreview = isIsolatedPreview;
    }

    public static SingleInstanceCoordinator Acquire(
        CliOptions options,
        Action? onRemoteSignal = null,
        string productionPrefix = DefaultProductionPrefix,
        string previewPrefix = DefaultPreviewPrefix,
        Action<SingleInstanceLaunchCommand?>? onRemoteCommand = null)
    {
        // WHY: Headless snapshots must coexist with both the production tray and a live preview.
        if (options.IsSnapshotMode)
        {
            return new SingleInstanceCoordinator(null, null, false, null, null, isPrimary: true, isIsolatedPreview: true);
        }

        if (options.IsPreviewMode)
        {
            return AcquirePreview(previewPrefix, onRemoteSignal);
        }

        return AcquireProduction(options, productionPrefix, onRemoteSignal, onRemoteCommand);
    }

    private static SingleInstanceCoordinator AcquireProduction(
        CliOptions options,
        string prefix,
        Action? onActivate,
        Action<SingleInstanceLaunchCommand?>? onRemoteCommand)
    {
        var activateEvent = new EventWaitHandle(false, EventResetMode.AutoReset, prefix + ".Activate");
        if (!InProcessLocks.TryAdd(prefix, 0))
        {
            TryWriteRemoteCommandToMemory(prefix, options);
            activateEvent.Set();
            activateEvent.Dispose();
            return new SingleInstanceCoordinator(null, null, false, null, null, isPrimary: false, isIsolatedPreview: false);
        }

        var mutex = new Mutex(initiallyOwned: false, prefix + ".Mutex");
        var owns = false;
        try
        {
            owns = mutex.WaitOne(0);
        }
        catch (AbandonedMutexException)
        {
            owns = true;
        }

        if (!owns)
        {
            InProcessLocks.TryRemove(prefix, out _);
            TryWriteRemoteCommandToMemory(prefix, options);
            activateEvent.Set();
            activateEvent.Dispose();
            mutex.Dispose();
            return new SingleInstanceCoordinator(null, null, false, null, null, isPrimary: false, isIsolatedPreview: false);
        }

        MemoryMappedFile? commandMmf = null;
        try
        {
            commandMmf = MemoryMappedFile.CreateOrOpen(prefix + ".CmdMmf", 8192, MemoryMappedFileAccess.ReadWrite);
            ClearRemoteCommandMemory(commandMmf, prefix);
        }
        catch
        {
        }

        var coordinator = new SingleInstanceCoordinator(prefix, mutex, true, activateEvent, commandMmf, isPrimary: true, isIsolatedPreview: false);
        if (onActivate is not null || onRemoteCommand is not null)
        {
            coordinator.StartSignalLoop(
                () =>
                {
                    var cmd = TryReadAndClearRemoteCommandFromMemory(commandMmf, prefix);
                    onRemoteCommand?.Invoke(cmd);
                    onActivate?.Invoke();
                },
                stopAfterFirst: false);
        }

        return coordinator;
    }

    private static void TryWriteRemoteCommandToMemory(string prefix, CliOptions options)
    {
        try
        {
            using var cmdLock = new Mutex(initiallyOwned: false, prefix + ".CmdLock");
            var locked = false;
            try
            {
                locked = cmdLock.WaitOne(250);
            }
            catch (AbandonedMutexException)
            {
                locked = true;
            }

            if (!locked)
            {
                return;
            }

            try
            {
                using var mmf = MemoryMappedFile.OpenExisting(prefix + ".CmdMmf", MemoryMappedFileRights.ReadWrite);
                using var accessor = mmf.CreateViewAccessor(0, 8192, MemoryMappedFileAccess.Write);
                if (!options.HasExplicitLaunchWindow)
                {
                    accessor.Write(0, 0);
                    return;
                }

                var payload = JsonSerializer.SerializeToUtf8Bytes(SingleInstanceLaunchCommand.FromOptions(options));
                if (payload.Length > 0 && payload.Length <= 8000)
                {
                    accessor.Write(0, payload.Length);
                    accessor.WriteArray(4, payload, 0, payload.Length);
                }
                else
                {
                    accessor.Write(0, 0);
                }
            }
            finally
            {
                cmdLock.ReleaseMutex();
            }
        }
        catch
        {
        }
    }

    private static SingleInstanceLaunchCommand? TryReadAndClearRemoteCommandFromMemory(MemoryMappedFile? mmf, string prefix)
    {
        if (mmf is null)
        {
            return null;
        }

        try
        {
            using var cmdLock = new Mutex(initiallyOwned: false, prefix + ".CmdLock");
            var locked = false;
            try
            {
                locked = cmdLock.WaitOne(250);
            }
            catch (AbandonedMutexException)
            {
                locked = true;
            }

            if (!locked)
            {
                return null;
            }

            try
            {
                using var accessor = mmf.CreateViewAccessor(0, 8192, MemoryMappedFileAccess.ReadWrite);
                var len = accessor.ReadInt32(0);
                accessor.Write(0, 0);
                if (len <= 0 || len > 8000)
                {
                    return null;
                }

                var bytes = new byte[len];
                accessor.ReadArray(4, bytes, 0, len);
                return JsonSerializer.Deserialize<SingleInstanceLaunchCommand>(bytes);
            }
            finally
            {
                cmdLock.ReleaseMutex();
            }
        }
        catch
        {
            return null;
        }
    }

    private static void ClearRemoteCommandMemory(MemoryMappedFile mmf, string prefix)
    {
        try
        {
            using var accessor = mmf.CreateViewAccessor(0, 8, MemoryMappedFileAccess.Write);
            accessor.Write(0, 0);
        }
        catch
        {
        }
    }

    private static SingleInstanceCoordinator AcquirePreview(string prefix, Action? onReplaceShutdown)
    {
        var replaceEvent = new EventWaitHandle(false, EventResetMode.AutoReset, prefix + ".Replace");
        var mutex = new Mutex(initiallyOwned: false, prefix + ".Mutex");
        var owns = false;
        if (InProcessLocks.TryAdd(prefix, 0))
        {
            try
            {
                owns = mutex.WaitOne(0);
            }
            catch (AbandonedMutexException)
            {
                owns = true;
            }
        }

        if (!owns)
        {
            replaceEvent.Set();
            var deadline = DateTime.UtcNow.AddSeconds(3);
            while (!InProcessLocks.TryAdd(prefix, 0) && DateTime.UtcNow < deadline)
            {
                Thread.Sleep(25);
            }

            try
            {
                owns = mutex.WaitOne(TimeSpan.FromSeconds(3));
            }
            catch (AbandonedMutexException)
            {
                owns = true;
            }
        }

        if (!owns)
        {
            InProcessLocks.TryRemove(prefix, out _);
            replaceEvent.Dispose();
            mutex.Dispose();
            return new SingleInstanceCoordinator(null, null, false, null, null, isPrimary: false, isIsolatedPreview: true);
        }

        replaceEvent.Reset();
        var coordinator = new SingleInstanceCoordinator(prefix, mutex, true, replaceEvent, null, isPrimary: true, isIsolatedPreview: true);
        if (onReplaceShutdown is not null)
        {
            coordinator.StartSignalLoop(onReplaceShutdown, stopAfterFirst: true);
        }

        return coordinator;
    }

    private void StartSignalLoop(Action callback, bool stopAfterFirst)
    {
        if (_signalEvent is null)
        {
            return;
        }

        _listenerThread = new Thread(() =>
        {
            var handles = new WaitHandle[] { _signalEvent, _cts.Token.WaitHandle };
            while (!_cts.IsCancellationRequested)
            {
                int signaled;
                try
                {
                    signaled = WaitHandle.WaitAny(handles);
                }
                catch (ObjectDisposedException)
                {
                    break;
                }

                if (signaled == 0 && !_cts.IsCancellationRequested)
                {
                    callback();
                    if (stopAfterFirst)
                    {
                        break;
                    }
                }
                else
                {
                    break;
                }
            }
        })
        {
            IsBackground = true,
            Name = "Glossa.SingleInstanceSignal"
        };
        _listenerThread.Start();
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;
        _cts.Cancel();
        _signalEvent?.Dispose();
        _commandMmf?.Dispose();
        if (_ownsMutex && _mutex is not null)
        {
            try
            {
                _mutex.ReleaseMutex();
            }
            catch (ApplicationException)
            {
                // WHY: The owning thread may have exited. Windows releases its handle on process exit.
            }
        }

        if (_lockedPrefix is not null)
        {
            InProcessLocks.TryRemove(_lockedPrefix, out _);
        }

        _mutex?.Dispose();
        _cts.Dispose();
    }
}
