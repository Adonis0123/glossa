using System.Windows;
using System.Windows.Input;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

public sealed class RegionPickerController : ObservableObject
{
    private Rect _bounds;
    private readonly double _dpiScale;
    private readonly PixelRect _physicalBounds;
    private readonly IReadOnlyList<MonitorInfo>? _monitors;

    private ImageCaptureMode _mode;
    private Point _anchor;
    private Point _activeCorner;
    private Point _lastPointer;
    private bool _hasSelection;
    private bool _isDragging;
    private bool _isSpaceDown;
    private bool _isAltMagnifierVisible;

    public bool IsCanceled { get; private set; }
    public bool IsCommitted { get; private set; }

    public event Action<Rect, ImageCaptureMode>? SelectionCommitted;
    public event Action? SelectionCanceled;

    public RegionPickerController(
        Rect desktopBounds,
        ImageCaptureMode initialMode = ImageCaptureMode.ImageTranslate,
        double dpiScale = 1.0,
        PixelRect? physicalBounds = null,
        IReadOnlyList<MonitorInfo>? monitors = null)
    {
        _bounds = desktopBounds.Width > 0 && desktopBounds.Height > 0
            ? desktopBounds
            : new Rect(0, 0, 1920, 1080);
        _mode = initialMode;
        _dpiScale = dpiScale > 0 ? dpiScale : 1.0;
        _physicalBounds = physicalBounds is { IsEmpty: false } pb
            ? pb
            : new PixelRect(
                0,
                0,
                Math.Max(1, (int)Math.Round(_bounds.Width * _dpiScale)),
                Math.Max(1, (int)Math.Round(_bounds.Height * _dpiScale)));
        _monitors = monitors;
    }

    public PixelRect PhysicalBounds => _physicalBounds;
    public double ScaleX => _physicalBounds.Width / Math.Max(1.0, _bounds.Width);
    public double ScaleY => _physicalBounds.Height / Math.Max(1.0, _bounds.Height);

    public IReadOnlyList<Rect> GetMonitorOverlayRects()
    {
        if (_monitors is not { Count: > 0 })
        {
            return [_bounds];
        }

        var sx = Math.Max(0.01, ScaleX);
        var sy = Math.Max(0.01, ScaleY);
        var rects = new List<Rect>(_monitors.Count);
        foreach (var mon in _monitors)
        {
            if (mon.PhysicalBounds.IsEmpty) continue;
            var x = _bounds.Left + (mon.PhysicalBounds.X - _physicalBounds.X) / sx;
            var y = _bounds.Top + (mon.PhysicalBounds.Y - _physicalBounds.Y) / sy;
            var w = mon.PhysicalBounds.Width / sx;
            var h = mon.PhysicalBounds.Height / sy;
            rects.Add(new Rect(x, y, w, h));
        }

        return rects.Count > 0 ? rects : [_bounds];
    }

    public void UpdateDesktopBounds(Rect desktopBounds)
    {
        if (desktopBounds.Width > 0 && desktopBounds.Height > 0)
        {
            _bounds = desktopBounds;
            RaiseSelectionChanged();
        }
    }

    public ImageCaptureMode Mode
    {
        get => _mode;
        set
        {
            if (SetProperty(ref _mode, value))
            {
                OnPropertyChanged(nameof(ModeBadgeText));
            }
        }
    }

    public bool HasSelection
    {
        get => _hasSelection;
        private set
        {
            if (SetProperty(ref _hasSelection, value))
            {
                OnPropertyChanged(nameof(SizeBadgeText));
            }
        }
    }

    public bool IsSpacePanning => _isSpaceDown;

    public bool IsAltMagnifierVisible
    {
        get => _isAltMagnifierVisible;
        private set => SetProperty(ref _isAltMagnifierVisible, value);
    }

    public Point LastPointer => _lastPointer;

    public Rect SelectionRect
    {
        get
        {
            if (!_hasSelection)
            {
                return Rect.Empty;
            }

            var left = Math.Clamp(Math.Min(_anchor.X, _activeCorner.X), _bounds.Left, _bounds.Right);
            var top = Math.Clamp(Math.Min(_anchor.Y, _activeCorner.Y), _bounds.Top, _bounds.Bottom);
            var right = Math.Clamp(Math.Max(_anchor.X, _activeCorner.X), _bounds.Left, _bounds.Right);
            var bottom = Math.Clamp(Math.Max(_anchor.Y, _activeCorner.Y), _bounds.Top, _bounds.Bottom);
            return new Rect(new Point(left, top), new Point(right, bottom));
        }
    }

    // WHY: The size badge and the cropped bitmap must agree even across displays with different DPI scales.
    public PixelRect SelectionPhysicalRect
    {
        get
        {
            var rect = SelectionRect;
            if (rect.IsEmpty || rect.Width <= 0 || rect.Height <= 0)
            {
                return PixelRect.Empty;
            }

            var px = Math.Clamp((int)Math.Round((rect.X - _bounds.Left) * ScaleX), 0, Math.Max(0, _physicalBounds.Width - 1));
            var py = Math.Clamp((int)Math.Round((rect.Y - _bounds.Top) * ScaleY), 0, Math.Max(0, _physicalBounds.Height - 1));
            var pw = Math.Clamp((int)Math.Round(rect.Width * ScaleX), 1, Math.Max(1, _physicalBounds.Width - px));
            var ph = Math.Clamp((int)Math.Round(rect.Height * ScaleY), 1, Math.Max(1, _physicalBounds.Height - py));
            var raw = new PixelRect(_physicalBounds.X + px, _physicalBounds.Y + py, pw, ph);

            if (_monitors is { Count: > 0 })
            {
                return FrozenScreenCapture.ComputeCoveredVirtualBounds(raw, _monitors);
            }

            return raw;
        }
    }

    public bool IsSelectionOversized =>
        SelectionPhysicalRect is { IsEmpty: false } p &&
        (long)p.Width * p.Height > FrozenScreenCapture.MaxCompositePixels;

    private bool HasValidSelection =>
        SelectionRect is { IsEmpty: false, Width: >= 3, Height: >= 3 } &&
        !SelectionPhysicalRect.IsEmpty &&
        !IsSelectionOversized;

    public int PixelWidth => SelectionPhysicalRect.Width;

    public int PixelHeight => SelectionPhysicalRect.Height;

    public string SizeBadgeText => IsSelectionOversized
        ? $"{UIStrings.Image.RegionSize(PixelWidth, PixelHeight)} · {UIStrings.Text("Area too large (max 64 MP)", "选区过大（上限 6400 万像素）")}"
        : UIStrings.Image.RegionSize(PixelWidth, PixelHeight);

    public string ModeBadgeText => _mode == ImageCaptureMode.ImageTranslate
        ? UIStrings.Image.WindowTitle
        : UIStrings.Image.SelectText;

    public string HintText => UIStrings.Image.RegionHint;

    public void BeginDrag(Point start)
    {
        var clamped = ClampToBounds(start);
        _anchor = clamped;
        _activeCorner = clamped;
        _lastPointer = clamped;
        _isDragging = true;
        HasSelection = true;
        RaiseSelectionChanged();
    }

    public void MovePointer(Point current)
    {
        var clamped = ClampToBounds(current);
        var dx = clamped.X - _lastPointer.X;
        var dy = clamped.Y - _lastPointer.Y;
        _lastPointer = clamped;

        if (!_isDragging && !_hasSelection)
        {
            OnPropertyChanged(nameof(LastPointer));
            return;
        }

        if (_isSpaceDown && _hasSelection)
        {
            PanSelection(dx, dy);
        }
        else if (_isDragging)
        {
            _activeCorner = clamped;
            RaiseSelectionChanged();
        }

        OnPropertyChanged(nameof(LastPointer));
    }

    public void EndDrag()
    {
        _isDragging = false;
        if (IsSelectionOversized)
        {
            return;
        }

        if (!HasValidSelection)
        {
            Cancel();
            return;
        }

        IsCommitted = true;
        SelectionCommitted?.Invoke(SelectionRect, _mode);
    }

    public void HandleRightClick() => Cancel();

    public void HandleKeyDown(Key key, ModifierKeys modifiers)
    {
        var actualKey = key == Key.System ? Key.LeftAlt : key;

        if (actualKey == Key.Escape)
        {
            Cancel();
            return;
        }

        if (actualKey == Key.Tab)
        {
            Mode = _mode == ImageCaptureMode.ImageTranslate
                ? ImageCaptureMode.CaptureText
                : ImageCaptureMode.ImageTranslate;
            return;
        }

        if (actualKey == Key.Space)
        {
            _isSpaceDown = true;
            OnPropertyChanged(nameof(IsSpacePanning));
            return;
        }

        if (actualKey is Key.LeftAlt or Key.RightAlt || (modifiers & ModifierKeys.Alt) != 0)
        {
            IsAltMagnifierVisible = true;
        }

        if (!_hasSelection)
        {
            return;
        }

        var stepPhysical = (modifiers & ModifierKeys.Shift) != 0 ? 10.0 : 1.0;
        var stepDipX = stepPhysical / Math.Max(0.01, ScaleX);
        var stepDipY = stepPhysical / Math.Max(0.01, ScaleY);

        switch (actualKey)
        {
            case Key.Left:
                AdjustActiveCorner(-stepDipX, 0);
                break;
            case Key.Right:
                AdjustActiveCorner(stepDipX, 0);
                break;
            case Key.Up:
                AdjustActiveCorner(0, -stepDipY);
                break;
            case Key.Down:
                AdjustActiveCorner(0, stepDipY);
                break;
            case Key.Enter:
                if (HasValidSelection)
                {
                    IsCommitted = true;
                    SelectionCommitted?.Invoke(SelectionRect, _mode);
                }

                break;
        }
    }

    public void HandleKeyUp(Key key, ModifierKeys modifiers)
    {
        var actualKey = key == Key.System ? Key.LeftAlt : key;
        if (actualKey == Key.Space)
        {
            _isSpaceDown = false;
            OnPropertyChanged(nameof(IsSpacePanning));
        }

        if (actualKey is Key.LeftAlt or Key.RightAlt && (modifiers & ModifierKeys.Alt) == 0)
        {
            IsAltMagnifierVisible = false;
        }
    }

    public void Cancel()
    {
        if (IsCanceled || IsCommitted)
        {
            return;
        }

        _isDragging = false;
        IsCanceled = true;
        SelectionCanceled?.Invoke();
    }

    private void AdjustActiveCorner(double dxDip, double dyDip)
    {
        _activeCorner = ClampToBounds(new Point(_activeCorner.X + dxDip, _activeCorner.Y + dyDip));
        _lastPointer = _activeCorner;
        RaiseSelectionChanged();
    }

    private void PanSelection(double dx, double dy)
    {
        var rect = SelectionRect;
        if (rect.IsEmpty)
        {
            return;
        }

        var clampedDx = Math.Clamp(dx, _bounds.Left - rect.Left, _bounds.Right - rect.Right);
        var clampedDy = Math.Clamp(dy, _bounds.Top - rect.Top, _bounds.Bottom - rect.Bottom);

        _anchor = new Point(_anchor.X + clampedDx, _anchor.Y + clampedDy);
        _activeCorner = new Point(_activeCorner.X + clampedDx, _activeCorner.Y + clampedDy);
        RaiseSelectionChanged();
    }

    private Point ClampToBounds(Point pt) =>
        new(Math.Clamp(pt.X, _bounds.Left, _bounds.Right), Math.Clamp(pt.Y, _bounds.Top, _bounds.Bottom));

    private void RaiseSelectionChanged()
    {
        OnPropertyChanged(nameof(SelectionRect));
        OnPropertyChanged(nameof(PixelWidth));
        OnPropertyChanged(nameof(PixelHeight));
        OnPropertyChanged(nameof(IsSelectionOversized));
        OnPropertyChanged(nameof(SizeBadgeText));
    }
}
