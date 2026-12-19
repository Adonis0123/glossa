using Glossa.App.Services;
using Velopack;

namespace Glossa.App;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        CliOptions options;
        try
        {
            options = CliOptions.Parse(args);
        }
        catch (ArgumentException error)
        {
            Console.Error.WriteLine(error.Message);
            return 2;
        }

        if (options.IsNativeMessagingHost)
        {
            return BrowserExtensionHost.RunStdioHost(options.NativeMessagingOrigin);
        }

        if (!options.IsPreviewMode)
        {
            // WHY: Pending packages must never bypass Glossa's explicit signature checks.
            VelopackApp.Build().SetAutoApplyOnStartup(false).Run();
            if (args.Any(IsLifecycleHook)) return 0;
        }

        var app = new App(options);
        app.InitializeComponent();
        return app.Run();
    }

    internal static bool IsLifecycleHook(string arg) =>
        (arg.StartsWith("--veloapp-", StringComparison.OrdinalIgnoreCase) ||
         arg.StartsWith("--squirrel-", StringComparison.OrdinalIgnoreCase)) &&
        !arg.Equals("--veloapp-firstrun", StringComparison.OrdinalIgnoreCase) &&
        !arg.Equals("--squirrel-firstrun", StringComparison.OrdinalIgnoreCase);
}
