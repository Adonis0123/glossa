using System.Numerics;
using System.Runtime.InteropServices;
using Glossa.Core;

namespace Glossa.Capture;

// WHY: DXGI Desktop Duplication reads the DWM desktop texture directly from GPU memory in ~5-15ms at 4K instead of ~65-90ms GDI BitBlt.
internal sealed unsafe class DxgiDesktopCapturer : IDisposable
{
    private const int D3DDriverTypeHardware = 1;
    private const uint D3D11SdkVersion = 7;
    private const uint DxgiFormatB8G8R8A8Unorm = 87;
    private const uint D3D11UsageStaging = 3;
    private const uint D3D11CpuAccessRead = 0x20000;
    private const uint D3D11MapRead = 1;
    private const int DxgiErrorWaitTimeout = unchecked((int)0x887A0027);

    private static readonly Guid IidDxgiDevice = new("54ec77fa-1377-44e6-8c32-88fd5f44c84c");
    private static readonly Guid IidDxgiOutput1 = new("00cddea8-939b-4b83-a340-a685226666cc");
    private static readonly Guid IidTexture2D = new("6f15aaf2-d208-4e89-9ab4-489535d34f9c");

    private readonly object _gate = new();
    private nint _device;
    private nint _context;
    private nint _stagingTex;
    private uint _stagingWidth;
    private uint _stagingHeight;
    private bool _initAttempted;
    private bool _disposed;

    [DllImport("d3d11.dll")]
    private static extern int D3D11CreateDevice(
        nint pAdapter,
        int driverType,
        nint software,
        uint flags,
        [In] int[]? pFeatureLevels,
        uint featureLevels,
        uint sdkVersion,
        out nint ppDevice,
        out int pFeatureLevel,
        out nint ppImmediateContext);

    [StructLayout(LayoutKind.Sequential)]
    private struct D3D11Texture2DDesc
    {
        public uint Width;
        public uint Height;
        public uint MipLevels;
        public uint ArraySize;
        public uint Format;
        public uint SampleCount;
        public uint SampleQuality;
        public uint Usage;
        public uint BindFlags;
        public uint CPUAccessFlags;
        public uint MiscFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct D3D11MappedSubresource
    {
        public nint Data;
        public uint RowPitch;
        public uint DepthPitch;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DxgiOutduplFrameInfo
    {
        public long LastPresentTime;
        public long LastMouseUpdateTime;
        public uint AccumulatedFrames;
        public int RectsCoalesced;
        public int ProtectedContentMaskedOut;
        public int PointerPosX;
        public int PointerPosY;
        public int PointerVisible;
        public uint TotalMetadataBufferSize;
        public uint PointerShapeBufferSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DxgiOutputDesc
    {
        public fixed char DeviceName[32];
        public NativeMethods.RECT DesktopCoordinates;
        public int AttachedToDesktop;
        public int Rotation;
        public nint Monitor;
    }

    public void WarmupInBackground()
    {
        if (_disposed || _initAttempted)
        {
            return;
        }

        _ = Task.Run(() =>
        {
            lock (_gate)
            {
                if (!_disposed)
                {
                    EnsureDeviceLocked();
                }
            }
        });
    }

    public CapturedBitmap? TryCaptureMonitor(MonitorInfo monitor)
    {
        if (_disposed || monitor.PhysicalBounds.IsEmpty)
        {
            return null;
        }

        lock (_gate)
        {
            if (_disposed || !EnsureDeviceLocked())
            {
                return null;
            }

            nint dxgiDev = 0;
            nint adapter = 0;
            nint output1 = 0;
            nint dupl = 0;
            try
            {
                Guid iidDev = IidDxgiDevice;
                if (Marshal.QueryInterface(_device, in iidDev, out dxgiDev) < 0 || dxgiDev == 0)
                {
                    return null;
                }

                // WHY: IDXGIDevice::GetAdapter is vtable slot 7.
                var getAdapter = (delegate* unmanaged[Stdcall]<nint, nint*, int>)(*(nint**)dxgiDev)[7];
                if (getAdapter(dxgiDev, &adapter) < 0 || adapter == 0)
                {
                    return null;
                }

                output1 = FindMatchingOutput1(adapter, monitor);
                if (output1 == 0)
                {
                    return null;
                }

                // WHY: IDXGIOutput1::DuplicateOutput is vtable slot 22; release immediately after capture so MPO stays active while idle.
                var dupOutFn = (delegate* unmanaged[Stdcall]<nint, nint, nint*, int>)(*(nint**)output1)[22];
                if (dupOutFn(output1, _device, &dupl) < 0 || dupl == 0)
                {
                    return null;
                }

                // WHY: IDXGIOutputDuplication::AcquireNextFrame is slot 8, ReleaseFrame is slot 14.
                var acquireFn = (delegate* unmanaged[Stdcall]<nint, uint, DxgiOutduplFrameInfo*, nint*, int>)(*(nint**)dupl)[8];
                var releaseFrameFn = (delegate* unmanaged[Stdcall]<nint, int>)(*(nint**)dupl)[14];

                // WHY: The very first AcquireNextFrame after DuplicateOutput often has LastPresentTime == 0; retry once briefly before falling back to GDI.
                for (int attempt = 0; attempt < 2; attempt++)
                {
                    uint timeoutMs = attempt == 0 ? 5u : 18u;
                    DxgiOutduplFrameInfo frameInfo = default;
                    nint desktopRes = 0;
                    int hr = acquireFn(dupl, timeoutMs, &frameInfo, &desktopRes);
                    if (hr == DxgiErrorWaitTimeout)
                    {
                        return null;
                    }

                    if (hr < 0 || desktopRes == 0)
                    {
                        return null;
                    }

                    try
                    {
                        if (frameInfo.LastPresentTime == 0 && attempt == 0)
                        {
                            continue;
                        }

                        if (frameInfo.LastPresentTime == 0)
                        {
                            return null;
                        }

                        return CopyDesktopResourceToBitmapLocked(desktopRes, monitor);
                    }
                    finally
                    {
                        Marshal.Release(desktopRes);
                        _ = releaseFrameFn(dupl);
                    }
                }

                return null;
            }
            catch
            {
                return null;
            }
            finally
            {
                if (dupl != 0) Marshal.Release(dupl);
                if (output1 != 0) Marshal.Release(output1);
                if (adapter != 0) Marshal.Release(adapter);
                if (dxgiDev != 0) Marshal.Release(dxgiDev);
            }
        }
    }

    private static nint FindMatchingOutput1(nint adapter, MonitorInfo monitor)
    {
        // WHY: IDXGIAdapter::EnumOutputs is vtable slot 7; IDXGIOutput::GetDesc is slot 7.
        var enumOutputs = (delegate* unmanaged[Stdcall]<nint, uint, nint*, int>)(*(nint**)adapter)[7];
        for (uint i = 0; i < 16; i++)
        {
            nint output = 0;
            if (enumOutputs(adapter, i, &output) < 0 || output == 0)
            {
                break;
            }

            try
            {
                var getDesc = (delegate* unmanaged[Stdcall]<nint, DxgiOutputDesc*, int>)(*(nint**)output)[7];
                DxgiOutputDesc desc = default;
                if (getDesc(output, &desc) >= 0 && desc.AttachedToDesktop != 0)
                {
                    string descName = new string(desc.DeviceName);
                    bool nameMatches = !string.IsNullOrWhiteSpace(monitor.DeviceName) &&
                                       string.Equals(descName, monitor.DeviceName, StringComparison.OrdinalIgnoreCase);
                    bool boundsMatch = desc.DesktopCoordinates.Left == monitor.PhysicalBounds.X &&
                                       desc.DesktopCoordinates.Top == monitor.PhysicalBounds.Y &&
                                       desc.DesktopCoordinates.Width == monitor.PhysicalBounds.Width &&
                                       desc.DesktopCoordinates.Height == monitor.PhysicalBounds.Height;
                    if (nameMatches || boundsMatch)
                    {
                        Guid iidOut1 = IidDxgiOutput1;
                        if (Marshal.QueryInterface(output, in iidOut1, out nint out1) >= 0 && out1 != 0)
                        {
                            return out1;
                        }
                    }
                }
            }
            finally
            {
                Marshal.Release(output);
            }
        }

        return 0;
    }

    private CapturedBitmap? CopyDesktopResourceToBitmapLocked(nint desktopResource, MonitorInfo monitor)
    {
        Guid iidTex = IidTexture2D;
        if (Marshal.QueryInterface(desktopResource, in iidTex, out nint tex) < 0 || tex == 0)
        {
            return null;
        }

        try
        {
            // WHY: ID3D11Texture2D::GetDesc is vtable slot 10.
            var getDesc = (delegate* unmanaged[Stdcall]<nint, D3D11Texture2DDesc*, void>)(*(nint**)tex)[10];
            D3D11Texture2DDesc desc = default;
            getDesc(tex, &desc);

            // WHY: HDR or rotated surfaces use non-BGRA8 formats or swapped extents; fall back cleanly to GDI for tone-mapped sRGB output.
            if (desc.Format != DxgiFormatB8G8R8A8Unorm ||
                (int)desc.Width != monitor.PhysicalBounds.Width ||
                (int)desc.Height != monitor.PhysicalBounds.Height)
            {
                return null;
            }

            if (!EnsureStagingTextureLocked(desc))
            {
                return null;
            }

            // WHY: ID3D11DeviceContext::CopyResource is slot 47, Map is slot 14, Unmap is slot 15.
            var copyResource = (delegate* unmanaged[Stdcall]<nint, nint, nint, void>)(*(nint**) _context)[47];
            var mapFn = (delegate* unmanaged[Stdcall]<nint, nint, uint, uint, uint, D3D11MappedSubresource*, int>)(*(nint**)_context)[14];
            var unmapFn = (delegate* unmanaged[Stdcall]<nint, nint, uint, void>)(*(nint**)_context)[15];

            copyResource(_context, _stagingTex, tex);

            D3D11MappedSubresource mapped = default;
            if (mapFn(_context, _stagingTex, 0, D3D11MapRead, 0, &mapped) < 0 || mapped.Data == 0)
            {
                return null;
            }

            try
            {
                int width = (int)desc.Width;
                int height = (int)desc.Height;
                int rowBytes = checked(width * 4);
                byte[] pixels = new byte[checked(rowBytes * height)];

                fixed (byte* dstBase = pixels)
                {
                    byte* srcBase = (byte*)mapped.Data;
                    long srcPitch = mapped.RowPitch;
                    if (srcPitch == rowBytes)
                    {
                        Buffer.MemoryCopy(srcBase, dstBase, pixels.Length, pixels.Length);
                    }
                    else
                    {
                        for (int y = 0; y < height; y++)
                        {
                            Buffer.MemoryCopy(srcBase + (y * srcPitch), dstBase + ((long)y * rowBytes), rowBytes, rowBytes);
                        }
                    }
                }

                SetOpaqueAlphaSimd(pixels);
                return CapturedBitmap.WrapOwnedPixels(pixels, width, height, monitor.DpiScale);
            }
            finally
            {
                unmapFn(_context, _stagingTex, 0);
            }
        }
        finally
        {
            Marshal.Release(tex);
        }
    }

    private bool EnsureDeviceLocked()
    {
        if (_device != 0 && _context != 0)
        {
            return true;
        }

        if (_initAttempted)
        {
            return false;
        }

        _initAttempted = true;
        try
        {
            int hr = D3D11CreateDevice(
                0,
                D3DDriverTypeHardware,
                0,
                0,
                [0xb000],
                1,
                D3D11SdkVersion,
                out nint dev,
                out _,
                out nint ctx);
            if (hr < 0 || dev == 0 || ctx == 0)
            {
                if (dev != 0) Marshal.Release(dev);
                if (ctx != 0) Marshal.Release(ctx);
                return false;
            }

            _device = dev;
            _context = ctx;
            return true;
        }
        catch
        {
            return false;
        }
    }

    private bool EnsureStagingTextureLocked(D3D11Texture2DDesc srcDesc)
    {
        if (_stagingTex != 0 && _stagingWidth == srcDesc.Width && _stagingHeight == srcDesc.Height)
        {
            return true;
        }

        if (_stagingTex != 0)
        {
            Marshal.Release(_stagingTex);
            _stagingTex = 0;
            _stagingWidth = 0;
            _stagingHeight = 0;
        }

        var stageDesc = new D3D11Texture2DDesc
        {
            Width = srcDesc.Width,
            Height = srcDesc.Height,
            MipLevels = 1,
            ArraySize = 1,
            Format = DxgiFormatB8G8R8A8Unorm,
            SampleCount = 1,
            SampleQuality = 0,
            Usage = D3D11UsageStaging,
            BindFlags = 0,
            CPUAccessFlags = D3D11CpuAccessRead,
            MiscFlags = 0,
        };

        // WHY: ID3D11Device::CreateTexture2D is vtable slot 5.
        var createTex = (delegate* unmanaged[Stdcall]<nint, D3D11Texture2DDesc*, nint, nint*, int>)(*(nint**)_device)[5];
        nint stage = 0;
        if (createTex(_device, &stageDesc, 0, &stage) < 0 || stage == 0)
        {
            return false;
        }

        _stagingTex = stage;
        _stagingWidth = srcDesc.Width;
        _stagingHeight = srcDesc.Height;
        return true;
    }

    internal static void SetOpaqueAlphaSimd(byte[] bgraPixels)
    {
        Span<uint> words = MemoryMarshal.Cast<byte, uint>(bgraPixels.AsSpan());
        int i = 0;
        if (Vector.IsHardwareAccelerated)
        {
            int vecLen = Vector<uint>.Count;
            var alphaMask = new Vector<uint>(0xFF000000u);
            for (; i <= words.Length - vecLen; i += vecLen)
            {
                var chunk = words.Slice(i, vecLen);
                (new Vector<uint>(chunk) | alphaMask).CopyTo(chunk);
            }
        }

        for (; i < words.Length; i++)
        {
            words[i] |= 0xFF000000u;
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            if (_stagingTex != 0) { Marshal.Release(_stagingTex); _stagingTex = 0; }
            if (_context != 0) { Marshal.Release(_context); _context = 0; }
            if (_device != 0) { Marshal.Release(_device); _device = 0; }
        }
    }
}
