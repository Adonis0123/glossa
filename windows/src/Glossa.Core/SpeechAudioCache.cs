using System.Text;
using Glossa.Core.Generated;

namespace Glossa.Core;

// WHY: Keep synthesized PCM clips in RAM only so replays stay under 20 ms without persisting audio to disk.
public sealed class SpeechAudioCache
{
    public readonly record struct CacheKey(
        string TextBase64,
        string Language,
        SpeechBackendKind Backend,
        string VoiceId,
        int RateMilli)
    {
        public static CacheKey? TryCreate(
            string text,
            string language,
            SpeechBackendKind backend,
            string voiceId,
            double speed)
        {
            byte[] utf8 = Encoding.UTF8.GetBytes(text);
            if (utf8.Length > EngineDefaults.SpeechCacheMaxInputBytes) return null;
            return new CacheKey(
                Convert.ToBase64String(utf8),
                language,
                backend,
                voiceId,
                (int)Math.Round(speed * 1000.0));
        }
    }

    private readonly object _lock = new();
    private readonly int _capacity;
    private readonly int _maxTotalBytes;
    private readonly TimeSpan _lifetime;
    private readonly Dictionary<CacheKey, SpeechAudioClip> _entries = [];
    private readonly LinkedList<CacheKey> _order = new();
    private readonly Dictionary<CacheKey, LinkedListNode<CacheKey>> _nodes = [];
    private int _totalBytes;
    private bool _retired;
    private DateTimeOffset? _expiresAt;

    public SpeechAudioCache(
        int capacity = EngineDefaults.SpeechCacheCapacity,
        int maxTotalBytes = EngineDefaults.SpeechCacheMaxTotalBytes,
        TimeSpan? lifetime = null)
    {
        _capacity = capacity;
        _maxTotalBytes = maxTotalBytes;
        _lifetime = lifetime ?? TimeSpan.FromSeconds(EngineDefaults.SpeechCacheLifetimeSeconds);
    }

    public int Count { get { lock (_lock) return _entries.Count; } }
    public int CurrentBytes { get { lock (_lock) return _totalBytes; } }

    public SpeechAudioClip? TryGet(CacheKey key, DateTimeOffset? now = null)
    {
        DateTimeOffset ts = now ?? DateTimeOffset.UtcNow;
        lock (_lock)
        {
            if (_retired || _expiresAt is null) return null;
            if (ts >= _expiresAt.Value)
            {
                ClearLocked();
                return null;
            }
            if (!_entries.TryGetValue(key, out var clip)) return null;
            if (_nodes.TryGetValue(key, out var node))
            {
                _order.Remove(node);
                _order.AddLast(node);
            }
            return clip;
        }
    }

    public void Store(CacheKey key, SpeechAudioClip clip, DateTimeOffset? now = null)
    {
        DateTimeOffset ts = now ?? DateTimeOffset.UtcNow;
        lock (_lock)
        {
            if (_retired || _capacity <= 0 || clip.Samples.Length == 0 || clip.SampleRate <= 0 ||
                clip.ByteCount > _maxTotalBytes)
            {
                return;
            }

            if (_expiresAt is null || ts >= _expiresAt.Value)
            {
                ClearLocked();
                _expiresAt = ts + _lifetime;
            }

            if (_entries.Remove(key, out var existing))
            {
                _totalBytes -= existing.ByteCount;
                if (_nodes.Remove(key, out var existingNode)) _order.Remove(existingNode);
            }

            while (_order.First is { } oldest &&
                   (_entries.Count >= _capacity || _totalBytes + clip.ByteCount > _maxTotalBytes))
            {
                CacheKey evicted = oldest.Value;
                _order.RemoveFirst();
                _nodes.Remove(evicted);
                if (_entries.Remove(evicted, out var removed))
                {
                    _totalBytes -= removed.ByteCount;
                }
            }

            _entries[key] = clip;
            _nodes[key] = _order.AddLast(key);
            _totalBytes += clip.ByteCount;
        }
    }

    public void Retire()
    {
        lock (_lock)
        {
            _retired = true;
            ClearLocked();
        }
    }

    public void Clear()
    {
        lock (_lock)
        {
            ClearLocked();
        }
    }

    private void ClearLocked()
    {
        _expiresAt = null;
        _entries.Clear();
        _order.Clear();
        _nodes.Clear();
        _totalBytes = 0;
    }
}
