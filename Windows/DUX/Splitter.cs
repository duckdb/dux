// The bar between two panes that are one above the other: a rule of one pixel in a strip eight high that takes
// the pointer, with the pointer's shape saying that it can be dragged; the arrow keys move it too.
using System;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Windows.System;

namespace Dux;

internal sealed class Splitter : UserControl
{
    /// <summary>The pane above is to be this much higher (or lower): while dragging, and by the arrow keys.</summary>
    public event Action<double>? Moved;
    /// <summary>The drag ended: the place is to be kept.</summary>
    public event Action? Settled;
    private bool dragging;
    private double last;

    public Splitter()
    {
        Height = 8;
        IsTabStop = true;
        UseSystemFocusVisuals = true;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        AutomationProperties.SetName(this, "Divider between the editor and the result");
        // (The brushes follow the theme: they are named in markup, not looked up once.)
        Content = (UIElement)XamlReader.Load("<Grid xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Background='Transparent'>" +
            "<Border Height='1' VerticalAlignment='Center' Background='{ThemeResource DividerStrokeColorDefaultBrush}'/>" +
            "<Border Width='32' Height='3' CornerRadius='1.5' VerticalAlignment='Center' HorizontalAlignment='Center' Background='{ThemeResource ControlStrongFillColorDefaultBrush}' Opacity='0.6'/></Grid>");
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeNorthSouth);
        PointerPressed += (_, e) =>
        {
            dragging = CapturePointer(e.Pointer);
            last = e.GetCurrentPoint(null).Position.Y;
            e.Handled = true;
        };
        PointerMoved += (_, e) =>
        {
            if (!dragging) return;
            var now = e.GetCurrentPoint(null).Position.Y;
            if (Math.Abs(now - last) >= 1) { Moved?.Invoke(now - last); last = now; }
            e.Handled = true;
        };
        PointerReleased += (_, e) => { if (dragging) { dragging = false; ReleasePointerCapture(e.Pointer); Settled?.Invoke(); e.Handled = true; } };
        PointerCaptureLost += (_, _) => { if (dragging) { dragging = false; Settled?.Invoke(); } };
        KeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Up && e.Key != VirtualKey.Down) return;
            Moved?.Invoke(e.Key == VirtualKey.Up ? -16 : 16);
            Settled?.Invoke();
            e.Handled = true;
        };
    }
}
