using System.Windows.Automation;

namespace Glossa.Capture;

internal static class UiaTextProbe
{
    // WHY: Retrieve these properties in one provider round-trip per element.
    // Never cache names, values or the contents of a text range between requests.
    internal static CacheRequest CreateRequest()
    {
        var request = new CacheRequest { TreeScope = TreeScope.Element };
        request.Add(AutomationElement.ProcessIdProperty);
        request.Add(AutomationElement.IsPasswordProperty);
        request.Add(AutomationElement.ControlTypeProperty);
        request.Add(AutomationElement.ClassNameProperty);
        request.Add(AutomationElement.AutomationIdProperty);
        request.Add(TextPattern.Pattern);
        return request;
    }

    // WHY: A child can expose readable text while its container reports IsPassword.
    // Inspect the whole path before letting any caller read the first text range.
    internal static List<AutomationElement>? UnprotectedPath(
        AutomationElement start, CacheRequest request, int maxDepth, uint expectedPid)
    {
        var path = new List<AutomationElement>();
        var walker = TreeWalker.ControlViewWalker;
        AutomationElement? cursor = start;
        for (int depth = 0; depth < maxDepth && cursor is not null; depth++)
        {
            var current = cursor.Cached;
            if (current.IsPassword) return null;
            if (expectedPid != 0 && current.ProcessId != 0 && (uint)current.ProcessId != expectedPid) break;
            path.Add(cursor);
            if (current.ControlType == ControlType.Window) break;
            cursor = walker.GetParent(cursor, request);
        }

        return path;
    }
}
