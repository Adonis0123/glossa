using System.Text;

namespace Glossa.Core;

public static class SentenceLocator
{
    private static readonly HashSet<string> CommonAbbreviations = new(StringComparer.OrdinalIgnoreCase)
    {
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "vs", "etc", "e.g", "i.e", "st", "no", "fig", "inc", "ltd", "co",
    };

    // WHY: Chinese text rarely includes spaces to mark word boundaries.
    private static readonly HashSet<char> CjkSingleCharParticles =
    [
        '的', '了', '着', '过', '在', '有', '是', '和', '与', '或', '把', '被', '给', '向', '从', '到', '对',
        '为', '以', '及', '也', '都', '就', '才', '又', '还', '只', '不', '没', '很', '太', '更', '最',
        '吗', '呢', '吧', '啊', '呀', '哦', '嘛', '我', '你', '他', '她', '它', '这', '那', '哪', '谁',
        '会', '能', '可', '要', '想', '去', '来', '上', '下', '里', '外', '中', '内', '前', '后',
    ];

    private static readonly HashSet<string> CjkKnownWords = new(StringComparer.Ordinal)
    {
        "第一", "第二", "第三", "一句话", "第一句", "第二句", "句话", "里面", "外面", "翻译", "译文", "原文",
        "原句", "返回", "选择", "文件", "设置", "通用", "引擎", "快捷键", "截图", "图片", "隐私", "朗读",
        "更新", "欢迎", "使用", "会议", "开始", "结束", "取消", "重试", "复制", "已复制", "粘贴", "保存",
        "打开", "关闭", "自动", "检测", "简体", "繁体", "中文", "英文", "英语", "日语", "韩语", "法语",
        "德语", "西班牙语", "语言", "语言包", "离线", "本地", "本机", "预览", "试译", "鼠标", "屏幕",
        "区域", "窗口", "浮窗", "预订", "座位", "靠窗", "车票", "火车", "站台", "隧道", "列车员",
        "鸭子", "躲开", "苹果", "重启", "服务", "日志", "错误", "网络", "超时", "未配置", "权限",
        "管理员", "剪贴板", "历史", "模型", "密钥", "登录", "退出", "账号", "文字", "识别", "对照",
        "这是", "那是", "可以", "不能", "需要", "已经", "正在", "等待", "完成", "失败", "成功",
        "今天", "明天", "昨天", "现在", "时间", "问题", "结果", "内容", "消息", "提示", "帮助",
        "日本語", "中国語", "英語", "翻訳",
        "自动检测", "简体中文", "繁体中文", "离线翻译", "重新翻译", "复制译文", "复制原文", "设为默认",
        "人工智能", "操作系统", "应用程序", "分布式", "计算机", "浏览器", "服务器", "客户端", "数据库",
        "系统", "程序", "应用", "网页", "页面", "文档", "段落", "句子", "单词", "词条", "上下文",
        "下载", "安装", "升级", "版本", "发布", "代码", "分支", "提交", "合并", "构建", "编译", "测试",
        "速度", "质量", "准确", "准确度", "体验", "性能", "延迟", "内存", "缓存", "线程", "进程",
        "接口", "请求", "响应", "数据", "配置", "参数", "选项", "默认", "当前", "状态", "连接", "断开",
        "机会", "值得", "把握", "利用", "自信", "信心", "行动", "强化", "增强", "交易", "市场", "价格",
        "按钮", "菜单", "标题", "列表", "表格", "输入", "输出", "搜索", "查找", "替换", "删除", "移除",
        "新增", "修改", "编辑", "确认", "确定", "返回", "前进", "刷新", "加载", "悬停", "选中", "选区",
    };

    public static SourceText? Locate(string text, int index) => SourceText(text, index);

    // WHY: A click addresses the original buffer, even when it contains more
    // words than an engine can align or several copies of the same sentence.
    public static (int Start, int Length)? WordRangeAt(string text, int index)
    {
        if (string.IsNullOrEmpty(text) || index < 0 || index >= text.Length)
        {
            return null;
        }

        // WHY: A hit on the low surrogate still belongs to the complete Unicode scalar.
        if (char.IsLowSurrogate(text[index]) && index > 0 && char.IsHighSurrogate(text[index - 1]))
        {
            index--;
        }

        var word = FindLatinWord(text, index) ?? FindTokenWord(text, index);
        return word is { } span ? (span.Start, span.End - span.Start) : null;
    }

    public static SourceText? SourceText(string text, int index)
    {
        if (WordRangeAt(text, index) is not { } range) return null;
        var wordStart = range.Start;
        var wordEnd = range.Start + range.Length;
        var (sentStart, sentEnd) = FindSentenceRange(text, wordStart);

        // WHY: Abbreviations can place apparent sentence boundaries inside words.
        if (wordStart < sentStart) sentStart = wordStart;
        if (wordEnd > sentEnd) sentEnd = wordEnd;

        var (trimStart, trimEnd) = TrimRange(text, sentStart, sentEnd);
        if (trimStart > wordStart || wordEnd > trimEnd || trimStart >= trimEnd)
        {
            return null;
        }

        var sentenceText = text[trimStart..trimEnd];
        var focusStart = wordStart - trimStart;
        var focusLength = wordEnd - wordStart;
        return new SourceText(sentenceText, LookupOrigin.Hover, (focusStart, focusLength));
    }

    public static IReadOnlyList<(int Start, int Length)> WordRanges(string text)
    {
        if (string.IsNullOrEmpty(text) || Encoding.UTF8.GetByteCount(text) > 2048)
        {
            return [];
        }

        var ranges = new List<(int Start, int Length)>();
        var i = 0;
        while (i < text.Length)
        {
            if (FindLatinWord(text, i) is { } latin && latin.Start >= i)
            {
                ranges.Add((latin.Start, latin.End - latin.Start));
                if (ranges.Count > TranslationAnswer.WordLimit)
                {
                    return [];
                }
                i = latin.End;
                continue;
            }

            var ch = text[i];
            var codePoint = char.IsHighSurrogate(ch) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1])
                ? char.ConvertToUtf32(ch, text[i + 1])
                : ch;
            var charLen = codePoint > 0xFFFF ? 2 : 1;

            if (TargetLanguageRule.IsHan(codePoint))
            {
                var runEnd = i + charLen;
                while (runEnd < text.Length)
                {
                    var nextCp = char.IsHighSurrogate(text[runEnd]) && runEnd + 1 < text.Length && char.IsLowSurrogate(text[runEnd + 1])
                        ? char.ConvertToUtf32(text[runEnd], text[runEnd + 1])
                        : text[runEnd];
                    if (!TargetLanguageRule.IsHan(nextCp))
                    {
                        break;
                    }
                    runEnd += nextCp > 0xFFFF ? 2 : 1;
                }

                foreach (var seg in SegmentHanRun(text, i, runEnd))
                {
                    ranges.Add((seg.Start, seg.End - seg.Start));
                    if (ranges.Count > TranslationAnswer.WordLimit)
                    {
                        return [];
                    }
                }
                i = runEnd;
                continue;
            }

            if (TargetLanguageRule.IsKana(codePoint) || TargetLanguageRule.IsHangul(codePoint))
            {
                var token = FindTokenWord(text, i);
                if (token is { } tk)
                {
                    ranges.Add((tk.Start, tk.End - tk.Start));
                    if (ranges.Count > TranslationAnswer.WordLimit)
                    {
                        return [];
                    }
                    i = tk.End;
                    continue;
                }
            }

            if (char.IsLetter(ch))
            {
                var end = i + charLen;
                while (end < text.Length && (IsNonCjkWordChar(text[end]) ||
                       (IsConnector(text[end]) && end + 1 < text.Length && IsNonCjkWordChar(text[end + 1]))))
                {
                    end++;
                }
                ranges.Add((i, end - i));
                if (ranges.Count > TranslationAnswer.WordLimit)
                {
                    return [];
                }
                i = end;
                continue;
            }

            i += charLen;
        }

        return ranges.Count <= TranslationAnswer.WordLimit ? ranges : [];
    }

    private static (int Start, int End)? FindLatinWord(string text, int index)
    {
        if (!IsAsciiLetter(text[index]))
        {
            if (!(IsConnector(text[index]) &&
                  index > 0 &&
                  index + 1 < text.Length &&
                  IsAsciiLetter(text[index - 1]) &&
                  IsAsciiLetter(text[index + 1])))
            {
                return null;
            }
        }

        var lower = index;
        var upper = index + 1;

        while (lower > 0)
        {
            var prev = lower - 1;
            var c = text[prev];
            if (IsAsciiLetter(c))
            {
                lower = prev;
            }
            else if (IsConnector(c) && prev > 0 && IsAsciiLetter(text[prev - 1]))
            {
                lower = prev - 1;
            }
            else
            {
                if (IsNonCjkLetterOrDigitOrUnderscore(text, prev))
                {
                    return null;
                }
                break;
            }
        }

        while (upper < text.Length)
        {
            var c = text[upper];
            if (IsAsciiLetter(c))
            {
                upper++;
            }
            else if (IsConnector(c) && upper + 1 < text.Length && IsAsciiLetter(text[upper + 1]))
            {
                upper += 2;
            }
            else
            {
                if (IsNonCjkLetterOrDigitOrUnderscore(text, upper))
                {
                    return null;
                }
                break;
            }
        }

        if (!IsAsciiLetter(text[lower]) || !IsAsciiLetter(text[upper - 1]))
        {
            return null;
        }

        return (lower, upper);
    }

    // WHY: Neighboring CJK characters mark the edges of an ASCII identifier.
    private static bool IsNonCjkLetterOrDigitOrUnderscore(string text, int pos)
    {
        var c = text[pos];
        if (c == '_' || char.IsDigit(c))
        {
            return true;
        }

        if (!char.IsLetter(c))
        {
            return false;
        }

        int cp;
        if (char.IsHighSurrogate(c) && pos + 1 < text.Length && char.IsLowSurrogate(text[pos + 1]))
        {
            cp = char.ConvertToUtf32(c, text[pos + 1]);
        }
        else if (char.IsLowSurrogate(c) && pos > 0 && char.IsHighSurrogate(text[pos - 1]))
        {
            cp = char.ConvertToUtf32(text[pos - 1], c);
        }
        else
        {
            cp = c;
        }

        if (TargetLanguageRule.IsHan(cp) || TargetLanguageRule.IsKana(cp) || TargetLanguageRule.IsHangul(cp))
        {
            return false;
        }

        return true;
    }

    private static (int Start, int End)? FindTokenWord(string text, int index)
    {
        var c = text[index];
        var cp = char.IsHighSurrogate(c) && index + 1 < text.Length && char.IsLowSurrogate(text[index + 1])
            ? char.ConvertToUtf32(c, text[index + 1])
            : c;

        if (!Rune.TryCreate(cp, out var rune) || (!Rune.IsLetter(rune) && !Rune.IsDigit(rune)))
        {
            return null;
        }

        if (TargetLanguageRule.IsHan(cp))
        {
            var runStart = index;
            while (runStart > 0)
            {
                var prevLen = char.IsLowSurrogate(text[runStart - 1]) && runStart >= 2 && char.IsHighSurrogate(text[runStart - 2]) ? 2 : 1;
                var prevPos = runStart - prevLen;
                var prevCp = prevLen == 2 ? char.ConvertToUtf32(text[prevPos], text[prevPos + 1]) : text[prevPos];
                if (!TargetLanguageRule.IsHan(prevCp))
                {
                    break;
                }
                runStart = prevPos;
            }

            var runEnd = index + (cp > 0xFFFF ? 2 : 1);
            while (runEnd < text.Length)
            {
                var nextCp = char.IsHighSurrogate(text[runEnd]) && runEnd + 1 < text.Length && char.IsLowSurrogate(text[runEnd + 1])
                    ? char.ConvertToUtf32(text[runEnd], text[runEnd + 1])
                    : text[runEnd];
                if (!TargetLanguageRule.IsHan(nextCp))
                {
                    break;
                }
                runEnd += nextCp > 0xFFFF ? 2 : 1;
            }

            foreach (var seg in SegmentHanRun(text, runStart, runEnd))
            {
                if (index >= seg.Start && index < seg.End)
                {
                    return seg;
                }
            }

            return (index, index + (cp > 0xFFFF ? 2 : 1));
        }

        if (TargetLanguageRule.IsKana(cp))
        {
            var isKatakana = cp is (>= 0x30A0 and <= 0x30FF) or (>= 0xFF65 and <= 0xFF9F);
            var start = index;
            while (start > 0)
            {
                var prev = text[start - 1];
                var prevKatakana = prev is (>= '\u30A0' and <= '\u30FF') or (>= '\uFF65' and <= '\uFF9F');
                if (!TargetLanguageRule.IsKana(prev) || prevKatakana != isKatakana)
                {
                    break;
                }
                start--;
            }

            var end = index + 1;
            while (end < text.Length)
            {
                var next = text[end];
                var nextKatakana = next is (>= '\u30A0' and <= '\u30FF') or (>= '\uFF65' and <= '\uFF9F');
                if (!TargetLanguageRule.IsKana(next) || nextKatakana != isKatakana)
                {
                    break;
                }
                end++;
            }

            return (start, end);
        }

        if (TargetLanguageRule.IsHangul(cp))
        {
            var start = index;
            while (start > 0 && TargetLanguageRule.IsHangul(text[start - 1])) start--;
            var end = index + 1;
            while (end < text.Length && TargetLanguageRule.IsHangul(text[end])) end++;
            return (start, end);
        }

        var lower = index;
        while (lower > 0)
        {
            if (IsNonCjkWordChar(text[lower - 1]))
            {
                lower--;
            }
            else if (IsConnector(text[lower - 1]) && lower >= 2 && IsNonCjkWordChar(text[lower - 2]))
            {
                lower -= 2;
            }
            else
            {
                break;
            }
        }

        var upper = index + (cp > 0xFFFF ? 2 : 1);
        while (upper < text.Length)
        {
            if (IsNonCjkWordChar(text[upper]))
            {
                upper++;
            }
            else if (IsConnector(text[upper]) && upper + 1 < text.Length && IsNonCjkWordChar(text[upper + 1]))
            {
                upper += 2;
            }
            else
            {
                break;
            }
        }

        return (lower, upper);
    }

    private static List<(int Start, int End)> SegmentHanRun(string text, int start, int end)
    {
        var result = new List<(int Start, int End)>();
        var pos = start;

        while (pos < end)
        {
            var matchedLen = 0;
            for (var len = Math.Min(4, end - pos); len >= 2; len--)
            {
                if (CjkKnownWords.Contains(text.Substring(pos, len)))
                {
                    matchedLen = len;
                    break;
                }
            }

            if (matchedLen > 0)
            {
                result.Add((pos, pos + matchedLen));
                pos += matchedLen;
                continue;
            }

            var ch = text[pos];
            var charLen = char.IsHighSurrogate(ch) && pos + 1 < end && char.IsLowSurrogate(text[pos + 1]) ? 2 : 1;

            if (charLen == 1 && CjkSingleCharParticles.Contains(ch))
            {
                result.Add((pos, pos + 1));
                pos += 1;
                continue;
            }

            // WHY: Consuming both characters here would split a known word starting at the second one.
            var nextPos = pos + charLen;
            if (nextPos >= end)
            {
                result.Add((pos, end));
                break;
            }

            var nextStartsKnown = false;
            for (var len = Math.Min(4, end - nextPos); len >= 2; len--)
            {
                if (CjkKnownWords.Contains(text.Substring(nextPos, len)))
                {
                    nextStartsKnown = true;
                    break;
                }
            }

            var nextCh = text[nextPos];
            var nextLen = char.IsHighSurrogate(nextCh) && nextPos + 1 < end && char.IsLowSurrogate(text[nextPos + 1]) ? 2 : 1;
            var nextIsParticle = nextLen == 1 && CjkSingleCharParticles.Contains(nextCh);

            if (nextStartsKnown || nextIsParticle)
            {
                result.Add((pos, nextPos));
                pos = nextPos;
            }
            else
            {
                result.Add((pos, nextPos + nextLen));
                pos = nextPos + nextLen;
            }
        }

        return result;
    }

    private static (int Start, int End) FindSentenceRange(string text, int index)
    {
        var boundaries = new List<int> { 0 };
        var i = 0;
        while (i < text.Length)
        {
            var c = text[i];
            if (c is '\n' or '\r')
            {
                var next = i + 1;
                if (c == '\r' && next < text.Length && text[next] == '\n')
                {
                    next++;
                }
                boundaries.Add(next);
                i = next;
                continue;
            }

            if (c is '。' or '！' or '？')
            {
                var next = AdvancePastClosingQuotes(text, i + 1);
                boundaries.Add(next);
                i = next;
                continue;
            }

            if (c is '.' or '!' or '?')
            {
                if (IsAsciiSentenceEnd(text, i))
                {
                    var next = AdvancePastClosingQuotes(text, i + 1);
                    while (next < text.Length && text[next] is ' ' or '\t')
                    {
                        next++;
                    }
                    boundaries.Add(next);
                    i = next;
                    continue;
                }
            }

            i++;
        }

        if (boundaries[^1] != text.Length)
        {
            boundaries.Add(text.Length);
        }

        for (var b = 0; b < boundaries.Count - 1; b++)
        {
            var s = boundaries[b];
            var e = boundaries[b + 1];
            if (index >= s && index < e)
            {
                return (s, e);
            }
        }

        return (0, text.Length);
    }

    private static bool IsAsciiSentenceEnd(string text, int pos)
    {
        var c = text[pos];
        if (pos + 1 < text.Length && text[pos + 1] is '.' or '!' or '?')
        {
            return false;
        }

        if (c == '.')
        {
            if (pos > 0 && pos + 1 < text.Length && char.IsDigit(text[pos - 1]) && char.IsDigit(text[pos + 1]))
            {
                return false;
            }

            if (pos + 1 < text.Length && (char.IsLetterOrDigit(text[pos + 1]) || text[pos + 1] is '/' or '_' or '-'))
            {
                return false;
            }

            var wordStart = pos;
            while (wordStart > 0 && (char.IsAsciiLetter(text[wordStart - 1]) || text[wordStart - 1] == '.'))
            {
                wordStart--;
            }
            var preceding = text[wordStart..pos].Trim('.');
            if (CommonAbbreviations.Contains(preceding))
            {
                return false;
            }
        }

        var afterClose = AdvancePastClosingQuotes(text, pos + 1);
        if (afterClose >= text.Length)
        {
            return true;
        }

        return char.IsWhiteSpace(text[afterClose]) || TargetLanguageRule.IsHan(text[afterClose]);
    }

    private static int AdvancePastClosingQuotes(string text, int pos)
    {
        while (pos < text.Length && text[pos] is '"' or '\'' or '”' or '’' or ')' or ']' or '」' or '』' or '）')
        {
            pos++;
        }
        return pos;
    }

    private static (int Start, int End) TrimRange(string text, int start, int end)
    {
        while (start < end && char.IsWhiteSpace(text[start]))
        {
            start++;
        }

        while (end > start && char.IsWhiteSpace(text[end - 1]))
        {
            end--;
        }

        return (start, end);
    }

    private static bool IsAsciiLetter(char c) => (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z');

    private static bool IsConnector(char c) => c is '-' or '\u2010' or '\u2011' or '\'' or '\u2019';

    private static bool IsNonCjkWordChar(char c) =>
        (char.IsLetterOrDigit(c) || c == '_') &&
        !TargetLanguageRule.IsHan(c) &&
        !TargetLanguageRule.IsKana(c) &&
        !TargetLanguageRule.IsHangul(c);
}
