using System.Runtime.InteropServices;
using WordSpan = (int Start, int Length);

namespace Glossa.Engines;

internal static class ChineseWordBoundaries
{
    // WHY: Windows ships the ICU dictionary for Chinese word breaks. The text
    // must stay pinned until the last iterator call, including ubrk_close.
    internal static HashSet<WordSpan> Find(string text)
    {
        var boundaries = new HashSet<WordSpan>();
        var pinned = GCHandle.Alloc(text, GCHandleType.Pinned);
        try
        {
            int status = 0;
            nint iterator = ubrk_open(1, "zh", pinned.AddrOfPinnedObject(), text.Length, ref status);
            if (iterator == 0) return boundaries;
            try
            {
                if (status > 0) return boundaries;
                int start = 0;
                for (int end = ubrk_next(iterator); end > start && end <= text.Length; end = ubrk_next(iterator))
                {
                    boundaries.Add((start, end - start));
                    start = end;
                }
            }
            finally { ubrk_close(iterator); }
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException)
        {
            // WHY: On older versions of Windows, keep the original token boundaries.
            boundaries.Clear();
        }
        finally { pinned.Free(); }
        return boundaries;
    }

    [DllImport("icu.dll", CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern nint ubrk_open(int type, string locale, nint text, int length, ref int status);

    [DllImport("icu.dll", CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int ubrk_next(nint iterator);

    [DllImport("icu.dll", CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern void ubrk_close(nint iterator);
}
