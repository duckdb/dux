# Drives the window of dux for Windows from outside, the way a person's hands and eyes would be stood in for
# by a program: it finds the app's window on the desktop and works it through the interface screen readers use
# (UI Automation): it chooses a mode, puts text into the editor, presses buttons, types into the terminal, waits
# for what the window then says, and takes pictures of the window.
#
#   powershell -ExecutionPolicy Bypass -File drive.ps1 <steps file> [<folder for the pictures>]
#
# It has to run in the desktop session the app is in. The steps file has one step a line:
#
#   size <width> <height>            the window's size in pixels (it may be larger than the screen)
#   mode <Ask|SQL|Terminal>          chooses a mode in the title bar's switch
#   set <id> <text>                  the text of a text box (\n is a line break)
#   click <id>                       presses a button, or flips a switch
#   press <name>                     presses a button by what it says (a dialog's)
#   focus <id>                       puts the keyboard there
#   keys <text>                      types, as the keyboard would (SendKeys' notation: {ENTER}, ^c, ...)
#   wait <id> <seconds> <regex>      until the element's text matches; fails after the seconds
#   text <id>                        prints the element's text
#   rows <id> [<count>]              prints the first rows of a grid
#   theme <dark|light> [apps|windows]
#                                    the system's two settings, for apps (which the window follows) and for Windows
#                                    itself (the taskbar); with a second word only that one
#   icon <taskbar|titlebar> <light|dark|both>
#                                    fails unless the window gives the taskbar that icon (its small and its large
#                                    icon), or shows it in its title bar: `light` is the dark disc, which is for a light surface, `dark`
#                                    the yellow disc, `both` the dark disc with the yellow ring
#   shot <name>                      a picture of the window: <folder>\<name>.png
#   screenshot <name>                a picture of the window as it is on the screen, with a menu that is open over it
#                                    (a menu is a window of its own, which `shot` does not see). The window must
#                                    be on the screen whole
#   sleep <milliseconds>
#   clickat <id>                     a real click: the pointer is moved to the element's middle and the left button
#                                    pressed and let go, as the system sees a mouse do it (SendInput)
#   type <text>                      real key strokes, one for each character, to whatever has the keyboard
#   typefast <text>                  the same characters handed to the system in one piece: they arrive as fast as the app
#                                    takes them, faster than anybody types, and nothing can come between them
#   typekeys <text>                  the same with the keys of the keyboard (Shift held where a character needs it): a text
#                                    box hears those as keys, before the character is in its text
#   squeezed <id> <seconds> <text>   until the element's text is this text, white space and the case of letters apart:
#                                    every character that was typed is there, once, in its place, however it was laid out
#   key <Enter|Tab|Up|Down|Left|Right|Home|End|PageUp|PageDown|Escape|Back|Delete|Space|F1|F2|F3|F5|F6|F10|F11|F12|Slash|Period|Comma|Backslash|Plus|Minus|a letter|a digit>
#                                    one real key stroke; with keys held: key Ctrl+Enter, key Ctrl+Shift+F, key Shift+Alt+F
#   paste <text>                     puts the text on the clipboard and strikes Ctrl+V (\n is a line break)
#   select <id> <start> <length>     selects a stretch of a text box's text (through its text pattern)
#   report <id> <file name>          writes the element's text into the pictures' folder
#   inside <id>                      fails unless the element is on screen whole, inside the window
#   screen <name>                    a picture of the whole screen (the window's frame as the system draws it)
#   focused <id>                     fails unless the element, or something inside it, has the keyboard
#   items <id> <seconds> <regex>     until the rows of a list match: their names, joined with " | ", the selected one after ">"
#   selection <id> <regex>           fails unless the selection of a text box matches: "<start>:<length> <the text>"
#   hoverat <id> <offset>            moves the real pointer onto the character at that place of a text box, and leaves it there
#   ctrlclickat <id> <offset>        a real click, with Ctrl held, on the character at that place of a text box
#   pointer <id>                     moves the real pointer to the element's middle
#   dropfiles <id> <offset> <path>[|<path>...]
#                                    drags files into a text box and lets them go on the character at that place: a real
#                                    drag (a small window of this script is its source) with the real pointer
#   rclickat <id>                    a real click with the right button
#   dblclickat <id> [Shift]          two real clicks, as fast as a double click is; with Shift held when that is said
#   dragat <id> <dx> <dy>            presses the left button on the element's middle, moves by so many pixels, lets go
#   dragedge <id> <dx>               the same from just right of the element's right edge (a divider there)
#   dbledge <id>                     two real clicks just right of the element's right edge (a divider there)
#   dialog <seconds>                 a dialog of the system's has to come within the seconds; a click on its Cancel closes it
#   wheel <id> <notches> [Ctrl]      turns the mouse's wheel over the element: so many notches up, or down when negative;
#                                    with Ctrl held when that is said
#   window <title>                   goes on with the app's window that has this title (a map in a window of its own);
#                                    `window` alone is the first window again
#   gone <id> [<seconds>]            fails when there still is such an element on screen after the seconds (5)
#   some <id prefix>                 fails unless an element has an id that begins so
#   ids <id prefix>                  prints the elements whose id begins so, with what they say
#   count <id prefix> <number>       fails unless so many elements have an id that begins so
#   width <id> <least> <most>        fails unless the element is so many pixels wide
#   nowindow <process name> <seconds>
#                                    until a program of that name runs (the model's helper), and fails when a window of
#                                    it, or a console, has come onto the desktop since the scene began
#   height <id> <least> <most>       fails unless the element is so many pixels high (a line of text that took a second line)
#   forward <id> <seconds> [<id> <regex>]
#                                    watches a progress bar, many times a second, for the seconds or until the other
#                                    element's text matches: its value, how much of it is painted on the screen, and
#                                    whether it is the same control still. Fails when the value goes down (or to
#                                    nothing), when less of it is painted than was (a bar that fills again from the
#                                    left), or when another bar has taken its place; with an element to wait for, also
#                                    when that does not come. What the bar was at is kept for the next `forward` on it:
#                                    after a pause, or a download that broke off, it goes on from where it was.
#                                    Prints what it saw. The bar is read off the screen: the window is moved until
#                                    the bar is on it whole
#   status <id> <seconds> <regex>    until what the element says of its state beside its name matches (UI Automation's item
#                                    status: the load bars say `bars` or `ticks`, and ` warning`); fails after the seconds
#   choose <seconds> <file>          a file chooser of the system's has to come within the seconds; the file's name is typed
#                                    into it with real key strokes and Enter chooses it
#   is <id> <on|off>                 fails unless the switch (or the ticked command of a menu, or the choice) is so
#   chosen <id> <pattern>            fails unless what the box with a list of choices has chosen matches
#   number <id> <value>              fails unless the box for a number is set to it
#   enabled <id> <yes|no>            fails unless the control can (or cannot) be used
#   absent <id>                      fails if there is such an element on screen
#   toggled <id> <on|off>            fails unless the switch, or the ticked menu item, is so
#   gone <seconds>                   with a number alone: until the app has ended (it was told to: an update is being installed)
#   attach <seconds>                 until another copy of the app has a window, and goes on with that one
#   kill                             ends the app's program at once, as a crash or the Task Manager would: nothing is asked or written
#   launch [<arguments>]             starts the app again (the same program, with the scene's environment); `attach` goes on with it
#   shell <command line>             runs a command line with cmd (start "" "<file>": the file is opened by what Windows has for it)
#   copies <number> [<seconds>]      fails unless so many copies of the app have a window (within the seconds)
#   file <path> <seconds> [<regex>]  until the file is there (and its text matches); fails after the seconds
#   nofile <path>                    fails if the file or folder is there
#   nomatch <path> <regex>           fails if the file is there and its text matches
#   registry <key> [<value name>]    fails unless the key (and the value in it) is in the registry; prints the value
#   noregistry <key> [<value name>]  fails if it is
#
# The ids are the window's own (Windows/DUX): Mode.Ask, Mode.SQL, Mode.Terminal; Sql.Editor, Sql.Run, Sql.ChartToggle,
# Sql.Status, Sql.Grid, Sql.Chart, Sql.Message, Sql.Error, Sql.Tabs.Summary; Terminal.Screen, Terminal.Banner;
# Sql.ExplorerToggle, Sql.Explorer with its .Title, .Basis, .Notice, .List and, of the card of column <n>, Sql.Explorer.Card.<n>
# and its .Name, .Type, .Nulls, .Distinct, .Mean, .Range, .Low, .High, .Value.<m> and .Count.<m>;
# Ask.Input, Ask.Send, Ask.Stop, Ask.Progress, Ask.Model, Ask.New, Ask.Conversations, Ask.Start and Ask.Start.Open,
# .Sample, .Suggestion.<n>; of the turn <t> of a conversation Ask.Question.<t>, Ask.Edit.<t>, Ask.Log.<t>,
# Ask.Step.<t>.<n>, Ask.Step.Sql.<t>.<n>, Ask.Proposal.Run.<t>.<n>, Ask.Failure.<t>, Ask.Note.<t>; of a result r<n>
# Ask.Grid.r<n>, Ask.Chart.r<n>, Ask.ChartToggle.r<n>, Ask.Caption.r<n>, Ask.Value.r<n>, Ask.Sql.r<n>, Ask.Columns.r<n> (which
# opens Ask.Explorer, with the parts Sql.Explorer has); the sources of the turn <t> Ask.Source.<t>.<n>, and of the passage
# one opens Ask.Passage.Heading, Ask.Passage.Text.<n>, Ask.Passage.Source; in the list of conversations Ask.Conversation.<n>,
# Ask.Conversation.Rename, .MoveUp, .MoveDown, .Close, and the dialog's field Ask.Rename.Name; Sidebar.Toggle,
# Sidebar.Filter, Sidebar.Tree, Sidebar.Item.<database>.<schema>.<table>.<column>, Sidebar.Menu.<action>; Summary.Title,
# Summary.Facts, Summary.Column.<n>, Summary.Grid; Title.Icon; Sql.Load and Ask.Load (the load bars) with .cpu, .memory
# and .disk, and in their flyout Load.Title and Load.Row.<cpu|memory|disk>, Load.Value., Load.Warned.,
# Load.Note. and Load.History. of the same three. (`ids <prefix>` prints the ones on screen.)
# App.More (the menu; in it Menu.<a menu's name> and Menu.<a command's id>), and in its dux menu Update.Check, Update.Automatic, Update.Off, Update.Version; in the dialog of an update
# Update.Text, Update.Notes, Update.Status, Update.Problem, and its buttons PrimaryButton, SecondaryButton, CloseButton.
# Exits 0 when every step did what it says, 1 otherwise (the step is named).
param([Parameter(Mandatory = $true)][string]$Steps, [string]$Shots = '.')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System; using System.Text; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class Drive {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr h, EnumProc p, IntPtr l);
  [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, string l);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, StringBuilder l);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint flags);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public long a; public long b; public long c; public long d; }
  [DllImport("user32.dll", SetLastError = true)] public static extern uint SendInput(uint n, byte[] inputs, int size);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attribute, out RECT r, int size);
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int n);
  static byte[] Mouse(uint flags) { var b = new byte[40]; BitConverter.GetBytes((uint)0).CopyTo(b, 0); BitConverter.GetBytes(flags).CopyTo(b, 20); return b; }
  static byte[] Key(ushort vk, ushort scan, uint flags) { var b = new byte[40]; BitConverter.GetBytes((uint)1).CopyTo(b, 0); BitConverter.GetBytes(vk).CopyTo(b, 8); BitConverter.GetBytes(scan).CopyTo(b, 10); BitConverter.GetBytes(flags).CopyTo(b, 12); return b; }
  static byte[] MouseBy(int dx, int dy) { var b = Mouse(0x0001); BitConverter.GetBytes(dx).CopyTo(b, 8); BitConverter.GetBytes(dy).CopyTo(b, 12); return b; }
  // The pointer goes there, and the system is told of a mouse that moves the last steps to the place.
  public static void Move(int x, int y) {
    SetCursorPos(x, y); System.Threading.Thread.Sleep(40);
    int w = GetSystemMetrics(0), h = GetSystemMetrics(1);
    foreach (int dx in new[] { -3, -1, 0 }) {
      var b = Mouse(0x8001); BitConverter.GetBytes((x + dx) * 65535 / (w - 1)).CopyTo(b, 8); BitConverter.GetBytes(y * 65535 / (h - 1)).CopyTo(b, 12);
      SendInput(1, b, 40); System.Threading.Thread.Sleep(40);
    }
  }
  public static void Button(bool down) { SendInput(1, Mouse(down ? 0x0002u : 0x0004u), 40); }
  // (The pointer arrives the way a hand moves it: a control that has not seen it come in does not take its first
  // press. The moves are ones the system is told of with the place itself: of moves by a step, after the pointer
  // was put somewhere, the app did not always hear.)
  public static void Click(int x, int y) { Move(x, y); System.Threading.Thread.Sleep(120); SendInput(1, Mouse(0x0002), 40); System.Threading.Thread.Sleep(60); SendInput(1, Mouse(0x0004), 40); }
  public static void RightClick(int x, int y) { SetCursorPos(x, y); System.Threading.Thread.Sleep(120); SendInput(1, Mouse(0x0008), 40); System.Threading.Thread.Sleep(60); SendInput(1, Mouse(0x0010), 40); }
  public static void Drag(int x, int y, int dx, int dy) {
    SetCursorPos(x, y); System.Threading.Thread.Sleep(150); SendInput(1, Mouse(0x0002), 40);
    // (The way is gone as a mouse goes it: moves the system is told of, to places on the screen.)
    int w = GetSystemMetrics(0), h = GetSystemMetrics(1);
    for (int i = 1; i <= 12; i++) {
      System.Threading.Thread.Sleep(30);
      var b = Mouse(0x8001); BitConverter.GetBytes((x + dx * i / 12) * 65535 / (w - 1)).CopyTo(b, 8); BitConverter.GetBytes((y + dy * i / 12) * 65535 / (h - 1)).CopyTo(b, 12);
      SendInput(1, b, 40);
    }
    System.Threading.Thread.Sleep(120); SendInput(1, Mouse(0x0004), 40);
  }
  public static void Wheel(int x, int y, int notches) { SetCursorPos(x, y); System.Threading.Thread.Sleep(150); var b = Mouse(0x0800); BitConverter.GetBytes(notches * 120).CopyTo(b, 16); SendInput(1, b, 40); }
  // (A key the system does not take is said: the text would lack a character and nothing would say why.)
  static void Sent(uint taken, int wanted) { if (taken != (uint)wanted) throw new InvalidOperationException("the system took " + taken + " of " + wanted + " key events (error " + Marshal.GetLastWin32Error() + ")"); }
  public static void Char(char c) { Sent(SendInput(1, Key(0, c, 0x0004), 40), 1); Sent(SendInput(1, Key(0, c, 0x0004 | 0x0002), 40), 1); }
  // Many characters handed over in one piece: nothing comes between them, and they wait in the system's queue for the app.
  public static void Burst(string text) {
    var b = new byte[80 * text.Length];
    for (int i = 0; i < text.Length; i++) { Key(0, text[i], 0x0004).CopyTo(b, 80 * i); Key(0, text[i], 0x0004 | 0x0002).CopyTo(b, 80 * i + 40); }
    Sent(SendInput((uint)(2 * text.Length), b, 40), 2 * text.Length);
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern short VkKeyScan(char c);
  // The same as keys of the keyboard, with Shift where the character needs it.
  public static void BurstKeys(string text) {
    var events = new List<byte[]>();
    foreach (char c in text) {
      short k = VkKeyScan(c);
      if (k == -1 || (k & 0x0600) != 0) throw new InvalidOperationException("this keyboard has no plain key for '" + c + "'");
      ushort vk = (ushort)(k & 0xFF); bool shift = (k & 0x0100) != 0;
      if (shift) events.Add(Key(0x10, 0, 0));
      events.Add(Key(vk, 0, 0)); events.Add(Key(vk, 0, 0x0002));
      if (shift) events.Add(Key(0x10, 0, 0x0002));
    }
    var b = new byte[40 * events.Count];
    for (int i = 0; i < events.Count; i++) events[i].CopyTo(b, 40 * i);
    Sent(SendInput((uint)events.Count, b, 40), events.Count);
  }
  public static void Stroke(ushort vk) { SendInput(1, Key(vk, 0, 0), 40); SendInput(1, Key(vk, 0, 0x0002), 40); }
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [StructLayout(LayoutKind.Sequential)] public struct SPOT { public int X, Y; }
  [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(SPOT p);
  // Whose window is at this place of the screen: the process's number.
  public static uint OwnerAt(int x, int y) { uint pid; GetWindowThreadProcessId(WindowFromPoint(new SPOT { X = x, Y = y }), out pid); return pid; }
  // Whose window has the keyboard when it is not this window's program: its process's number; 0: nobody else.
  // (A console that opens for a job that starts in the same desktop session is in front for about half a second.)
  public static uint Other(IntPtr window) {
    IntPtr front = GetForegroundWindow();
    if (front == IntPtr.Zero || front == window) return 0;
    uint mine, theirs; GetWindowThreadProcessId(window, out mine); GetWindowThreadProcessId(front, out theirs);
    return mine == theirs ? 0 : theirs;
  }
  // The window in front again, when another program's window came before it (the system lets a program do that after a key of its own).
  // (True: another program's window had come before it.)
  public static bool Front(IntPtr window) {
    IntPtr front = GetForegroundWindow();
    // (A window that was shown without being made the active one can lie above the active one.)
    if (front == window) { BringWindowToTop(window); return false; }
    // (A menu of the app is a window of its own: taking the front from it would close it.)
    uint mine, theirs; GetWindowThreadProcessId(window, out mine); GetWindowThreadProcessId(front, out theirs);
    if (front != IntPtr.Zero && mine == theirs) return false;
    // (Alt lets this program bring a window to the front; the key without a meaning between its going down and up
    // keeps the window that gets it from taking the lone Alt as the call for its access keys.)
    Hold(0x12, true); Hold(0xE8, true); Hold(0xE8, false); Hold(0x12, false);
    SetForegroundWindow(window); System.Threading.Thread.Sleep(250);
    Raise(window);
    return true;
  }
  // Above the other windows, also above one that another program put on top without taking the keyboard: for a
  // moment the window is one that stays on top, which the system lets any program ask for.
  public static void Raise(IntPtr window) {
    BringWindowToTop(window);
    SetWindowPos(window, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
    SetWindowPos(window, new IntPtr(-2), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
  }
  public static void Hold(ushort vk, bool down) { SendInput(1, Key(vk, 0, down ? 0u : 0x0002u), 40); }
  public static IntPtr MainWindow(uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p); var c = new StringBuilder(64); GetClassName(h, c, 64);
      if (p == pid && IsWindowVisible(h) && c.ToString() == "WinUIDesktopWin32WindowClass") { found = h; return false; } return true; }, IntPtr.Zero);
    return found;
  }
  // The windows on the desktop that can be seen: "<handle> <process> <class> <title>" each.
  public static string[] Shown() {
    var all = new List<string>();
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h)) return true;
      uint p; GetWindowThreadProcessId(h, out p); var c = new StringBuilder(128); GetClassName(h, c, 128);
      var t = new StringBuilder(160); GetWindowText(h, t, 160);
      all.Add(h.ToInt64() + " " + p + " " + c + " " + t); return true; }, IntPtr.Zero);
    return all.ToArray();
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  // (A file chooser is a window of a helper process of the system's: any dialog on the desktop counts.)
  public static IntPtr Dialog() {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p); var c = new StringBuilder(64); GetClassName(h, c, 64);
      if (IsWindowVisible(h) && c.ToString() == "#32770") { found = h; return false; } return true; }, IntPtr.Zero);
    return found;
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, string l, uint flags, uint timeout, out IntPtr result);
}
'@
# A drag of files with the real pointer: a small window of this script is where the drag starts (as a folder's window
# would be), the pointer is pressed on it, moved to the place, and let go there.
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing @'
using System; using System.Threading; using System.Windows.Forms;
public static class DriveDrag {
  [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [System.Runtime.InteropServices.DllImport("user32.dll")] static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
  // (As the other type's: the pointer goes there and the system sees a mouse move; the left button down or up.)
  static void Move(int x, int y) { SetCursorPos(x, y); Thread.Sleep(40); mouse_event(0x0001, 1, 0, 0, UIntPtr.Zero); Thread.Sleep(40); mouse_event(0x0001, -1, 0, 0, UIntPtr.Zero); }
  static void Button(bool down) { mouse_event(down ? 0x0002u : 0x0004u, 0, 0, 0, UIntPtr.Zero); }
  public static string Files(string[] files, int x, int y) {
    string result = "nothing was dragged";
    var area = Screen.PrimaryScreen.WorkingArea;
    var form = new Form();
    form.FormBorderStyle = FormBorderStyle.None; form.StartPosition = FormStartPosition.Manual; form.ShowInTaskbar = false; form.TopMost = true;
    form.Left = area.Right - 60; form.Top = area.Bottom - 60; form.Width = 48; form.Height = 48; form.BackColor = System.Drawing.Color.SlateGray;
    int fromX = form.Left + 24, fromY = form.Top + 24;
    form.MouseDown += (s, e) => {
      var data = new DataObject(DataFormats.FileDrop, files);
      result = form.DoDragDrop(data, DragDropEffects.Copy | DragDropEffects.Link | DragDropEffects.Move).ToString();
      form.Close();
    };
    form.Shown += (s, e) => {
      var hand = new Thread(() => {
        Thread.Sleep(600);
        Move(fromX, fromY); Thread.Sleep(200);
        Button(true); Thread.Sleep(300);
        for (int i = 1; i <= 24; i++) { Move(fromX + (x - fromX) * i / 24, fromY + (y - fromY) * i / 24); Thread.Sleep(45); }
        Thread.Sleep(700);
        Move(x, y); Thread.Sleep(300);
        Button(false);
        Thread.Sleep(2500);
        try { form.BeginInvoke(new Action(() => form.Close())); } catch (Exception) { }
      });
      hand.IsBackground = true; hand.Start();
    };
    Application.Run(form);
    return result;
  }
}
'@
# How much of a progress bar is painted: the pixels of its colour (the track behind it and the window are grey)
# in the row of the screen that has most of them.
Add-Type -ReferencedAssemblies System.Drawing @'
using System; using System.Drawing;
public static class DriveBar {
  public static int Painted(int x, int y, int width, int height) {
    if (width <= 0 || height <= 0) return 0;
    using (var picture = new Bitmap(width, height)) {
      using (var g = Graphics.FromImage(picture)) g.CopyFromScreen(x, y, 0, 0, picture.Size);
      var most = 0;
      for (var row = 0; row < height; row++) {
        var count = 0;
        for (var at = 0; at < width; at++) {
          var c = picture.GetPixel(at, row);
          if (Math.Max(c.R, Math.Max(c.G, c.B)) - Math.Min(c.R, Math.Min(c.G, c.B)) >= 60) count++;
        }
        if (count > most) most = count;
      }
      return most;
    }
  }
}
'@
[Drive]::SetProcessDPIAware() | Out-Null
$process = Get-Process -Name DUX -ErrorAction SilentlyContinue | Sort-Object StartTime | Select-Object -Last 1
if (-not $process) { Write-Output 'failed: dux is not running'; exit 1 }
# (For `launch` and `shell`: the program, and what the scene's app has in its environment, which prove.ps1 names
# in DUX_SCENE_ENVIRONMENT as NAME=VALUE with | between.)
$program = $process.Path
$sceneEnvironment = @{}
foreach ($pair in ("$env:DUX_SCENE_ENVIRONMENT" -split '\|')) { $name, $value = $pair -split '=', 2; if ($name) { $sceneEnvironment[$name] = $value } }
$main = [IntPtr]::Zero
for ($i = 0; $i -lt 100 -and $main -eq [IntPtr]::Zero; $i++) { $main = [Drive]::MainWindow([uint32]$process.Id); if ($main -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 200 } }
if ($main -eq [IntPtr]::Zero) { Write-Output 'failed: dux has no window'; exit 1 }
New-Item -ItemType Directory -Force $Shots | Out-Null
# (The windows that were on the desktop before the scene: `nowindow` looks for those that came since.)
$before = @{}
foreach ($window in [Drive]::Shown()) { $before[($window -split ' ')[0]] = $true }

$root = [System.Windows.Automation.AutomationElement]::FromHandle($main)
# An element of the window by its id; or of a menu of the app, which is a window of its own beside the app's.
function Find([string]$id) {
  $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
  $found = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
  if ($found) { return $found }
  $ours = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)
  foreach ($window in [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $ours)) {
    $found = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
    if ($found) { return $found }
  }
  return $null
}
# The name of the program a window belongs to, for a note.
function Whose([uint32]$id) {
  if ($id -eq 0) { return 'nobody' }
  $other = Get-Process -Id $id -ErrorAction SilentlyContinue
  if ($other) { return $other.ProcessName }
  return "process $id"
}

# After text that was handed over in one piece: said, when another program's window is in front (what was left of the text went to it).
function Taken([string]$text) {
  $who = [Drive]::Other($main)
  if ($who -ne 0) { Write-Output "note: a window of $(Whose $who) came to the front while '$text' was typed: what was left of it may have gone there" }
}

function Element([string]$id) {
  for ($i = 0; $i -lt 40; $i++) {
    $found = Find $id
    if ($found) { return $found }
    # (A menu is a window of its own, beside the app's.)
    if ($i -ge 2) {
      $mine = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, [int]$process.Id)
      $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
      foreach ($window in [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $mine)) {
        $found = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
        if ($found) { return $found }
      }
    }
    Start-Sleep -Milliseconds 250
  }
  throw "there is no element $id on screen"
}
function Said($element) {
  $pattern = $null
  if ($element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) { return $pattern.Current.Value }
  $name = $element.Current.Name
  if ($name) { return $name }
  # (A panel says what its parts say.)
  $parts = $element.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name } | Where-Object { $_ }
  return ($parts -join "`n")
}
function Unescape([string]$text) { $text.Replace('\n', "`r").Replace('\r', "`r") }
Add-Type -AssemblyName System.Windows.Forms

# Where a real click on an element goes: its middle (near the top of a tall one). A window may be larger than the
# screen (the pictures are of 1200 by 800 whatever the screen is), and the pointer cannot leave the screen: when the
# place is not on it, the window is moved, as a person would drag it, until it is.
function Reach($id, [double]$alongX = 0.5, [double]$extraX = 0) {
  [void][Drive]::Front($main)
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  for ($try = 0; $try -lt 2; $try++) {
    # A list that is still scrolling to its end has the element out of sight, or on its way: the place is taken
    # when it is there and has stopped moving, as a person waits for it.
    $box = (Element $id).Current.BoundingRectangle
    for ($wait = 0; $wait -lt 20; $wait++) {
      Start-Sleep -Milliseconds 150
      $again = (Element $id).Current.BoundingRectangle
      $still = (-not $again.IsEmpty) -and $again.Equals($box)
      $box = $again
      if ($still) { break }
    }
    if ($box.IsEmpty) { throw "$id is not in sight (scrolled away, or hidden)" }
    $x = [int]($box.X + $box.Width * $alongX + $extraX); $y = [int]($box.Y + [Math]::Min($box.Height / 2, 120))
    if ($x -ge $area.Left + 8 -and $x -le $area.Right - 8 -and $y -ge $area.Top + 8 -and $y -le $area.Bottom - 8) { return @($x, $y) }
    $r = New-Object Drive+RECT; [Drive]::GetWindowRect($main, [ref]$r) | Out-Null
    $dx = [int]($area.Left + $area.Width / 2 - $x); $dy = [int]($area.Top + $area.Height / 2 - $y)
    [Drive]::SetWindowPos($main, [IntPtr]::Zero, $r.L + $dx, $r.T + $dy, 0, 0, 0x0005) | Out-Null
    Start-Sleep -Milliseconds 500
  }
  throw "$id cannot be brought onto the screen"
}

# An element that is read off the screen (a progress bar, whose painted part is counted there) has to be on it
# whole, not only with its middle: the window is moved until it is. `Reach` alone leaves it where a click before
# put the window, and that may be with half of the element beyond the screen's edge, where nothing is painted.
function Whole($id) {
  [void][Drive]::Front($main)
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  for ($try = 0; $try -lt 3; $try++) {
    $box = (Element $id).Current.BoundingRectangle
    for ($wait = 0; $wait -lt 20; $wait++) {
      Start-Sleep -Milliseconds 150
      $again = (Element $id).Current.BoundingRectangle
      $still = (-not $again.IsEmpty) -and $again.Equals($box)
      $box = $again
      if ($still) { break }
    }
    if ($box.IsEmpty) { throw "$id is not in sight (scrolled away, or hidden)" }
    if ($box.Width -gt $area.Width - 16 -or $box.Height -gt $area.Height - 16) { throw "$id ($([int]$box.Width) by $([int]$box.Height)) is larger than the screen ($($area.Width) by $($area.Height)): it cannot be read off it whole" }
    if (OnScreen $box 8) { return }
    $r = New-Object Drive+RECT; [Drive]::GetWindowRect($main, [ref]$r) | Out-Null
    $dx = [int]($area.Left + $area.Width / 2 - ($box.X + $box.Width / 2)); $dy = [int]($area.Top + $area.Height / 2 - ($box.Y + $box.Height / 2))
    [Drive]::SetWindowPos($main, [IntPtr]::Zero, $r.L + $dx, $r.T + $dy, 0, 0, 0x0005) | Out-Null
    Start-Sleep -Milliseconds 500
  }
  throw "$id cannot be brought onto the screen whole"
}
# Whether a rectangle is on the screen whole (above the taskbar), so many pixels from its edges.
function OnScreen($box, [int]$within) {
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  return (-not $box.IsEmpty) -and $box.Left -ge $area.Left + $within -and $box.Right -le $area.Right - $within -and $box.Top -ge $area.Top + $within -and $box.Bottom -le $area.Bottom - $within
}

# Which of the app's three icons a picture is (scripts/make-windows-icon.swift draws them): by the colour of the
# disc above the shapes, and of the disc's edge at the top. `light` is the dark disc, `dark` the yellow one, `both`
# the dark disc with the yellow ring.
function IconKind($bitmap, [int]$left, [int]$top, [int]$size) {
  $disc = $bitmap.GetPixel($left + [int]($size / 2), $top + [int]($size * 0.2))
  $edge = $bitmap.GetPixel($left + [int]($size / 2), $top)
  $yellow = { param($c) $c.R -gt 180 -and $c.G -gt 170 -and $c.B -lt 110 }
  if (& $yellow $disc) { return 'dark' }
  if ($disc.R -gt 80 -or $disc.G -gt 80 -or $disc.B -gt 80) { return "no icon of the app ($($disc.R) $($disc.G) $($disc.B))" }
  if (& $yellow $edge) { return 'both' }
  return 'light'
}
# The icons the window gives the taskbar and the window switcher: its small and its large icon (WM_GETICON,
# ICON_SMALL and ICON_BIG). They are to be the same one.
function TaskbarIcon {
  $kinds = @()
  foreach ($which in 0, 1) {
    $icon = [Drive]::SendMessage($main, 0x007F, [IntPtr]$which, [IntPtr]::Zero)
    if ($icon -eq [IntPtr]::Zero) { $kinds += 'none'; continue }
    $bmp = [System.Drawing.Icon]::FromHandle($icon).ToBitmap()
    try { $kinds += (IconKind $bmp 0 0 $bmp.Width) } finally { $bmp.Dispose() }
  }
  if ($kinds[0] -eq $kinds[1]) { return $kinds[0] }
  return "small $($kinds[0]), large $($kinds[1])"
}
# The picture in the title bar, as the window draws it.
function TitleBarIcon {
  $place = (Element 'Title.Icon').Current.BoundingRectangle
  $r = New-Object Drive+RECT; [Drive]::GetWindowRect($main, [ref]$r) | Out-Null
  $bmp = New-Object System.Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
  $g = [System.Drawing.Graphics]::FromImage($bmp); $dc = $g.GetHdc()
  [Drive]::PrintWindow($main, $dc, 2) | Out-Null
  $g.ReleaseHdc($dc); $g.Dispose()
  try { return IconKind $bmp ([int]$place.X - $r.L) ([int]$place.Y - $r.T) ([int]$place.Width) } finally { $bmp.Dispose() }
}

# (What `forward` saw of each bar so far.)
$bars = @{}
$failed = $false
foreach ($line in Get-Content -LiteralPath $Steps -Encoding UTF8) {
  $line = $line.Trim()
  if ($line -eq '' -or $line.StartsWith('#')) { continue }
  $word, $rest = $line -split ' ', 2
  try {
    switch ($word) {
      'size' { $w, $h = $rest -split ' '; [Drive]::SetWindowPos($main, [IntPtr]::Zero, 0, 0, [int]$w, [int]$h, 0x0004) | Out-Null; Start-Sleep -Milliseconds 600 }
      'mode' {
        $item = Element "Mode.$rest"
        $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Start-Sleep -Milliseconds 600
      }
      'set' { $id, $text = $rest -split ' ', 2; (Element $id).GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue((Unescape $text)); Start-Sleep -Milliseconds 200 }
      'click' {
        $element = Element $rest; $pattern = $null
        if ($element.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) { $pattern.Invoke() }
        elseif ($element.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$pattern)) { $pattern.Toggle() }
        else { throw "$rest cannot be pressed" }
        Start-Sleep -Milliseconds 200
      }
      'press' {
        # A button by what it says (the buttons of a dialog have no ids of ours).
        $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $rest)
        $button = $null
        for ($i = 0; $i -lt 20 -and -not $button; $i++) { $button = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition); if (-not $button) { Start-Sleep -Milliseconds 250 } }
        if (-not $button) { throw "there is no button '$rest'" }
        $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        Start-Sleep -Milliseconds 600
      }
      'focus' { [Drive]::SetForegroundWindow($main) | Out-Null; (Element $rest).SetFocus(); Start-Sleep -Milliseconds 300 }
      'keys' { [Drive]::SetForegroundWindow($main) | Out-Null; [System.Windows.Forms.SendKeys]::SendWait($rest); Start-Sleep -Milliseconds 300 }
      'wait' {
        $id, $seconds, $pattern = $rest -split ' ', 3
        $until = (Get-Date).AddSeconds([double]$seconds); $seen = ''
        while ($true) {
          try { $seen = Said (Element $id) } catch { $seen = '' }
          if ($seen -match $pattern) { break }
          if ((Get-Date) -gt $until) { throw "after $seconds s $id does not match '$pattern'; it says: $seen" }
          Start-Sleep -Milliseconds 300
        }
        Write-Output "ok: $id matches '$pattern'"
      }
      'text' { Write-Output ("text ${rest}: " + (Said (Element $rest))) }
      'rows' {
        $id, $count = $rest -split ' '; if (-not $count) { $count = 5 }
        # (The rows come a moment after the status line says how many there are.)
        for ($try = 0; $try -lt 20; $try++) {
          $items = @((Element $id).FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition) | Where-Object { $_.Current.ControlType.ProgrammaticName -match 'ListItem|DataItem' })
          if ($items.Count -gt 0) { break }
          Start-Sleep -Milliseconds 250
        }
        $n = 0
        foreach ($item in $items) { if ($n -ge [int]$count) { break }; Write-Output ("row: " + $item.Current.Name); $n++ }
        if ($n -eq 0) { throw "grid $id shows no rows" }
      }
      'theme' {
        $to, $which = $rest -split ' '
        $light = if ($to -eq 'dark') { 0 } else { 1 }
        $personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
        # (Only when it is not there: made anew, the key would lose the setting that is not written here.)
        if (-not (Test-Path $personalize)) { New-Item -Force $personalize | Out-Null }
        if ($which -ne 'windows') { Set-ItemProperty $personalize AppsUseLightTheme $light -Type DWord }
        if ($which -ne 'apps') { Set-ItemProperty $personalize SystemUsesLightTheme $light -Type DWord }
        $result = [IntPtr]::Zero
        [Drive]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [IntPtr]::Zero, 'ImmersiveColorSet', 2, 2000, [ref]$result) | Out-Null
        Start-Sleep -Milliseconds 1500
      }
      'icon' {
        $where, $want = $rest -split ' '
        $seen = ''
        for ($i = 0; $i -lt 24; $i++) {
          $seen = if ($where -eq 'taskbar') { TaskbarIcon } else { TitleBarIcon }
          if ($seen -eq $want) { break }
          Start-Sleep -Milliseconds 250
        }
        if ($seen -ne $want) { throw "the icon of the $where is $seen, not $want" }
        Write-Output "ok: the icon of the $where is $want"
      }
      'shot' {
        Start-Sleep -Milliseconds 400
        $r = New-Object Drive+RECT; [Drive]::GetWindowRect($main, [ref]$r) | Out-Null
        $bmp = New-Object System.Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
        $g = [System.Drawing.Graphics]::FromImage($bmp); $dc = $g.GetHdc()
        $done = [Drive]::PrintWindow($main, $dc, 2)
        $g.ReleaseHdc($dc); $g.Dispose()
        $file = Join-Path $Shots "$rest.png"
        $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        if (-not $done) { throw "no picture of the window" }
        Write-Output "shot: $file"
      }
      'screenshot' {
        Start-Sleep -Milliseconds 500
        # (The window as it is seen: without the margin around it that takes the pointer for resizing.)
        $r = New-Object Drive+RECT
        if ([Drive]::DwmGetWindowAttribute($main, 9, [ref]$r, 16) -ne 0) { [Drive]::GetWindowRect($main, [ref]$r) | Out-Null }
        $bmp = New-Object System.Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
        $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($r.L, $r.T, 0, 0, $bmp.Size); $g.Dispose()
        $file = Join-Path $Shots "$rest.png"
        $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        Write-Output "shot: $file"
      }
      'sleep' { Start-Sleep -Milliseconds ([int]$rest) }
      'clickat' {
        $x, $y = Reach $rest
        # (A click that another program's window takes proves nothing.)
        $owner = [Drive]::OwnerAt($x, $y)
        # (Another program's window can lie above the window while a window of the app has the keyboard.)
        if ($owner -ne [uint32]$process.Id) { [Drive]::Raise($main); Start-Sleep -Milliseconds 200; $owner = [Drive]::OwnerAt($x, $y) }
        if ($owner -ne [uint32]$process.Id) { $other = Get-Process -Id $owner -ErrorAction SilentlyContinue; throw "$rest is covered by a window of $($other.ProcessName)" }
        [Drive]::Click($x, $y)
        Start-Sleep -Milliseconds 500
      }
      'type' {
        foreach ($c in $rest.ToCharArray()) {
          # (Another program's window that comes to the front takes the keys: said, so that a character missing from the text is explained.)
          $who = Whose ([Drive]::Other($main))
          if ([Drive]::Front($main)) { Write-Output "note: a window of $who was in front before '$c' was typed; the window was brought back" }
          [Drive]::Char($c); Start-Sleep -Milliseconds 25
          $who = [Drive]::Other($main)
          if ($who -ne 0) { Write-Output "note: a window of $(Whose $who) came to the front while '$c' was typed: the character may have gone to it" }
        }
        Start-Sleep -Milliseconds 300
      }
      'typefast' { [void][Drive]::Front($main); [Drive]::Burst($rest); Start-Sleep -Milliseconds 300; Taken $rest }
      'typekeys' { [void][Drive]::Front($main); [Drive]::BurstKeys($rest); Start-Sleep -Milliseconds 300; Taken $rest }
      'squeezed' {
        $id, $seconds, $wanted = $rest -split ' ', 3
        $wanted = ($wanted -replace '\s', '').ToLowerInvariant()
        $until = (Get-Date).AddSeconds([double]$seconds); $seen = ''
        while ($true) {
          try { $seen = Said (Element $id) } catch { $seen = '' }
          if ((($seen -replace '\s', '').ToLowerInvariant()) -ceq $wanted) { break }
          if ((Get-Date) -gt $until) { throw "after $seconds s $id is not '$wanted' (white space and case apart); it says: $seen" }
          Start-Sleep -Milliseconds 300
        }
        Write-Output "ok: $id has every character of '$wanted'"
      }
      'key' {
        $codes = @{ Enter = 0x0D; Tab = 0x09; Up = 0x26; Down = 0x28; Left = 0x25; Right = 0x27; Home = 0x24; End = 0x23; Escape = 0x1B; Back = 0x08; Delete = 0x2E
                    PageUp = 0x21; PageDown = 0x22; Space = 0x20; F1 = 0x70; F2 = 0x71; F3 = 0x72; F5 = 0x74; F6 = 0x75; F12 = 0x7B; Slash = 0xBF; Period = 0xBE; Backslash = 0xDC; Plus = 0xBB; Minus = 0xBD }
        # (The keys of the menu, the pages and the window.)
        $codes += @{ F4 = 0x73; F10 = 0x79; F11 = 0x7A; Comma = 0xBC }
        $held = @{ Ctrl = 0x11; Shift = 0x10; Alt = 0x12 }
        $parts = $rest -split '\+'
        $name = $parts[-1]
        $code = if ($codes.ContainsKey($name)) { $codes[$name] } elseif ($name.Length -eq 1 -and $name -match '[A-Za-z0-9]') { [int][char]$name.ToUpper() } else { throw "unknown key '$rest'" }
        $down = @()
        foreach ($part in $parts[0..($parts.Count - 2)]) { if ($parts.Count -gt 1) { if (-not $held.ContainsKey($part)) { throw "unknown key '$rest'" }; $down += $held[$part] } }
        [void][Drive]::Front($main)
        foreach ($vk in $down) { [Drive]::Hold([uint16]$vk, $true); Start-Sleep -Milliseconds 30 }
        [Drive]::Stroke([uint16]$code)
        [array]::Reverse($down)
        foreach ($vk in $down) { Start-Sleep -Milliseconds 30; [Drive]::Hold([uint16]$vk, $false) }
        Start-Sleep -Milliseconds 300
      }
      'paste' {
        [System.Windows.Forms.Clipboard]::SetText((Unescape $rest).Replace("`r", "`r`n"))
        [void][Drive]::Front($main)
        [Drive]::Hold(0x11, $true); Start-Sleep -Milliseconds 30; [Drive]::Stroke(0x56); Start-Sleep -Milliseconds 30; [Drive]::Hold(0x11, $false)
        Start-Sleep -Milliseconds 400
      }
      'clipboard' {
        # What is on the clipboard as text: clipboard <seconds> <pattern>
        $seconds, $pattern = $rest -split ' ', 2
        $until = (Get-Date).AddSeconds([double]$seconds); $seen = ''
        while ($true) {
          try { $seen = [System.Windows.Forms.Clipboard]::GetText() } catch { $seen = '' }
          if ($seen -match $pattern) { break }
          if ((Get-Date) -gt $until) { $head = if ($seen.Length -gt 200) { $seen.Substring(0, 200) } else { $seen }; throw "after $seconds s the clipboard does not match '$pattern'; it has: $head" }
          Start-Sleep -Milliseconds 300
        }
        Write-Output "ok: the clipboard matches '$pattern'"
      }
      'select' {
        $id, $from, $length = $rest -split ' '
        $pattern = (Element $id).GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
        $range = $pattern.DocumentRange.Clone()
        $range.MoveEndpointByRange([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End, $range, [System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start)
        $range.Move([System.Windows.Automation.Text.TextUnit]::Character, [int]$from) | Out-Null
        $range.MoveEndpointByUnit([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End, [System.Windows.Automation.Text.TextUnit]::Character, [int]$length) | Out-Null
        $range.Select()
        Start-Sleep -Milliseconds 300
      }
      'inside' {
        $box = (Element $rest).Current.BoundingRectangle
        # (An element that is scrolled away has no place at all: said so, not as a number that is none.)
        if ($box.IsEmpty) { throw "$rest is not inside the window: it is not in sight (scrolled away, or hidden)" }
        $r = New-Object Drive+RECT; [Drive]::GetWindowRect($main, [ref]$r) | Out-Null
        if ($box.Width -le 0 -or $box.Height -le 0 -or $box.X -lt $r.L -or $box.Y -lt $r.T -or ($box.X + $box.Width) -gt $r.R -or ($box.Y + $box.Height) -gt $r.B) {
          throw "$rest is not inside the window: it is at $([int]$box.X),$([int]$box.Y) $([int]$box.Width)x$([int]$box.Height), the window at $($r.L),$($r.T) $($r.R - $r.L)x$($r.B - $r.T)"
        }
        Write-Output "ok: $rest is inside the window"
      }
      'outside' {
        # (In the tree of the window, perhaps, but not in sight: scrolled away, or not there at all.)
        $found = Find $rest
        if ($found) {
          $box = $found.Current.BoundingRectangle
          $r = New-Object Drive+RECT; [Drive]::GetWindowRect($main, [ref]$r) | Out-Null
          if (-not $box.IsEmpty -and $box.Width -gt 0 -and $box.Height -gt 0 -and $box.X -ge $r.L -and $box.Y -ge $r.T -and ($box.X + $box.Width) -le $r.R -and ($box.Y + $box.Height) -le $r.B) { throw "$rest is in sight, at $([int]$box.X),$([int]$box.Y)" }
        }
        Write-Output "ok: $rest is not in sight"
      }
      'screen' {
        Start-Sleep -Milliseconds 400
        $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
        $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size); $g.Dispose()
        $bmp.Save((Join-Path $Shots "$rest.png"), [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        Write-Output "shot: $rest.png"
      }
      'report' {
        $id, $name = $rest -split ' ', 2
        [IO.File]::WriteAllText((Join-Path $Shots $name), (Said (Element $id)), (New-Object System.Text.UTF8Encoding $false))
        Write-Output "report: $name"
      }
      'rclickat' {
        $x, $y = Reach $rest
        [Drive]::RightClick($x, $y)
        Start-Sleep -Milliseconds 700
      }
      'dblclickat' {
        $id, $with = $rest -split ' '
        $x, $y = Reach $id
        if ($with -eq 'Shift') { [Drive]::Hold(0x10, $true) }
        try { [Drive]::Click($x, $y); Start-Sleep -Milliseconds 80; [Drive]::Click($x, $y) } finally { if ($with -eq 'Shift') { Start-Sleep -Milliseconds 60; [Drive]::Hold(0x10, $false) } }
        Start-Sleep -Milliseconds 600
      }
      'dragat' {
        $id, $dx, $dy = $rest -split ' '
        $x, $y = Reach $id
        [Drive]::Drag($x, $y, [int]$dx, [int]$dy)
        Start-Sleep -Milliseconds 500
      }
      'dragedge' {
        $id, $dx = $rest -split ' '
        $x, $y = Reach $id 1 3
        [Drive]::Drag($x, $y, [int]$dx, 0)
        Start-Sleep -Milliseconds 500
      }
      'dbledge' {
        $x, $y = Reach $rest 1 3
        [Drive]::Click($x, $y); Start-Sleep -Milliseconds 80; [Drive]::Click($x, $y)
        Start-Sleep -Milliseconds 600
      }
      'dialog' {
        # A dialog of the system's (a file chooser) is a window of its own: it has to come, and goes again.
        $until = (Get-Date).AddSeconds([double]$rest); $found = [IntPtr]::Zero
        while ($found -eq [IntPtr]::Zero -and (Get-Date) -lt $until) { $found = [Drive]::Dialog(); if ($found -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 300 } }
        if ($found -eq [IntPtr]::Zero) { throw "no dialog came within $rest s" }
        Write-Output "ok: a dialog came"
        Start-Sleep -Milliseconds 1200
        # Its Cancel button is pressed with a real click (the dialog is brought onto the screen first).
        [Drive]::SetWindowPos($found, [IntPtr]::Zero, 0, 0, 0, 0, 0x0005) | Out-Null; Start-Sleep -Milliseconds 400
        $dialog = [System.Windows.Automation.AutomationElement]::FromHandle($found)
        $cancel = $dialog.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Cancel')))
        if ($cancel) { $box = $cancel.Current.BoundingRectangle; [Drive]::Click([int]($box.X + $box.Width / 2), [int]($box.Y + $box.Height / 2)); Start-Sleep -Milliseconds 1200 }
        if ([Drive]::Dialog() -ne [IntPtr]::Zero) {
          # (It must not stay on the desktop, whatever happens: it is closed as its close button would.)
          [Drive]::PostMessage($found, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null; Start-Sleep -Milliseconds 1200
          throw 'the dialog did not go with a click on Cancel'
        }
        [void][Drive]::Front($main)
      }
      'choose' {
        # A file chooser of the system's has to come; the file's name is typed into it and Enter chooses it.
        $seconds, $path = $rest -split ' ', 2
        $until = (Get-Date).AddSeconds([double]$seconds); $found = [IntPtr]::Zero
        while ($found -eq [IntPtr]::Zero -and (Get-Date) -lt $until) { $found = [Drive]::Dialog(); if ($found -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 300 } }
        if ($found -eq [IntPtr]::Zero) { throw "no dialog came within $seconds s" }
        Start-Sleep -Milliseconds 1500
        [Drive]::SetWindowPos($found, [IntPtr]::Zero, 0, 0, 0, 0, 0x0005) | Out-Null; [Drive]::SetForegroundWindow($found) | Out-Null; Start-Sleep -Milliseconds 500
        # (The keyboard is in the field for the file's name when the chooser opens.)
        foreach ($c in $path.Replace('/', '\').ToCharArray()) { [Drive]::Char($c); Start-Sleep -Milliseconds 15 }
        Start-Sleep -Milliseconds 400
        [Drive]::Stroke(0x0D)
        for ($i = 0; $i -lt 20 -and [Drive]::Dialog() -ne [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 300 }
        if ([Drive]::Dialog() -ne [IntPtr]::Zero) {
          [Drive]::PostMessage($found, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null; Start-Sleep -Milliseconds 1200
          throw 'the dialog did not take the file'
        }
        Write-Output "ok: the file was chosen"
        [void][Drive]::Front($main)
      }
      'wheel' {
        $id, $notches, $with = $rest -split ' '
        $x, $y = Reach $id
        # (The wheel turns in the window under the pointer: another program's window that lies there is put behind,
        # as for a click, and one that stays is said.)
        if ([Drive]::OwnerAt($x, $y) -ne [uint32]$process.Id) { [Drive]::Raise($main); Start-Sleep -Milliseconds 200 }
        if ([Drive]::OwnerAt($x, $y) -ne [uint32]$process.Id) { throw "$id is covered by another program's window, or not on the screen: the wheel would turn there" }
        if ($with -eq 'Ctrl') { [Drive]::Hold(0x11, $true); Start-Sleep -Milliseconds 60 }
        try { [Drive]::Wheel($x, $y, [int]$notches) } finally { if ($with -eq 'Ctrl') { Start-Sleep -Milliseconds 120; [Drive]::Hold(0x11, $false) } }
        Start-Sleep -Milliseconds 700
      }
      'window' {
        if (-not $first) { $first = $main }
        $wanted = $first
        if ($rest) {
          $wanted = [IntPtr]::Zero
          $mine = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, [int]$process.Id)
          for ($i = 0; $i -lt 40 -and $wanted -eq [IntPtr]::Zero; $i++) {
            foreach ($window in [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $mine)) {
              if ($window.Current.Name -eq $rest) { $wanted = [IntPtr]$window.Current.NativeWindowHandle }
            }
            if ($wanted -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 }
          }
          if ($wanted -eq [IntPtr]::Zero) { throw "the app has no window called $rest" }
        }
        $main = $wanted
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($main)
        Start-Sleep -Milliseconds 400
      }
      'gone' {
        # (A number alone: the app itself has to end within so many seconds.)
        if ($rest -match '^\d+$') {
          if (-not $process.WaitForExit([int]$rest * 1000)) { throw "after $rest s the app is still running" }
          Write-Output 'ok: the app has ended'
          continue
        }
        $id, $seconds = $rest -split ' '; if (-not $seconds) { $seconds = 5 }
        $rest = $id
        $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $rest)
        $until = (Get-Date).AddSeconds([double]$seconds); $there = $true
        while ($there -and (Get-Date) -lt $until) { $there = $null -ne $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition); if ($there) { Start-Sleep -Milliseconds 300 } }
        if ($there) { throw "$rest is on screen" }
        Write-Output "ok: there is no $rest"
      }
      'ids' {
        $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition) | Where-Object { $_.Current.AutomationId.StartsWith($rest) } |
          ForEach-Object { $n = $_.Current.Name; if ($n.Length -gt 70) { $n = $n.Substring(0, 70) }; $b = $_.Current.BoundingRectangle; $at = if ($b.IsEmpty) { 'not on screen' } else { "$([int]$b.X),$([int]$b.Y) $([int]$b.Width)x$([int]$b.Height)" }
            Write-Output ("id: " + $_.Current.AutomationId + " = " + $n.Replace("`n", ' ').Replace("`r", ' ') + "  [$at]") }
      }
      'some' {
        $all = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition) | Where-Object { $_.Current.AutomationId.StartsWith($rest) })
        if ($all.Count -eq 0) { throw "no element begins with $rest" }
        Write-Output "ok: $($all.Count) elements begin with $rest"
      }
      'count' {
        $prefix, $number = $rest -split ' '
        $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition) | Where-Object { $_.Current.AutomationId.StartsWith($prefix) }
        $n = @($all).Count
        if ($n -ne [int]$number) { throw "$n elements begin with $prefix, not $number" + ': ' + (@($all) | ForEach-Object { $_.Current.AutomationId }) -join ' ' }
        Write-Output "ok: $n elements begin with $prefix"
      }
      'width' {
        $id, $least, $most = $rest -split ' '
        $w = [int](Element $id).Current.BoundingRectangle.Width
        if ($w -lt [int]$least -or $w -gt [int]$most) { throw "$id is $w pixels wide, not $least to $most" }
        Write-Output "ok: $id is $w pixels wide"
      }
      'nowindow' {
        # A program the app starts beside itself has no window: a program for the console that is started without
        # saying so gets a console of its own from Windows, and that is a window on the person's screen.
        $name, $seconds = $rest -split ' '
        $until = (Get-Date).AddSeconds([double]$seconds)
        while (-not (Get-Process -Name $name -ErrorAction SilentlyContinue)) {
          if ((Get-Date) -gt $until) { throw "no $name is running after $seconds s" }
          Start-Sleep -Milliseconds 200
        }
        # (A console comes within a moment of the program; looked for a little longer than that.)
        $looked = (Get-Date).AddSeconds(3)
        do {
          $theirs = @(Get-Process -Name $name -ErrorAction SilentlyContinue | ForEach-Object { [string]$_.Id })
          foreach ($window in [Drive]::Shown()) {
            $handle, $owner, $class, $title = $window -split ' ', 4
            if ($before[$handle] -or $owner -eq [string]$process.Id) { continue }
            # (Its own window; or a console, which belongs to the program that hosts consoles and has the name of
            # the program in it as its title. Another job's console on the same desktop has another title.)
            if ($theirs -contains $owner -or ($class -in 'ConsoleWindowClass', 'CASCADIA_HOSTING_WINDOW_CLASS', 'PseudoConsoleWindow' -and $title -like "*$name*")) {
              throw "a window came up while $name runs: '$title' ($class, of $(Whose ([uint32]$owner)))"
            }
          }
          Start-Sleep -Milliseconds 200
        } while ((Get-Date) -lt $looked)
        Write-Output "ok: $name runs ($($theirs -join ', ')) and has no window"
      }
      'forward' {
        $id, $seconds, $other, $pattern = $rest -split ' ', 4
        # (The window is moved, if it has to be, until the bar is on the screen whole: what is painted is read
        # off the screen, and the part of a bar that is beyond the screen's edge is not painted anywhere.)
        Whole $id
        $bar = Element $id
        if (-not $bars[$id]) { $bars[$id] = @{ value = -1.0; painted = 0; control = '' } }
        $was = $bars[$id]
        $awaited = if ($other) { Find $other } else { $null }
        $began = Get-Date
        $until = $began.AddSeconds([double]$seconds)
        $looked = $began
        $seen = New-Object System.Collections.Generic.List[string]
        $samples = 0; $came = $false; $first = $null; $width = 0
        while ((Get-Date) -lt $until) {
          # (Now and then the window is asked anew for the bar of this id: one that was made in the place of the
          # first is another control, however alike.)
          if (((Get-Date) - $looked).TotalMilliseconds -ge 700) {
            $looked = Get-Date
            $bar = Find $id
            if ($other) { $awaited = Find $other }
          }
          if (-not $bar) { break }
          $range = $null
          try {
            $control = $bar.GetRuntimeId() -join '.'
            # (A bar that only says that something is going on, the file being checked, has no value: the download is over.)
            if (-not $bar.TryGetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern, [ref]$range)) { break }
            $value = [Math]::Round(100 * ($range.Current.Value - $range.Current.Minimum) / [Math]::Max(1e-9, $range.Current.Maximum - $range.Current.Minimum), 2)
            $r = $bar.Current.BoundingRectangle
            # (No place: it is on its way out of the window, or into it.)
            if ($r.IsEmpty) { $looked = $began; Start-Sleep -Milliseconds 30; continue }
            # (The page moved it since, a line that came above it: it is brought back before it is counted again.)
            if (-not (OnScreen $r 0)) { Whole $id; $looked = $began; continue }
            $width = [int]$r.Width
            $painted = [DriveBar]::Painted([int]$r.X, [int]$r.Y, $width, [int]$r.Height)
            if (-not $bar.TryGetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern, [ref]$range)) { break }
            # (The value and the picture are of one moment only if the bar was in its place before the picture
            # and after it: one that was hidden or moved in between is not what the picture shows.)
            $after = $bar.Current.BoundingRectangle
            if ($after.IsEmpty -or -not $after.Equals($r)) { $looked = $began; Start-Sleep -Milliseconds 30; continue }
            $said = if ($awaited) { $awaited.Current.Name } else { '' }
          } catch {
            # (The element is no longer the window's: the window is asked for the one that is.)
            if ("$($_.Exception.GetType().Name) $($_.Exception.InnerException)" -notmatch 'ElementNotAvailable') { throw }
            $looked = $began
            Start-Sleep -Milliseconds 30
            continue
          }
          # (What was read while the awaited words were there already is of the time after the download.)
          if ($other -and $said -match $pattern) { $came = $true; break }
          $samples++
          if ($null -eq $first) { $first = $value }
          $now = '{0}%/{1}px' -f $value, $painted
          if ($seen.Count -eq 0 -or $seen[$seen.Count - 1] -ne $now) { $seen.Add($now) }
          $so = "after $samples looks, $([int]((Get-Date) - $began).TotalMilliseconds) ms: " + (($seen | Select-Object -Last 12) -join ' ')
          if ($was.control -and $control -ne $was.control) { throw "another bar has taken the place of $id ($so)" }
          if ($value -lt $was.value - 0.001) { throw "$id went back from $($was.value)% to $value% ($so)" }
          if ($painted -lt $was.painted - [Math]::Max(4, $width / 100)) { throw "$id was painted $($was.painted) pixels long and is $painted now, at $value% ($so)" }
          $was.control = $control
          $was.value = [Math]::Max($was.value, $value)
          $was.painted = [Math]::Max($was.painted, $painted)
        }
        if ($samples -eq 0) { throw "$id was not there to be looked at" }
        # (The bar went, or became one without a value, a moment before the words came.)
        for ($i = 0; $other -and -not $came -and $i -lt 25; $i++) {
          $awaited = Find $other
          if ($awaited -and $awaited.Current.Name -match $pattern) { $came = $true } else { Start-Sleep -Milliseconds 200 }
        }
        # (Painted where it can be seen: a bar outside the screen, or under another window, was not looked at.)
        if ($was.value -ge 5 -and $was.painted -lt $width * $was.value / 200) { throw "$id says $($was.value)% and $($was.painted) of its $width pixels are painted: it is under another window, or not drawn (looked at $samples times: $(($seen | Select-Object -Last 12) -join ' '))" }
        if ($other -and -not $came) { throw "$other did not say $pattern within $seconds s (${id}: $(($seen | Select-Object -Last 6) -join ' '))" }
        $distinct = @($seen | ForEach-Object { ($_ -split '%')[0] } | Select-Object -Unique).Count
        Write-Output "ok: $id only went forward: looked at $samples times in $([int]((Get-Date) - $began).TotalMilliseconds) ms, $distinct values from $first% to $($was.value)%, painted up to $($was.painted) of $width pixels, one control"
        Write-Output "seen: $($seen -join ' ')"
      }
      'height' {
        $id, $least, $most = $rest -split ' '
        $h = [int](Element $id).Current.BoundingRectangle.Height
        if ($h -lt [int]$least -or $h -gt [int]$most) { throw "$id is $h pixels high, not $least to $most" }
        Write-Output "ok: $id is $h pixels high"
      }
      'status' {
        $id, $seconds, $pattern = $rest -split ' ', 3
        $until = (Get-Date).AddSeconds([double]$seconds); $seen = ''
        while ($true) {
          try { $seen = (Element $id).Current.ItemStatus } catch { $seen = '' }
          if ($seen -match $pattern) { break }
          if ((Get-Date) -gt $until) { throw "after $seconds s the status of $id does not match '$pattern'; it is: $seen" }
          Start-Sleep -Milliseconds 300
        }
        Write-Output "ok: the status of $id matches '$pattern'"
      }
      'is' {
        # A switch, a ticked command of a menu, or one choice of several: whether it is on.
        $id, $wanted = $rest -split ' '
        $until = (Get-Date).AddSeconds(5); $now = ''
        while ($true) {
          $element = Element $id; $pattern = $null
          if ($element.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$pattern)) { $now = if ($pattern.Current.ToggleState -eq 'On') { 'on' } else { 'off' } }
          elseif ($element.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pattern)) { $now = if ($pattern.Current.IsSelected) { 'on' } else { 'off' } }
          else { throw "$id is neither on nor off" }
          if ($now -eq $wanted) { break }
          if ((Get-Date) -gt $until) { throw "$id is $now, not $wanted" }
          Start-Sleep -Milliseconds 300
        }
        Write-Output "ok: $id is $now"
      }
      'chosen' {
        # A box with a list of choices: which one is chosen.
        $id, $pattern = $rest -split ' ', 2
        $until = (Get-Date).AddSeconds(5); $now = ''
        while ($true) {
          $selection = $null
          if (-not (Element $id).TryGetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern, [ref]$selection)) { throw "$id has no choices" }
          $now = (@($selection.Current.GetSelection()) | ForEach-Object { $_.Current.Name }) -join ', '
          if ($now -match $pattern) { break }
          if ((Get-Date) -gt $until) { throw "$id has '$now' chosen, not '$pattern'" }
          Start-Sleep -Milliseconds 300
        }
        Write-Output "ok: $id has '$now' chosen"
      }
      'number' {
        # A box for a number: what it is set to.
        $id, $wanted = $rest -split ' '
        $until = (Get-Date).AddSeconds(5); $now = ''
        while ($true) {
          $pattern = $null
          if (-not (Element $id).TryGetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern, [ref]$pattern)) { throw "$id has no number" }
          $now = [string][int]$pattern.Current.Value
          if ($now -eq $wanted) { break }
          if ((Get-Date) -gt $until) { throw "$id is $now, not $wanted" }
          Start-Sleep -Milliseconds 300
        }
        Write-Output "ok: $id is $now"
      }
      'enabled' {
        # Whether a control can be used: enabled <id> <yes|no>
        $id, $wanted = $rest -split ' '
        $now = if ((Element $id).Current.IsEnabled) { 'yes' } else { 'no' }
        if ($now -ne $wanted) { throw "$id is enabled: $now, not $wanted" }
        Write-Output "ok: $id is enabled: $now"
      }
      'focused' {
        [void][Drive]::Front($main)
        $has = [System.Windows.Automation.AutomationElement]::FocusedElement
        $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
        $found = $false; $names = @()
        for ($e = $has; $e -and -not $found; $e = $walker.GetParent($e)) { $names += $e.Current.AutomationId; if ($e.Current.AutomationId -eq $rest) { $found = $true } }
        if (-not $found) { throw "the keyboard is not in $rest; it is in: $($names -join ' < ')" }
        Write-Output "ok: the keyboard is in $rest"
      }
      'absent' {
        if (Find $rest) { throw "$rest is on screen" }
        Write-Output "ok: there is no $rest"
      }
      'toggled' {
        $id, $wanted = $rest -split ' '
        $state = (Element $id).GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState
        if (($state -eq 'On') -ne ($wanted -eq 'on')) { throw "$id is $state" }
        Write-Output "ok: $id is $wanted"
      }
      'kill' {
        Stop-Process -Id $process.Id -Force
        $process.WaitForExit(10000) | Out-Null
        Start-Sleep -Milliseconds 500
        Write-Output 'ok: the app was ended at once'
      }
      'launch' {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $program; $info.Arguments = $rest; $info.UseShellExecute = $false
        foreach ($pair in $sceneEnvironment.GetEnumerator()) { $info.EnvironmentVariables[$pair.Key] = $pair.Value }
        [System.Diagnostics.Process]::Start($info) | Out-Null
        Write-Output "ok: started the app $rest"
      }
      'shell' {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = "$env:SystemRoot\System32\cmd.exe"; $info.Arguments = "/c $rest"; $info.UseShellExecute = $false; $info.CreateNoWindow = $true
        foreach ($pair in $sceneEnvironment.GetEnumerator()) { $info.EnvironmentVariables[$pair.Key] = $pair.Value }
        $ran = [System.Diagnostics.Process]::Start($info)
        $ran.WaitForExit(20000) | Out-Null
        Write-Output "ok: cmd /c $rest"
      }
      'copies' {
        $wanted, $seconds = $rest -split ' '; if (-not $seconds) { $seconds = 15 }
        $until = (Get-Date).AddSeconds([double]$seconds); $have = -1
        while ($have -ne [int]$wanted -and (Get-Date) -lt $until) {
          $have = @(Get-Process -Name DUX -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $program -and [Drive]::MainWindow([uint32]$_.Id) -ne [IntPtr]::Zero }).Count
          if ($have -ne [int]$wanted) { Start-Sleep -Milliseconds 500 }
        }
        if ($have -ne [int]$wanted) { throw "$have copies of the app have a window, not $wanted" }
        Write-Output "ok: $have copies of the app have a window"
      }
      'file' {
        $path, $seconds, $pattern = $rest -split ' ', 3
        $until = (Get-Date).AddSeconds([double]$seconds); $ok = $false
        while (-not $ok -and (Get-Date) -lt $until) {
          $ok = (Test-Path -LiteralPath $path) -and (-not $pattern -or ([IO.File]::ReadAllText($path) -match $pattern))
          if (-not $ok) { Start-Sleep -Milliseconds 300 }
        }
        if (-not $ok) { throw "$path is not there$(if ($pattern) { ", or does not say $pattern" })" }
        Write-Output "ok: $path is there"
      }
      'nomatch' {
        $path, $pattern = $rest -split ' ', 2
        if ((Test-Path -LiteralPath $path) -and ([IO.File]::ReadAllText($path) -match $pattern)) { throw "$path says $pattern" }
        Write-Output "ok: $path does not say $pattern"
      }
      'nofile' {
        if (Test-Path -LiteralPath $rest) { throw "$rest is there" }
        Write-Output "ok: there is no $rest"
      }
      { $_ -in 'registry', 'noregistry' } {
        $key, $name = $rest -split ' ', 2
        $there = Test-Path -LiteralPath "Registry::$key"
        $value = $null
        if ($there -and $name) { $item = Get-ItemProperty -LiteralPath "Registry::$key" -ErrorAction SilentlyContinue; $there = $null -ne $item -and $null -ne $item.PSObject.Properties[$name]; if ($there) { $value = $item.$name } }
        if ($word -eq 'registry') { if (-not $there) { throw "$rest is not in the registry" }; Write-Output "ok: $rest is in the registry$(if ($null -ne $value) { ": $value" })" }
        else { if ($there) { throw "$rest is in the registry" }; Write-Output "ok: $rest is not in the registry" }
      }
      'attach' {
        $before = $process.Id; $until = (Get-Date).AddSeconds([double]$rest); $main = [IntPtr]::Zero
        while ($main -eq [IntPtr]::Zero) {
          $next = Get-Process -Name DUX -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $before } | Sort-Object StartTime | Select-Object -Last 1
          if ($next) { $main = [Drive]::MainWindow([uint32]$next.Id) }
          if ($main -eq [IntPtr]::Zero) { if ((Get-Date) -gt $until) { throw "after $rest s no other copy of the app has a window" }; Start-Sleep -Milliseconds 500 }
        }
        $process = $next
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($main)
        Start-Sleep -Seconds 3
        $at = New-Object Drive+RECT; [Drive]::GetWindowRect($main, [ref]$at) | Out-Null
        Write-Output "ok: going on with $($process.Path), its window at $($at.L),$($at.T) to $($at.R),$($at.B)"
      }
      'items' {
        $id, $seconds, $pattern = $rest -split ' ', 3
        $until = (Get-Date).AddSeconds([double]$seconds); $seen = ''
        $named = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
        while ($true) {
          $seen = ''
          $found = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $named)
          if ($found) {
            $rows = @($found.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition) | Where-Object { $_.Current.ControlType.ProgrammaticName -match 'ListItem' })
            $seen = ($rows | ForEach-Object {
              $chosen = $null
              $mark = if ($_.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$chosen) -and $chosen.Current.IsSelected) { '>' } else { '' }
              $mark + $_.Current.Name }) -join ' | '
          }
          if ($found -and $seen -match $pattern) { break }
          if ((Get-Date) -gt $until) { throw "after $seconds s the rows of $id do not match '$pattern'; they are: $seen" }
          Start-Sleep -Milliseconds 250
        }
        Write-Output "ok: the rows of $id match '$pattern': $seen"
      }
      'selection' {
        $id, $pattern = $rest -split ' ', 2
        $text = (Element $id).GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
        $chosen = $text.GetSelection()
        $seen = ''
        if ($chosen.Count -gt 0) {
            # (Where it begins: the length of the text before it.)
            $before = $text.DocumentRange.Clone()
            $before.MoveEndpointByRange([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End, $chosen[0], [System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start)
            $words = $chosen[0].GetText(-1)
            $seen = "$($before.GetText(-1).Length):$($words.Length) $words".TrimEnd()
        }
        if ($seen -notmatch $pattern) { throw "the selection of $id does not match '$pattern'; it is: $seen" }
        Write-Output "ok: the selection of $id matches '$pattern'"
      }
      { $_ -eq 'hoverat' -or $_ -eq 'dropfiles' -or $_ -eq 'ctrlclickat' } {
        $id, $offset, $more = $rest -split ' ', 3
        $pattern = (Element $id).GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
        $range = $pattern.DocumentRange.Clone()
        $range.MoveEndpointByRange([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End, $range, [System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start)
        $range.Move([System.Windows.Automation.Text.TextUnit]::Character, [int]$offset) | Out-Null
        $range.MoveEndpointByUnit([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End, [System.Windows.Automation.Text.TextUnit]::Character, 1) | Out-Null
        $boxes = $range.GetBoundingRectangles()
        if ($boxes.Count -gt 0) { $x = [int]($boxes[0].X + $boxes[0].Width / 2); $y = [int]($boxes[0].Y + $boxes[0].Height / 2) }
        elseif ($word -eq 'dropfiles') {
          # (A text box with nothing in it, or the place after the last character: where its text begins.)
          $whole = (Element $id).Current.BoundingRectangle
          $x = [int]($whole.X + 24); $y = [int]($whole.Y + 14)
        } else { throw "the character at $offset of $id is not on screen" }
        [void][Drive]::Front($main)
        if ([Drive]::OwnerAt($x, $y) -ne [uint32]$process.Id) { [Drive]::Raise($main); Start-Sleep -Milliseconds 200 }
        if ([Drive]::OwnerAt($x, $y) -ne [uint32]$process.Id) { throw "the character at $offset of $id is covered by another program's window, or not on the screen" }
        if ($word -eq 'hoverat') {
          # (From a little away, so that the pointer is seen to arrive.)
          [Drive]::Move($x + 30, $y + 40); Start-Sleep -Milliseconds 150
          [Drive]::Move($x, $y)
          Start-Sleep -Milliseconds 300
        } elseif ($word -eq 'ctrlclickat') {
          [Drive]::Hold(0x11, $true)
          try { Start-Sleep -Milliseconds 60; [Drive]::Click($x, $y) } finally { Start-Sleep -Milliseconds 60; [Drive]::Hold(0x11, $false) }
          Start-Sleep -Milliseconds 400
        } else {
          # (As a folder's window gives them: with backslashes.)
          $said = [DriveDrag]::Files(@(($more -split '\|') | ForEach-Object { $_.Replace('/', '\') }), $x, $y)
          if ($said -eq 'None' -or $said -eq 'nothing was dragged') { throw "the files were not taken: $said" }
          Write-Output "ok: dropped ($said)"
          Start-Sleep -Milliseconds 500
        }
      }
      'pointer' {
        $x, $y = Reach $rest
        [Drive]::Move($x, $y)
        Start-Sleep -Milliseconds 300
      }
      default { throw "unknown step '$word'" }
    }
  } catch {
    Write-Output "failed: $line : $($_.Exception.Message)"
    # (Another program's window in front explains keys that did not arrive.)
    $who = [Drive]::Other($main)
    if ($who -ne 0) { Write-Output "note: a window of $(Whose $who) is in front of the app's" }
    # What the window looked like when the step failed: <folder>\failed.png.
    try {
      $r = New-Object Drive+RECT; [Drive]::GetWindowRect($main, [ref]$r) | Out-Null
      $bmp = New-Object System.Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
      $g = [System.Drawing.Graphics]::FromImage($bmp); $dc = $g.GetHdc()
      [Drive]::PrintWindow($main, $dc, 2) | Out-Null
      $g.ReleaseHdc($dc); $g.Dispose()
      $bmp.Save((Join-Path $Shots 'failed.png'), [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    } catch { }
    $failed = $true
    break
  }
}
if ($failed) { exit 1 }
Write-Output 'all steps done'
