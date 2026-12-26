using System.Text;

namespace Glossa.Core;

// WHY: Cache keys preserve exact UTF-8 bytes, including differences in Unicode normalization.
public sealed class TranslationCache
{
    public const int DefaultCapacity = 128;
    public const int DefaultLifetimeSeconds = 120;
    public const int MaxInputBytes = 2048;
    public const int MaxResultBytes = 4096;

    internal readonly struct Utf8Bytes : IEquatable<Utf8Bytes>
    {
        private readonly byte[] _bytes;
        private readonly int _hash;

        public Utf8Bytes(byte[] bytes)
        {
            _bytes = bytes;
            var hash = new HashCode();
            hash.AddBytes(bytes);
            _hash = hash.ToHashCode();
        }

        public int Length => _bytes.Length;

        public bool Equals(Utf8Bytes other) =>
            _hash == other._hash && _bytes.AsSpan().SequenceEqual(other._bytes);

        public override bool Equals(object? obj) => obj is Utf8Bytes other && Equals(other);
        public override int GetHashCode() => _hash;
    }

    public readonly struct Key : IEquatable<Key>
    {
        internal Utf8Bytes TextBytes { get; }
        internal Utf8Bytes? ContextBytes { get; }
        public string? SourceLanguage { get; }
        public string TargetLanguage { get; }
        public EngineKind Engine { get; }
        public bool IsTermLookup { get; }
        public bool IsWriting { get; }

        private Key(
            Utf8Bytes textBytes,
            Utf8Bytes? contextBytes,
            string? sourceLanguage,
            string targetLanguage,
            EngineKind engine,
            bool isTermLookup,
            bool isWriting)
        {
            TextBytes = textBytes;
            ContextBytes = contextBytes;
            SourceLanguage = sourceLanguage;
            TargetLanguage = targetLanguage;
            Engine = engine;
            IsTermLookup = isTermLookup;
            IsWriting = isWriting;
        }

        public static bool TryCreate(TranslationRequest request, EngineKind engine, out Key key)
        {
            if (request.Text.Length > MaxInputBytes)
            {
                key = default;
                return false;
            }
            var utf8 = Encoding.UTF8.GetBytes(request.Text);
            Utf8Bytes? contextBytes = null;
            var totalBytes = utf8.Length;
            if (request.IsTermLookup && !string.IsNullOrWhiteSpace(request.ContextSentence))
            {
                var context = request.ContextSentence.Trim();
                if (context.Length > MaxInputBytes - totalBytes)
                {
                    key = default;
                    return false;
                }
                var ctxUtf8 = Encoding.UTF8.GetBytes(context);
                totalBytes += ctxUtf8.Length;
                contextBytes = new Utf8Bytes(ctxUtf8);
            }

            if (totalBytes > MaxInputBytes)
            {
                key = default;
                return false;
            }

            var source = string.IsNullOrWhiteSpace(request.SourceLanguage)
                ? null
                : TargetLanguageRule.NormalizeLanguageId(request.SourceLanguage);
            var target = TargetLanguageRule.NormalizeLanguageId(request.TargetLanguage);
            key = new Key(new Utf8Bytes(utf8), contextBytes, source, target, engine, request.IsTermLookup, request.IsWriting);
            return true;
        }

        public bool Equals(Key other) =>
            IsTermLookup == other.IsTermLookup &&
            IsWriting == other.IsWriting &&
            Engine == other.Engine &&
            string.Equals(SourceLanguage, other.SourceLanguage, StringComparison.OrdinalIgnoreCase) &&
            string.Equals(TargetLanguage, other.TargetLanguage, StringComparison.OrdinalIgnoreCase) &&
            TextBytes.Equals(other.TextBytes) &&
            Nullable.Equals(ContextBytes, other.ContextBytes);

        public override bool Equals(object? obj) => obj is Key other && Equals(other);

        public override int GetHashCode() =>
            HashCode.Combine(
                TextBytes,
                ContextBytes,
                SourceLanguage?.ToLowerInvariant(),
                TargetLanguage.ToLowerInvariant(),
                Engine,
                IsTermLookup,
                IsWriting);
    }

    private readonly object _gate = new();
    private readonly int _capacity;
    private readonly TimeSpan _lifetime;
    private readonly TimeProvider _timeProvider;
    private readonly Dictionary<Key, TranslationAnswer> _entries = new();
    private readonly List<Key> _oldestFirst = new();
    private readonly Dictionary<Utf8Bytes, TargetLanguageRule.Analysis> _analyses = new();

    private DateTimeOffset? _expiresAt;
    private bool _retired;

    public TranslationCache(
        int capacity = DefaultCapacity,
        TimeSpan? lifetime = null,
        TimeProvider? timeProvider = null)
    {
        _capacity = Math.Max(0, capacity);
        _lifetime = lifetime ?? TimeSpan.FromSeconds(DefaultLifetimeSeconds);
        _timeProvider = timeProvider ?? TimeProvider.System;
    }

    public bool IsRetired
    {
        get
        {
            lock (_gate)
            {
                return _retired;
            }
        }
    }

    public int Count
    {
        get
        {
            lock (_gate)
            {
                if (_expiresAt is null || _expiresAt.Value <= _timeProvider.GetUtcNow())
                {
                    return 0;
                }
                return _entries.Count;
            }
        }
    }

    public string? GetResult(TranslationRequest request, EngineKind engine) =>
        GetAnswer(request, engine, aligned: false)?.Text;

    public TranslationAnswer? GetAnswer(TranslationRequest request, EngineKind engine, bool aligned = false)
    {
        if (!Key.TryCreate(request, engine, out var key))
        {
            return null;
        }

        return GetAnswer(key, aligned);
    }

    public TranslationAnswer? GetAnswer(Key key, bool aligned = false)
    {
        lock (_gate)
        {
            if (_retired || _expiresAt is null || _expiresAt.Value <= _timeProvider.GetUtcNow())
            {
                if (_expiresAt is not null && _expiresAt.Value <= _timeProvider.GetUtcNow())
                {
                    ClearCore();
                }
                return null;
            }

            if (!_entries.TryGetValue(key, out var hit))
            {
                return null;
            }

            if (aligned && hit.Alignment is null)
            {
                return null;
            }

            return hit;
        }
    }

    public TargetLanguageRule.Analysis? GetAnalysis(string text)
    {
        if (text.Length > MaxInputBytes) return null;
        var utf8 = Encoding.UTF8.GetBytes(text);
        if (utf8.Length > MaxInputBytes)
        {
            return null;
        }

        lock (_gate)
        {
            if (_retired || _expiresAt is null || _expiresAt.Value <= _timeProvider.GetUtcNow())
            {
                return null;
            }

            return _analyses.GetValueOrDefault(new Utf8Bytes(utf8));
        }
    }

    public void Store(
        string answerText,
        TranslationRequest request,
        EngineKind engine,
        CancellationToken ct = default) =>
        Store(new TranslationAnswer(answerText), request, engine, ct);

    public void Store(
        TranslationAnswer answer,
        TranslationRequest request,
        EngineKind engine,
        CancellationToken ct = default)
    {
        if (!Key.TryCreate(request, engine, out var key))
        {
            return;
        }

        Store(answer, key, request.Analysis, ct);
    }

    public void Store(
        TranslationAnswer answer,
        Key key,
        TargetLanguageRule.Analysis? analysis = null,
        CancellationToken ct = default)
    {
        if (ct.IsCancellationRequested ||
            string.IsNullOrWhiteSpace(answer.Text) ||
            Encoding.UTF8.GetByteCount(answer.Text) > MaxResultBytes)
        {
            return;
        }

        lock (_gate)
        {
            if (_retired || _capacity <= 0 || ct.IsCancellationRequested)
            {
                return;
            }

            var now = _timeProvider.GetUtcNow();
            if (_expiresAt is null || _expiresAt.Value <= now)
            {
                ClearCore();
                if (_lifetime <= TimeSpan.Zero)
                {
                    return;
                }
                _expiresAt = now + _lifetime;
            }

            if (!_entries.TryGetValue(key, out var previous))
            {
                if (_entries.Count >= _capacity && _oldestFirst.Count > 0)
                {
                    var oldest = _oldestFirst[0];
                    _oldestFirst.RemoveAt(0);
                    _entries.Remove(oldest);
                    if (oldest.SourceLanguage is null &&
                        !_oldestFirst.Any(k => k.SourceLanguage is null && k.TextBytes.Equals(oldest.TextBytes)))
                    {
                        _analyses.Remove(oldest.TextBytes);
                    }
                }
                _oldestFirst.Add(key);
            }

            // WHY: A late plain preview can reuse positions only for identical output.
            if (answer.Alignment is not null || previous?.Alignment is null ||
                !string.Equals(previous.Text, answer.Text, StringComparison.Ordinal))
            {
                _entries[key] = answer;
            }
            if (analysis is not null && key.SourceLanguage is null)
            {
                _analyses[key.TextBytes] = analysis;
            }
        }
    }

    public void Retire()
    {
        lock (_gate)
        {
            _retired = true;
            ClearCore();
        }
    }

    public void Clear()
    {
        lock (_gate)
        {
            ClearCore();
        }
    }

    private void ClearCore()
    {
        _oldestFirst.Clear();
        _entries.Clear();
        _analyses.Clear();
        _expiresAt = null;
    }
}
