using Glossa.Core;

namespace Glossa.Capture;

public enum TriggerDecisionOutcome
{
    Pass = 0,
    Swallow = 1,
    Fire = 2,
}

public readonly record struct TriggerDecisionResult(
    TriggerDecisionOutcome Outcome,
    TriggerActionKind? ActionKind = null)
{
    public static readonly TriggerDecisionResult Pass = new(TriggerDecisionOutcome.Pass, null);
    public static readonly TriggerDecisionResult Swallow = new(TriggerDecisionOutcome.Swallow, null);
    public static TriggerDecisionResult Fire(TriggerActionKind kind) => new(TriggerDecisionOutcome.Fire, kind);

    public bool IsPass => Outcome == TriggerDecisionOutcome.Pass;
    public bool IsSwallow => Outcome == TriggerDecisionOutcome.Swallow;
    public bool IsFire => Outcome == TriggerDecisionOutcome.Fire;
}

public sealed record TriggerBindingSet(
    LogicalKeyChord? Primary = null,
    LogicalKeyChord? Anywhere = null,
    LogicalKeyChord? Input = null,
    LogicalKeyChord? Replace = null,
    LogicalKeyChord? Image = null,
    LogicalKeyChord? SelectText = null,
    LogicalKeyChord? Reopen = null)
{
    public static readonly TriggerBindingSet Empty = new();

    public static readonly TriggerBindingSet Defaults = new(
        Primary: new LogicalKeyChord("F5"),
        Anywhere: null,
        Input: new LogicalKeyChord("F5", Shift: true),
        Replace: new LogicalKeyChord("F8"),
        Image: new LogicalKeyChord("F6"),
        SelectText: new LogicalKeyChord("F6", Shift: true),
        Reopen: new LogicalKeyChord("F7"));

    public bool IsEmpty =>
        Primary is null &&
        Anywhere is null &&
        Input is null &&
        Replace is null &&
        Image is null &&
        SelectText is null &&
        Reopen is null;

    public static TriggerBindingSet From(TriggerKeys? keys)
    {
        if (keys is null)
        {
            return Empty;
        }

        return new TriggerBindingSet(
            Primary: CoerceChord(keys.Primary),
            Anywhere: CoerceChord(keys.Anywhere),
            Input: CoerceChord(keys.Input),
            Replace: CoerceChord(keys.Replace),
            Image: CoerceChord(keys.Image),
            SelectText: CoerceChord(keys.SelectText),
            Reopen: CoerceChord(keys.Reopen));
    }

    private static LogicalKeyChord? CoerceChord(object? raw) => raw switch
    {
        null => null,
        LogicalKeyChord chord => VirtualKeyMapper.NormalizeChord(chord),
        string text => VirtualKeyMapper.TryParseChord(text, out var parsed) ? parsed : null,
        _ => VirtualKeyMapper.TryParseChord(raw.ToString(), out var fallback) ? fallback : null,
    };
}

public static class VirtualKeyMapper
{
    public static bool IsModifierVirtualKey(uint vkCode) => vkCode is
        NativeMethods.VK_SHIFT or NativeMethods.VK_LSHIFT or NativeMethods.VK_RSHIFT or
        NativeMethods.VK_CONTROL or NativeMethods.VK_LCONTROL or NativeMethods.VK_RCONTROL or
        NativeMethods.VK_MENU or NativeMethods.VK_LMENU or NativeMethods.VK_RMENU or
        NativeMethods.VK_LWIN or NativeMethods.VK_RWIN;

    public static string? VirtualKeyToCanonicalKey(uint vkCode)
    {
        if (vkCode is >= 0x41 and <= 0x5A)
        {
            return ((char)vkCode).ToString();
        }

        if (vkCode is >= 0x30 and <= 0x39)
        {
            return ((char)vkCode).ToString();
        }

        if (vkCode is >= 0x70 and <= 0x87)
        {
            int fnNumber = (int)(vkCode - 0x70 + 1);
            return $"F{fnNumber}";
        }

        if (vkCode is >= 0x60 and <= 0x69)
        {
            int numpadDigit = (int)(vkCode - 0x60);
            return numpadDigit.ToString();
        }

        return vkCode switch
        {
            NativeMethods.VK_SPACE => "Space",
            NativeMethods.VK_TAB => "Tab",
            NativeMethods.VK_RETURN => "Enter",
            NativeMethods.VK_ESCAPE => "Escape",
            NativeMethods.VK_BACK => "Backspace",
            NativeMethods.VK_DELETE => "Delete",
            NativeMethods.VK_INSERT => "Insert",
            NativeMethods.VK_HOME => "Home",
            NativeMethods.VK_END => "End",
            NativeMethods.VK_PRIOR => "PageUp",
            NativeMethods.VK_NEXT => "PageDown",
            NativeMethods.VK_LEFT => "Left",
            NativeMethods.VK_UP => "Up",
            NativeMethods.VK_RIGHT => "Right",
            NativeMethods.VK_DOWN => "Down",
            NativeMethods.VK_SNAPSHOT => "PrintScreen",
            NativeMethods.VK_PAUSE => "Pause",
            0xBA => ";",
            0xBB => "=",
            0xBC => ",",
            0xBD => "-",
            0xBE => ".",
            0xBF => "/",
            0xC0 => "`",
            0xDB => "[",
            0xDC => "\\",
            0xDD => "]",
            0xDE => "'",
            _ => null,
        };
    }

    public static bool TryToVirtualKey(string? key, out uint vkCode)
    {
        vkCode = 0;
        if (string.IsNullOrWhiteSpace(key))
        {
            return false;
        }

        string canonical = CanonicalizeKeyToken(key.Trim());
        if (canonical.Length == 1)
        {
            char ch = canonical[0];
            if (ch is >= 'A' and <= 'Z')
            {
                vkCode = ch;
                return true;
            }

            if (ch is >= '0' and <= '9')
            {
                vkCode = ch;
                return true;
            }

            vkCode = ch switch
            {
                ';' => 0xBA,
                '=' => 0xBB,
                ',' => 0xBC,
                '-' => 0xBD,
                '.' => 0xBE,
                '/' => 0xBF,
                '`' => 0xC0,
                '[' => 0xDB,
                '\\' => 0xDC,
                ']' => 0xDD,
                '\'' => 0xDE,
                _ => 0,
            };
            return vkCode != 0;
        }

        if (canonical.Length is 2 or 3 &&
            (canonical[0] == 'F' || canonical[0] == 'f') &&
            int.TryParse(canonical.AsSpan(1), out int fn) &&
            fn is >= 1 and <= 24)
        {
            vkCode = (uint)(0x70 + fn - 1);
            return true;
        }

        vkCode = canonical switch
        {
            "Space" => NativeMethods.VK_SPACE,
            "Tab" => NativeMethods.VK_TAB,
            "Enter" => NativeMethods.VK_RETURN,
            "Escape" => NativeMethods.VK_ESCAPE,
            "Backspace" => NativeMethods.VK_BACK,
            "Delete" => NativeMethods.VK_DELETE,
            "Insert" => NativeMethods.VK_INSERT,
            "Home" => NativeMethods.VK_HOME,
            "End" => NativeMethods.VK_END,
            "PageUp" => NativeMethods.VK_PRIOR,
            "PageDown" => NativeMethods.VK_NEXT,
            "Left" => NativeMethods.VK_LEFT,
            "Up" => NativeMethods.VK_UP,
            "Right" => NativeMethods.VK_RIGHT,
            "Down" => NativeMethods.VK_DOWN,
            "PrintScreen" => NativeMethods.VK_SNAPSHOT,
            "Pause" => NativeMethods.VK_PAUSE,
            _ => 0,
        };
        return vkCode != 0;
    }

    public static bool CanUseKernelHotKey(LogicalKeyChord? chord)
    {
        var normalized = NormalizeChord(chord);
        if (normalized is null || IsPlainCharacterChord(normalized))
        {
            return false;
        }

        // WHY: Windows reserves unmodified F12 for debuggers; keep it on the low-level hook path.
        if (!normalized.HasModifiers && string.Equals(normalized.Key, "F12", StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        // WHY: Glossa simulates Ctrl+A/C/V/E/K/U/Y, Ctrl+Shift+A/C/V, Shift+Insert, and navigation/editing keys for capture and writing; WM_HOTKEY ignores SelfInjectedExtraInfo.
        if (normalized.Ctrl && !normalized.Alt && !normalized.Win &&
            ((!normalized.Shift &&
              (string.Equals(normalized.Key, "A", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(normalized.Key, "C", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(normalized.Key, "E", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(normalized.Key, "K", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(normalized.Key, "U", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(normalized.Key, "V", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(normalized.Key, "Y", StringComparison.OrdinalIgnoreCase))) ||
             (normalized.Shift &&
              (string.Equals(normalized.Key, "A", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(normalized.Key, "C", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(normalized.Key, "V", StringComparison.OrdinalIgnoreCase)))))
        {
            return false;
        }

        if (normalized.Shift && !normalized.Ctrl && !normalized.Alt && !normalized.Win &&
            string.Equals(normalized.Key, "Insert", StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        if (!normalized.HasModifiers &&
            (string.Equals(normalized.Key, "Left", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Right", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Up", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Down", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Home", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "End", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Back", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Backspace", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Delete", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Enter", StringComparison.OrdinalIgnoreCase) ||
             string.Equals(normalized.Key, "Return", StringComparison.OrdinalIgnoreCase)))
        {
            return false;
        }

        // WHY: Digit chords match both top-row (0x30-0x39) and numpad (0x60-0x69) virtual keys via WH_KEYBOARD_LL.
        if (normalized.Key.Length == 1 && char.IsAsciiDigit(normalized.Key[0]))
        {
            return false;
        }

        return TryToVirtualKey(normalized.Key, out _);
    }

    public static uint ToHotKeyModifiers(LogicalKeyChord chord)
    {
        uint mods = NativeMethods.MOD_NOREPEAT;
        if (chord.Alt) mods |= NativeMethods.MOD_ALT;
        if (chord.Ctrl) mods |= NativeMethods.MOD_CONTROL;
        if (chord.Shift) mods |= NativeMethods.MOD_SHIFT;
        if (chord.Win) mods |= NativeMethods.MOD_WIN;
        return mods;
    }

    public static LogicalKeyChord? FromVirtualKey(
        uint vkCode,
        bool shift = false,
        bool ctrl = false,
        bool alt = false,
        bool win = false)
    {
        if (IsModifierVirtualKey(vkCode))
        {
            return null;
        }

        string? keyName = VirtualKeyToCanonicalKey(vkCode);
        return keyName is null ? null : new LogicalKeyChord(keyName, Shift: shift, Ctrl: ctrl, Alt: alt, Win: win);
    }

    public static LogicalKeyChord? NormalizeChord(LogicalKeyChord? chord)
    {
        if (chord is null || string.IsNullOrWhiteSpace(chord.Key))
        {
            return null;
        }

        string canonical = CanonicalizeKeyToken(chord.Key.Trim());
        return string.IsNullOrEmpty(canonical)
            ? null
            : new LogicalKeyChord(canonical, chord.Shift, chord.Ctrl, chord.Alt, chord.Win);
    }

    public static bool TryParseChord(string? text, out LogicalKeyChord? chord)
    {
        chord = null;
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }

        bool shift = false, ctrl = false, alt = false, win = false;
        string? mainKey = null;

        string[] parts = text.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        foreach (string part in parts)
        {
            switch (part.ToUpperInvariant())
            {
                case "SHIFT" or "⇧":
                    shift = true;
                    break;
                case "CTRL" or "CONTROL" or "⌃":
                    ctrl = true;
                    break;
                case "ALT" or "OPTION" or "OPT" or "⌥":
                    alt = true;
                    break;
                case "WIN" or "WINDOWS" or "SUPER" or "CMD" or "COMMAND" or "⌘":
                    win = true;
                    break;
                default:
                    mainKey = CanonicalizeKeyToken(part);
                    break;
            }
        }

        if (string.IsNullOrEmpty(mainKey))
        {
            return false;
        }

        chord = new LogicalKeyChord(mainKey, Shift: shift, Ctrl: ctrl, Alt: alt, Win: win);
        return true;
    }

    public static bool IsPlainCharacterChord(LogicalKeyChord chord)
    {
        // WHY: An unmodified character shortcut must not steal text input.
        return chord.IsPlainCharacterKey;
    }

    private static string CanonicalizeKeyToken(string token)
    {
        if (token.Length == 1)
        {
            char ch = token[0];
            return char.IsLetter(ch) ? char.ToUpperInvariant(ch).ToString() : ch.ToString();
        }

        if ((token[0] == 'f' || token[0] == 'F') &&
            int.TryParse(token.AsSpan(1), out int fn) &&
            fn is >= 1 and <= 24)
        {
            return $"F{fn}";
        }

        return token.ToUpperInvariant() switch
        {
            "ESC" or "ESCAPE" => "Escape",
            "RETURN" or "ENTER" => "Enter",
            "SPACE" or "SPACEBAR" => "Space",
            "TAB" => "Tab",
            "BACKSPACE" or "BKSP" => "Backspace",
            "DEL" or "DELETE" => "Delete",
            "INS" or "INSERT" => "Insert",
            "PGUP" or "PAGEUP" => "PageUp",
            "PGDN" or "PAGEDOWN" => "PageDown",
            "HOME" => "Home",
            "END" => "End",
            "LEFT" => "Left",
            "RIGHT" => "Right",
            "UP" => "Up",
            "DOWN" => "Down",
            "PRTSC" or "PRINTSCREEN" => "PrintScreen",
            "PAUSE" => "Pause",
            _ => token,
        };
    }
}

public static class TriggerDecision
{
    public static TriggerDecisionResult Decide(
        LogicalKeyChord pressed,
        TriggerKeys keys,
        FocusSnapshot focusSnapshot,
        bool canReopenLastCapture = true,
        bool isAutoRepeat = false,
        bool repeatOfSwallowed = false) =>
        Decide(
            pressed,
            TriggerBindingSet.From(keys),
            () => focusSnapshot,
            canReopenLastCapture,
            isAutoRepeat,
            repeatOfSwallowed);

    public static TriggerDecisionResult Decide(
        LogicalKeyChord pressed,
        TriggerBindingSet bindings,
        FocusSnapshot focusSnapshot,
        bool canReopenLastCapture = true,
        bool isAutoRepeat = false,
        bool repeatOfSwallowed = false) =>
        Decide(
            pressed,
            bindings,
            () => focusSnapshot,
            canReopenLastCapture,
            isAutoRepeat,
            repeatOfSwallowed);

    public static TriggerDecisionResult Decide(
        LogicalKeyChord pressed,
        TriggerBindingSet bindings,
        Func<FocusSnapshot> getFocusSnapshot,
        bool canReopenLastCapture = true,
        bool isAutoRepeat = false,
        bool repeatOfSwallowed = false)
    {
        var normalized = VirtualKeyMapper.NormalizeChord(pressed);
        if (normalized is null || bindings.IsEmpty)
        {
            return TriggerDecisionResult.Pass;
        }

        TriggerActionKind kind;
        if (Matches(normalized, bindings.Image))
        {
            kind = TriggerActionKind.TranslateImage;
        }
        else if (Matches(normalized, bindings.Anywhere) || Matches(normalized, bindings.Primary))
        {
            kind = TriggerActionKind.Translate;
        }
        else if (Matches(normalized, bindings.Input))
        {
            kind = TriggerActionKind.EnterText;
        }
        else if (Matches(normalized, bindings.Replace))
        {
            kind = TriggerActionKind.ReplaceText;
        }
        else if (canReopenLastCapture && Matches(normalized, bindings.Reopen))
        {
            kind = TriggerActionKind.ReopenLastCapture;
        }
        else if (Matches(normalized, bindings.SelectText))
        {
            kind = TriggerActionKind.SelectImageText;
        }
        else
        {
            return TriggerDecisionResult.Pass;
        }

        if (isAutoRepeat)
        {
            return repeatOfSwallowed
                ? TriggerDecisionResult.Swallow
                : TriggerDecisionResult.Pass;
        }

        if (VirtualKeyMapper.IsPlainCharacterChord(normalized))
        {
            var focus = getFocusSnapshot();
            if (focus.IsEditableInput || focus.IsImeComposing)
            {
                return TriggerDecisionResult.Pass;
            }
        }

        return TriggerDecisionResult.Fire(kind);
    }

    public static bool Matches(LogicalKeyChord pressed, LogicalKeyChord? target)
    {
        if (target is null)
        {
            return false;
        }

        return string.Equals(pressed.Key, target.Key, StringComparison.OrdinalIgnoreCase) &&
               pressed.Shift == target.Shift &&
               pressed.Ctrl == target.Ctrl &&
               pressed.Alt == target.Alt &&
               pressed.Win == target.Win;
    }
}
