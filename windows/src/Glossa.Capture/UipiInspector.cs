using System.Runtime.InteropServices;

namespace Glossa.Capture;

public static class UipiInspector
{
    public static IntegrityLevel ParseIntegrityRid(uint rid)
    {
        if (rid >= 0x5000) return IntegrityLevel.ProtectedProcess;
        if (rid >= NativeMethods.SECURITY_MANDATORY_SYSTEM_RID) return IntegrityLevel.System;
        if (rid >= NativeMethods.SECURITY_MANDATORY_HIGH_RID) return IntegrityLevel.High;
        if (rid >= NativeMethods.SECURITY_MANDATORY_MEDIUM_PLUS_RID) return IntegrityLevel.MediumPlus;
        if (rid >= NativeMethods.SECURITY_MANDATORY_MEDIUM_RID) return IntegrityLevel.Medium;
        if (rid >= NativeMethods.SECURITY_MANDATORY_LOW_RID) return IntegrityLevel.Low;
        return IntegrityLevel.Untrusted;
    }

    public static bool IsElevatedIntegrityLevel(IntegrityLevel level) =>
        level >= IntegrityLevel.High;

    public static bool IsProcessElevated(nint hwnd)
    {
        if (hwnd == 0)
        {
            return false;
        }

        _ = NativeMethods.GetWindowThreadProcessId(hwnd, out uint pid);
        return pid != 0 && IsProcessElevatedById(pid);
    }

    public static bool IsProcessElevatedById(uint processId)
    {
        if (processId == 0)
        {
            return false;
        }

        var level = GetProcessIntegrityLevel(processId);
        return IsElevatedIntegrityLevel(level);
    }

    public static bool IsBlockedByUipi(nint targetHwnd)
    {
        if (targetHwnd == 0)
        {
            return false;
        }

        _ = NativeMethods.GetWindowThreadProcessId(targetHwnd, out uint targetPid);
        if (targetPid == 0 || targetPid == (uint)Environment.ProcessId)
        {
            return false;
        }

        var targetLevel = GetProcessIntegrityLevel(targetPid);
        if (!IsElevatedIntegrityLevel(targetLevel))
        {
            return false;
        }

        var selfLevel = GetCurrentProcessIntegrityLevel();
        if (selfLevel >= targetLevel || CurrentProcessHasUiAccess())
        {
            return false;
        }

        return true;
    }

    public static bool ShouldBlockForStates(
        IntegrityLevel targetLevel,
        IntegrityLevel currentProcessLevel,
        bool currentProcessHasUiAccess)
    {
        if (!IsElevatedIntegrityLevel(targetLevel))
        {
            return false;
        }

        return currentProcessLevel < targetLevel && !currentProcessHasUiAccess;
    }

    public static IntegrityLevel GetCurrentProcessIntegrityLevel()
    {
        if (!NativeMethods.OpenProcessToken(
                NativeMethods.GetCurrentProcess(),
                NativeMethods.TOKEN_QUERY,
                out nint tokenHandle) || tokenHandle == 0)
        {
            return IntegrityLevel.Medium;
        }

        try
        {
            return ReadTokenIntegrityLevel(tokenHandle);
        }
        finally
        {
            NativeMethods.CloseHandle(tokenHandle);
        }
    }

    public static IntegrityLevel GetProcessIntegrityLevel(uint processId)
    {
        if (processId == 0)
        {
            return IntegrityLevel.Unknown;
        }

        nint processHandle = NativeMethods.OpenProcess(
            NativeMethods.PROCESS_QUERY_LIMITED_INFORMATION,
            false,
            processId);

        if (processHandle == 0)
        {
            int error = Marshal.GetLastWin32Error();
            return error == NativeMethods.ERROR_ACCESS_DENIED
                ? IntegrityLevel.System
                : IntegrityLevel.Unknown;
        }

        try
        {
            if (!NativeMethods.OpenProcessToken(processHandle, NativeMethods.TOKEN_QUERY, out nint tokenHandle) ||
                tokenHandle == 0)
            {
                int error = Marshal.GetLastWin32Error();
                return error == NativeMethods.ERROR_ACCESS_DENIED
                    ? IntegrityLevel.High
                    : IntegrityLevel.Unknown;
            }

            try
            {
                return ReadTokenIntegrityLevel(tokenHandle);
            }
            finally
            {
                NativeMethods.CloseHandle(tokenHandle);
            }
        }
        finally
        {
            NativeMethods.CloseHandle(processHandle);
        }
    }

    public static bool CurrentProcessHasUiAccess()
    {
        if (!NativeMethods.OpenProcessToken(
                NativeMethods.GetCurrentProcess(),
                NativeMethods.TOKEN_QUERY,
                out nint tokenHandle) || tokenHandle == 0)
        {
            return false;
        }

        try
        {
            nint buffer = Marshal.AllocHGlobal(sizeof(uint));
            try
            {
                if (!NativeMethods.GetTokenInformation(
                        tokenHandle,
                        NativeMethods.TokenUIAccess,
                        buffer,
                        sizeof(uint),
                        out _))
                {
                    return false;
                }

                return Marshal.ReadInt32(buffer) != 0;
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
        }
        finally
        {
            NativeMethods.CloseHandle(tokenHandle);
        }
    }

    public static string GetActionableNotice(bool isChinese) =>
        isChinese
            ? "当前窗口以管理员权限运行（UIPI 保护）。请使用截图翻译（F6 / Shift+F6）或手动输入（Shift+F4），无需以管理员身份运行 Keyling。"
            : "The active window is running as Administrator (Windows UIPI protection). Use Capture and Translate (F6), Capture Text (Shift+F6), or Translate Text (Shift+F4) instead.";

    private static IntegrityLevel ReadTokenIntegrityLevel(nint tokenHandle)
    {
        _ = NativeMethods.GetTokenInformation(
            tokenHandle,
            NativeMethods.TokenIntegrityLevel,
            0,
            0,
            out int needed);

        if (needed <= 0)
        {
            return IntegrityLevel.Unknown;
        }

        nint buffer = Marshal.AllocHGlobal(needed);
        try
        {
            if (!NativeMethods.GetTokenInformation(
                    tokenHandle,
                    NativeMethods.TokenIntegrityLevel,
                    buffer,
                    needed,
                    out _))
            {
                return IntegrityLevel.Unknown;
            }

            var label = Marshal.PtrToStructure<NativeMethods.TOKEN_MANDATORY_LABEL>(buffer);
            if (label.Label.Sid == 0 || !NativeMethods.IsValidSid(label.Label.Sid))
            {
                return IntegrityLevel.Unknown;
            }

            nint countPtr = NativeMethods.GetSidSubAuthorityCount(label.Label.Sid);
            if (countPtr == 0)
            {
                return IntegrityLevel.Unknown;
            }

            byte subAuthorityCount = Marshal.ReadByte(countPtr);
            if (subAuthorityCount == 0)
            {
                return IntegrityLevel.Unknown;
            }

            nint ridPtr = NativeMethods.GetSidSubAuthority(label.Label.Sid, (uint)(subAuthorityCount - 1));
            if (ridPtr == 0)
            {
                return IntegrityLevel.Unknown;
            }

            uint rid = (uint)Marshal.ReadInt32(ridPtr);
            return ParseIntegrityRid(rid);
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }
}
