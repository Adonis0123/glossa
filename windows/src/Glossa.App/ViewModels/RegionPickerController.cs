using System.Windows;
using System.Windows.Input;
using Glossa.App.ViewModels;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

public sealed class RegionPickerController : ObservableObject
{
    private readonly Rect _bounds;
    private readonly double _dpiScale;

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
        double dpiScale = 1.0)
    {
        _bounds = desktopBounds.Width > 0 && desktopBounds.Height > 0
            ? desktopBounds
            : new Rect(0, 0, 1920, 1080);
        _mode = initialMode;
        _dpiScale = dpiScale > 0 ? dpiScale : 1.0;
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

    public int PixelWidth
    {
        get
        {
            var rect = SelectionRect;
            return rect.IsEmpty ? 0 : (int)Math.Round(rect.Width * _dpiScale);
        }
    }

    public int PixelHeight
    {
        get
        {
            var rect = SelectionRect;
            return rect.IsEmpty ? 0 : (int)Math.Round(rect.Height * _dpiScale);
        }
    }

    public string SizeBadgeText => UIStrings.Image.RegionSize(PixelWidth, PixelHeight);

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
        var rect = SelectionRect;
        if (rect.IsEmpty || rect.Width < 3 || rect.Height < 3)
        {
            Cancel();
            return;
        }

        IsCommitted = true;
        SelectionCommitted?.Invoke(rect, _mode);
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
        var stepDip = stepPhysical / _dpiScale;

        switch (actualKey)
        {
            case Key.Left:
                AdjustActiveCorner(-stepDip, 0);
                break;
            case Key.Right:
                AdjustActiveCorner(stepDip, 0);
                break;
            case Key.Up:
                AdjustActiveCorner(0, -stepDip);
                break;
            case Key.Down:
                AdjustActiveCorner(0, stepDip);
                break;
            case Key.Enter:
                if (SelectionRect is { IsEmpty: false, Width: >= 3, Height: >= 3 } valid)
                {
                    IsCommitted = true;
                    SelectionCommitted?.Invoke(valid, _mode);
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
        OnPropertyChanged(nameof(SizeBadgeText));
    }
}
