using WordSpan = (int Start, int Length);

namespace Glossa.Engines;

internal static class EnglishPhrases
{
    private sealed record Rule(bool Separable, params string[] Meanings);
    private static readonly Rule SpaceKey = new(false, "空格键", "空格鍵", "空白键", "空白鍵");

    // WHY: A particle can be literal ("look up at the sky"). The English
    // pattern alone never authorizes a phrase or inserts text into the answer.
    private static readonly Dictionary<(string Verb, string Particle), Rule> Rules = new()
    {
        [("space", "bar")] = SpaceKey,
        [("space", "key")] = SpaceKey,
        [("hold", "down")] = new(false, "按住", "按下并按住", "按下並按住"),
        [("take", "off")] = new(true, "起飞", "脱下", "脱掉", "脱", "摘下", "取下"),
        [("go", "home")] = new(false, "回家", "返家"),
        [("go", "off")] = new(false, "响起", "响", "爆炸", "熄灭"),
        [("turn", "off")] = new(true, "关闭", "关掉", "关上", "关", "熄灭"),
        [("turn", "on")] = new(true, "打开", "开启", "开", "接通"),
        [("switch", "off")] = new(true, "关闭", "关掉", "关", "切断"),
        [("switch", "on")] = new(true, "打开", "开启", "接通", "开机"),
        [("shut", "down")] = new(true, "关闭", "关机", "关掉", "停机", "停业", "停止"),
        [("look", "up")] = new(true, "查找", "查询", "查阅", "查查", "查", "检索"),
        [("look", "after")] = new(false, "照顾", "照料", "看管", "照看"),
        [("look", "for")] = new(false, "寻找", "查找", "在找", "找"),
        [("log", "in")] = new(false, "登录", "登入"),
        [("log", "out")] = new(false, "退出", "登出", "注销"),
        [("sign", "in")] = new(false, "登录", "登入", "签到"),
        [("sign", "up")] = new(false, "报名", "注册", "订阅"),
        [("roll", "back")] = new(true, "回滚", "撤回", "回退", "恢复", "撤销", "撤消", "取消"),
        [("back", "up")] = new(true, "备份", "支持", "后退"),
        [("run", "out")] = new(false, "用完", "耗尽", "没有", "没", "用光", "用尽"),
        [("set", "up")] = new(true, "设置", "设立", "建立", "创建", "配置", "安装", "开设", "开户", "开"),
        [("give", "up")] = new(true, "放弃", "戒掉", "戒烟", "戒"),
        [("pick", "up")] = new(true, "拾起", "拿起", "捡起", "接听", "接", "领取"),
        [("call", "off")] = new(true, "取消", "终止", "叫停"),
        [("find", "out")] = new(true, "找出", "发现", "查明", "了解", "知道"),
        [("figure", "out")] = new(true, "弄清楚", "弄清", "找出", "搞清楚", "理解", "想出"),
        [("break", "down")] = new(false, "抛锚", "出故障", "故障", "坏", "分解", "崩溃"),
    };

    internal static void Resolve(string source, IReadOnlyList<WordSpan> words, string text,
        Dictionary<WordSpan, WordSpan> links, WordSpan[] anchors)
    {
        var tokens = words.Select(w => source.Substring(w.Start, w.Length).ToLowerInvariant()).ToArray();
        SeparateSubjects(source, words, tokens, text, links);
        HashSet<WordSpan>? boundaries = null;
        for (int i = 0; i + 1 < words.Count; i++)
        {
            if (tokens[i] is not ("one" or "two" or "three" or "new" or "old" or "this" or "that" or "not" or "no" or "never") &&
                Subject(tokens[i]) is null &&
                links.TryGetValue(words[i], out var left) && left.Length is 1 or 2 &&
                links.TryGetValue(words[i + 1], out var right) && right.Start == left.Start + left.Length &&
                (right.Length == 1 || (right.Length == 2 && text[right.Start + 1] is '上' or '下' or '里' or '中')) &&
                Adjacent(source, words[i], words[i + 1]) &&
                (boundaries ??= ChineseWordBoundaries.Find(text)).Contains((right.Start - 1, 2)))
            {
                // WHY: ICU splits 河床 / 上 even when the decoder split 河 / 床上.
                // The locative belongs to "on", outside the noun "river bed".
                var compound = (left.Start, left.Length + 1);
                links[words[i]] = links[words[i + 1]] = compound;
                links[(words[i].Start, words[i + 1].Start + words[i + 1].Length - words[i].Start)] = compound;
                continue;
            }

            foreach (var verb in OnDeviceTranslationEngine.EnumerateEnglishLemmaCandidates(tokens[i]))
            {
                for (int j = i + 1; j < Math.Min(i + 5, words.Count); j++)
                {
                    if (!Adjacent(source, words[j - 1], words[j])) break;
                    if (!Rules.TryGetValue((verb, tokens[j]), out var rule)) continue;
                    if (j > i + 1 && (!rule.Separable || !IsObject(tokens, i + 1, j))) continue;
                    int end = j;
                    if (verb == "run" && tokens[j] == "out")
                    {
                        if (j + 1 == words.Count || tokens[j + 1] != "of" || !Adjacent(source, words[j], words[j + 1])) continue;
                        end++;
                    }
                    var match = Match(text, rule, anchors[i], anchors[j]);
                    if (end != j && end + 1 < words.Count && Adjacent(source, words[end], words[end + 1]))
                    {
                        match ??= SplitNegativePrefix(text, words[end + 1], links);
                    }
                    if (match is not { } meaning) continue;
                    links[words[i]] = links[words[j]] = meaning;
                    if (end != j) links[words[end]] = meaning;
                    if (j == i + 1)
                        links[(words[i].Start, words[end].Start + words[end].Length - words[i].Start)] = meaning;
                    break;
                }
            }
        }
    }

    private static WordSpan? SplitNegativePrefix(string text, WordSpan word, Dictionary<WordSpan, WordSpan> links)
    {
        // WHY: "ran out of time" can become the single token 没时间.
        if (!links.TryGetValue(word, out var noun) || text[noun.Start] != '没') return null;
        int size = noun.Length > 1 && text[noun.Start + 1] == '有' ? 2 : 1;
        if (noun.Length <= size) return null;
        links[word] = (noun.Start + size, noun.Length - size);
        return (noun.Start, size);
    }

    private static string? Subject(string token) => token switch
    {
        "i" => "我", "we" => "我们", "you" => "你", "they" => "他们", "he" => "他", "she" => "她", "it" => "它",
        _ => null,
    };

    private static void SeparateSubjects(string source, IReadOnlyList<WordSpan> words, string[] tokens,
        string text, Dictionary<WordSpan, WordSpan> links)
    {
        // WHY: SentencePiece often emits a subject and verb together (我喜欢).
        // Split only with evidence from the adjacent English subject.
        for (int i = 0; i < words.Count; i++)
        {
            if (!links.TryGetValue(words[i], out var hit) || hit.Length < 2) continue;
            var part = text.AsSpan(hit.Start, hit.Length);
            if (i > 0 && tokens[i - 1] is "my" or "your" or "their" or "our" or "his" or "her" or "its" &&
                part[0] == '的' && Adjacent(source, words[i - 1], words[i]))
            {
                links[words[i]] = (hit.Start + 1, hit.Length - 1);
                continue;
            }

            int subject = i - 1;
            if (Subject(tokens[i]) is not null) subject = i;
            else if (tokens[i] is "can" or "could" or "would" or "will" or "should" &&
                i + 1 < tokens.Length && Subject(tokens[i + 1]) is not null) subject = i + 1;
            if (subject < 0 || Subject(tokens[subject]) is not { } prefix || !part.StartsWith(prefix, StringComparison.Ordinal))
                continue;
            int size = prefix.Length;
            if (part.Length > size && part[size] == '们') size++;
            if (part.Length == size) continue;
            if (subject == i)
            {
                links[words[i]] = (hit.Start, size);
                if (i > 0 && tokens[i - 1] is "can" or "could" && part[size..] is "能" or "可以" or "会" &&
                    Adjacent(source, words[i - 1], words[i]))
                    links.TryAdd(words[i - 1], (hit.Start + size, hit.Length - size));
            }
            else if (Adjacent(source, words[Math.Min(i, subject)], words[Math.Max(i, subject)]))
            {
                links.TryAdd(words[subject], (hit.Start, size));
                links[words[i]] = (hit.Start + size, hit.Length - size);
            }
        }
    }

    private static bool Adjacent(string source, WordSpan left, WordSpan right) =>
        source.AsSpan(left.Start + left.Length, right.Start - left.Start - left.Length).IsWhiteSpace();

    private static bool IsObject(string[] tokens, int start, int end) =>
        end == start + 1 ? tokens[start] is "it" or "them" or "him" or "her" or "me" or "us" or "this" or "that"
            : tokens[start] is "a" or "an" or "the" or "my" or "your" or "his" or "her" or "our" or "their" or "this" or "these";

    private static WordSpan? Match(string text, Rule rule, WordSpan left, WordSpan right)
    {
        WordSpan? chosen = null;
        foreach (var meaning in rule.Meanings)
        {
            int index = text.IndexOf(meaning, StringComparison.Ordinal);
            while (index >= 0)
            {
                bool Contains(WordSpan anchor) => anchor.Length > 0 &&
                    index <= anchor.Start && anchor.Start + anchor.Length <= index + meaning.Length;
                if (Contains(left) || Contains(right))
                {
                    // WHY: Prefer 关闭 over 关 at the same position, but two
                    // different actions in a sentence cannot share one link.
                    if (chosen is { } hit && (index >= hit.Start + hit.Length || hit.Start >= index + meaning.Length))
                        return null;
                    if (chosen is null || chosen.Value.Length < meaning.Length) chosen = (index, meaning.Length);
                }
                index = text.IndexOf(meaning, index + 1, StringComparison.Ordinal);
            }
        }
        return chosen;
    }
}
