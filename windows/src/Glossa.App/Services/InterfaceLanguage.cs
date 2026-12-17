using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.Services;

internal static class InterfaceLanguage
{
    public static int IndexOf(InterfaceLanguageMode mode) => mode switch
    {
        InterfaceLanguageMode.English => 1,
        InterfaceLanguageMode.SimplifiedChinese => 2,
        _ => 0
    };

    public static InterfaceLanguageMode? FromIndex(int index) => index switch
    {
        0 => InterfaceLanguageMode.System,
        1 => InterfaceLanguageMode.English,
        2 => InterfaceLanguageMode.SimplifiedChinese,
        _ => null
    };

    public static void Apply(InterfaceLanguageMode mode)
    {
        if (mode == InterfaceLanguageMode.System) UIStrings.ResetLanguageToSystem();
        else UIStrings.IsChinese = mode == InterfaceLanguageMode.SimplifiedChinese;
    }
}
