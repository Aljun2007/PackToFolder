param(
    [switch]$NoRename,
    [switch]$NoPrompt,
    [switch]$Quiet,
    [switch]$Log,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Paths
)

$ErrorActionPreference = 'Stop'

# 多选时资源管理器可能为同一批文件并发启动多个脚本实例（一个文件一个实例）。
# 只允许一个实例真正执行，其余实例立即静默退出，避免重复建夹/弹窗。
$script:PackMutex = New-Object System.Threading.Mutex($false, 'Local\PackToFolder.Action')
try {
    $script:MutexAcquired = $script:PackMutex.WaitOne(0)
} catch [System.Threading.AbandonedMutexException] {
    $script:MutexAcquired = $true
}
if (-not $script:MutexAcquired) {
    exit 0
}

$script:LogFile = $null
if ($Log) {
    $script:LogFile = Join-Path $env:TEMP 'PackToFolder.log'
    Remove-Item -LiteralPath $script:LogFile -Force -ErrorAction SilentlyContinue
}
function Write-Log([string]$Message) {
    if ($script:LogFile) {
        Add-Content -LiteralPath $script:LogFile -Value ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss.fff'), $Message) -Encoding UTF8
    }
}

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class PFN
{
    public const uint GA_ROOT = 2;
    public const int LVM_FIRST = 0x1000;
    public const int LVM_GETITEMCOUNT = LVM_FIRST + 4;
    public const int LVM_SETITEMPOSITION = LVM_FIRST + 15;
    public const int LVM_GETITEMPOSITION = LVM_FIRST + 16;
    public const int LVM_SETITEMSTATE = LVM_FIRST + 43;
    public const int LVM_GETITEMSTATE = LVM_FIRST + 44;
    public const int LVM_GETITEMTEXTW = LVM_FIRST + 115;
    public const int LVM_EDITLABELW = LVM_FIRST + 118;
    public const int LVM_FIRSTMSG = LVM_FIRST;

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int L; public int T; public int R; public int B; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct LVITEMW
    {
        public uint mask;
        public int iItem;
        public int iSubItem;
        public uint state;
        public uint stateMask;
        public IntPtr pszText;
        public int cchTextMax;
        public int iImage;
        public IntPtr lParam;
        public int iIndent;
        public int iGroupId;
        public uint cColumns;
        public IntPtr puColumns;
        public IntPtr piColFmt;
        public int iGroup;
    }

    [DllImport("user32.dll")]
    public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]
    public static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")]
    public static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("user32.dll")]
    public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")]
    public static extern bool IsChild(IntPtr parent, IntPtr child);
    [DllImport("user32.dll")]
    public static extern bool GetCursorPos(out POINT point);
    [DllImport("user32.dll")]
    public static extern bool ScreenToClient(IntPtr hwnd, ref POINT point);
    [DllImport("user32.dll")]
    public static extern bool ClientToScreen(IntPtr hwnd, ref POINT point);
    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hwnd, int command);
    [DllImport("user32.dll")]
    public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetClassName(IntPtr hwnd, StringBuilder buffer, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string title);
    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam);
    public delegate bool EnumChildProc(IntPtr hwnd, IntPtr lParam);
    [DllImport("user32.dll")]
    public static extern bool EnumChildWindows(IntPtr parent, EnumChildProc callback, IntPtr lParam);
    public static IntPtr FindEditWindow(IntPtr parent)
    {
        IntPtr found = IntPtr.Zero;
        EnumChildWindows(parent, delegate (IntPtr hwnd, IntPtr lParam)
        {
            if (ClassOf(hwnd) == "Edit")
            {
                found = hwnd;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("kernel32.dll")]
    public static extern IntPtr OpenProcess(uint access, bool inherit, uint processId);
    [DllImport("kernel32.dll")]
    public static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")]
    public static extern IntPtr VirtualAllocEx(IntPtr process, IntPtr address, UIntPtr size, uint type, uint protect);
    [DllImport("kernel32.dll")]
    public static extern bool VirtualFreeEx(IntPtr process, IntPtr address, UIntPtr size, uint type);
    [DllImport("kernel32.dll")]
    public static extern bool WriteProcessMemory(IntPtr process, IntPtr address, byte[] buffer, UIntPtr size, out UIntPtr written);
    [DllImport("kernel32.dll")]
    public static extern bool ReadProcessMemory(IntPtr process, IntPtr address, byte[] buffer, UIntPtr size, out UIntPtr read);

    const uint PROCESS_VM = 0x438;
    const uint MEM_COMMIT_RESERVE = 0x3000;
    const uint PAGE_READWRITE = 0x04;
    const uint MEM_RELEASE = 0x8000;

    public static string LastDebug = "";

    public static POINT Cursor()
    {
        POINT p;
        GetCursorPos(out p);
        return p;
    }

    public static IntPtr Root(IntPtr hwnd)
    {
        return GetAncestor(hwnd, GA_ROOT);
    }

    public static IntPtr HitTest(POINT point)
    {
        return WindowFromPoint(point);
    }

    public static string ClassOf(IntPtr hwnd)
    {
        StringBuilder sb = new StringBuilder(256);
        GetClassName(hwnd, sb, 256);
        return sb.ToString();
    }

    // ---------------- 桌面图标列表 ----------------

    public static IntPtr DesktopList()
    {
        IntPtr progman = GetShellWindow();
        IntPtr defView = FindWindowEx(progman, IntPtr.Zero, "SHELLDLL_DefView", null);
        if (defView == IntPtr.Zero)
        {
            return IntPtr.Zero;
        }
        return FindWindowEx(defView, IntPtr.Zero, "SysListView32", null);
    }

    static string ItemText(IntPtr process, IntPtr listView, int index, IntPtr itemMemory, IntPtr textMemory)
    {
        int size = Marshal.SizeOf(typeof(LVITEMW));
        LVITEMW item = new LVITEMW();
        item.mask = 0x1;
        item.iItem = index;
        item.iSubItem = 0;
        item.pszText = textMemory;
        item.cchTextMax = 260;

        IntPtr local = Marshal.AllocHGlobal(size);
        byte[] bytes = new byte[size];
        try
        {
            Marshal.StructureToPtr(item, local, false);
            Marshal.Copy(local, bytes, 0, size);
        }
        finally
        {
            Marshal.FreeHGlobal(local);
        }

        UIntPtr written;
        if (!WriteProcessMemory(process, itemMemory, bytes, (UIntPtr)size, out written))
        {
            return null;
        }

        long length = (long)SendMessage(listView, LVM_GETITEMTEXTW, (IntPtr)index, itemMemory);
        if (length <= 0)
        {
            return "";
        }

        byte[] text = new byte[520];
        UIntPtr read;
        ReadProcessMemory(process, textMemory, text, (UIntPtr)520, out read);
        return Encoding.Unicode.GetString(text, 0, (int)length * 2);
    }

    static int FindIndex(IntPtr process, IntPtr listView, string name, IntPtr itemMemory, IntPtr textMemory)
    {
        int count = (int)SendMessage(listView, LVM_GETITEMCOUNT, IntPtr.Zero, IntPtr.Zero);
        for (int i = 0; i < count; i++)
        {
            string text = ItemText(process, listView, i, itemMemory, textMemory);
            if (text == name)
            {
                return i;
            }
        }
        return -1;
    }

    public static string[] DesktopSelected()
    {
        IntPtr listView = DesktopList();
        if (listView == IntPtr.Zero)
        {
            return new string[0];
        }

        uint pid;
        GetWindowThreadProcessId(listView, out pid);
        IntPtr process = OpenProcess(PROCESS_VM, false, pid);
        if (process == IntPtr.Zero)
        {
            return new string[0];
        }

        int size = Marshal.SizeOf(typeof(LVITEMW));
        IntPtr itemMemory = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)size, MEM_COMMIT_RESERVE, PAGE_READWRITE);
        IntPtr textMemory = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)520, MEM_COMMIT_RESERVE, PAGE_READWRITE);
        List<string> result = new List<string>();
        try
        {
            if (itemMemory == IntPtr.Zero || textMemory == IntPtr.Zero)
            {
                return result.ToArray();
            }
            int count = (int)SendMessage(listView, LVM_GETITEMCOUNT, IntPtr.Zero, IntPtr.Zero);
            for (int i = 0; i < count; i++)
            {
                long state = (long)SendMessage(listView, LVM_GETITEMSTATE, (IntPtr)i, (IntPtr)0x2);
                if ((state & 0x2) == 0)
                {
                    continue;
                }
                string text = ItemText(process, listView, i, itemMemory, textMemory);
                if (!string.IsNullOrEmpty(text))
                {
                    result.Add(text);
                }
            }
        }
        finally
        {
            if (itemMemory != IntPtr.Zero) { VirtualFreeEx(process, itemMemory, UIntPtr.Zero, MEM_RELEASE); }
            if (textMemory != IntPtr.Zero) { VirtualFreeEx(process, textMemory, UIntPtr.Zero, MEM_RELEASE); }
            CloseHandle(process);
        }
        return result.ToArray();
    }

    static void SelectItem(IntPtr process, IntPtr listView, int index, IntPtr itemMemory)
    {
        int size = Marshal.SizeOf(typeof(LVITEMW));
        LVITEMW item = new LVITEMW();
        item.mask = 0x8;
        item.iItem = index;
        item.state = 0x3;
        item.stateMask = 0x3;

        IntPtr local = Marshal.AllocHGlobal(size);
        byte[] bytes = new byte[size];
        try
        {
            Marshal.StructureToPtr(item, local, false);
            Marshal.Copy(local, bytes, 0, size);
        }
        finally
        {
            Marshal.FreeHGlobal(local);
        }

        UIntPtr written;
        WriteProcessMemory(process, itemMemory, bytes, (UIntPtr)size, out written);
        SendMessage(listView, LVM_SETITEMSTATE, (IntPtr)index, itemMemory);
    }

    public static string DesktopFirstPoint(string[] names)
    {
        IntPtr listView = DesktopList();
        if (listView == IntPtr.Zero)
        {
            return "";
        }

        uint pid;
        GetWindowThreadProcessId(listView, out pid);
        IntPtr process = OpenProcess(PROCESS_VM, false, pid);
        if (process == IntPtr.Zero)
        {
            return "";
        }

        int size = Marshal.SizeOf(typeof(LVITEMW));
        IntPtr itemMemory = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)size, MEM_COMMIT_RESERVE, PAGE_READWRITE);
        IntPtr textMemory = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)520, MEM_COMMIT_RESERVE, PAGE_READWRITE);
        IntPtr pointMemory = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)8, MEM_COMMIT_RESERVE, PAGE_READWRITE);
        try
        {
            if (itemMemory == IntPtr.Zero || textMemory == IntPtr.Zero || pointMemory == IntPtr.Zero)
            {
                return "";
            }

            int bestX = int.MaxValue;
            int bestY = int.MaxValue;
            bool found = false;
            foreach (string name in names)
            {
                int index = FindIndex(process, listView, name, itemMemory, textMemory);
                if (index < 0)
                {
                    continue;
                }

                SendMessage(listView, LVM_GETITEMPOSITION, (IntPtr)index, pointMemory);
                byte[] buffer = new byte[8];
                UIntPtr read;
                if (!ReadProcessMemory(process, pointMemory, buffer, (UIntPtr)8, out read))
                {
                    continue;
                }

                POINT point;
                point.X = BitConverter.ToInt32(buffer, 0);
                point.Y = BitConverter.ToInt32(buffer, 4);
                ClientToScreen(listView, ref point);

                if (!found || point.Y < bestY || (point.Y == bestY && point.X < bestX))
                {
                    bestX = point.X;
                    bestY = point.Y;
                    found = true;
                }
            }
            return found ? bestX + "," + bestY : "";
        }
        finally
        {
            if (itemMemory != IntPtr.Zero) { VirtualFreeEx(process, itemMemory, UIntPtr.Zero, MEM_RELEASE); }
            if (textMemory != IntPtr.Zero) { VirtualFreeEx(process, textMemory, UIntPtr.Zero, MEM_RELEASE); }
            if (pointMemory != IntPtr.Zero) { VirtualFreeEx(process, pointMemory, UIntPtr.Zero, MEM_RELEASE); }
            CloseHandle(process);
        }
    }

    public static string DesktopRenameAndPosition(string name, int screenX, int screenY)
    {
        IntPtr listView = DesktopList();
        if (listView == IntPtr.Zero)
        {
            return "no-desktop-list";
        }

        uint pid;
        GetWindowThreadProcessId(listView, out pid);
        IntPtr process = OpenProcess(PROCESS_VM, false, pid);
        if (process == IntPtr.Zero)
        {
            return "open-process-failed";
        }

        int size = Marshal.SizeOf(typeof(LVITEMW));
        IntPtr itemMemory = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)size, MEM_COMMIT_RESERVE, PAGE_READWRITE);
        IntPtr textMemory = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)520, MEM_COMMIT_RESERVE, PAGE_READWRITE);
        try
        {
            if (itemMemory == IntPtr.Zero || textMemory == IntPtr.Zero)
            {
                return "alloc-failed";
            }

            int index = -1;
            for (int attempt = 0; attempt < 25; attempt++)
            {
                index = FindIndex(process, listView, name, itemMemory, textMemory);
                if (index >= 0)
                {
                    break;
                }
                System.Threading.Thread.Sleep(80);
            }
            if (index < 0)
            {
                return "not-found";
            }

            POINT point = new POINT();
            point.X = screenX;
            point.Y = screenY;
            ScreenToClient(listView, ref point);

            RECT rect;
            GetWindowRect(listView, out rect);
            int width = rect.R - rect.L;
            int height = rect.B - rect.T;
            if (point.X < 4) { point.X = 4; }
            if (point.Y < 4) { point.Y = 4; }
            if (point.X > width - 80) { point.X = width - 80; }
            if (point.Y > height - 80) { point.Y = height - 80; }

            int position = (point.Y << 16) | point.X;
            SendMessage(listView, LVM_SETITEMPOSITION, (IntPtr)index, (IntPtr)position);

            SelectItem(process, listView, index, itemMemory);

            IntPtr edit = SendMessage(listView, LVM_EDITLABELW, (IntPtr)index, IntPtr.Zero);
            if (edit == IntPtr.Zero)
            {
                keybd_event(0x12, 0, 0, UIntPtr.Zero);
                keybd_event(0x12, 0, 2, UIntPtr.Zero);
                SetForegroundWindow(GetShellWindow());
                System.Threading.Thread.Sleep(260);
                edit = SendMessage(listView, LVM_EDITLABELW, (IntPtr)index, IntPtr.Zero);
            }
            return edit == IntPtr.Zero ? "edit-failed" : "ok";
        }
        finally
        {
            if (itemMemory != IntPtr.Zero) { VirtualFreeEx(process, itemMemory, UIntPtr.Zero, MEM_RELEASE); }
            if (textMemory != IntPtr.Zero) { VirtualFreeEx(process, textMemory, UIntPtr.Zero, MEM_RELEASE); }
            CloseHandle(process);
        }
    }

    // ---------------- 资源管理器 Shell 视图 ----------------

    public static string ExplorerFirstPoint(object document, string[] paths)
    {
        try
        {
            IServiceProviderP serviceProvider = (IServiceProviderP)document;
            Guid service = new Guid("4C96BE40-915C-11CF-99D3-00AA004AE837");
            Guid browserId = typeof(IShellBrowserP).GUID;
            IntPtr browserPointer;
            if (serviceProvider.QueryService(ref service, ref browserId, out browserPointer) != 0 || browserPointer == IntPtr.Zero)
            {
                return "";
            }

            IShellBrowserP browser = (IShellBrowserP)Marshal.GetObjectForIUnknown(browserPointer);
            IShellViewP view;
            if (browser.QueryActiveShellView(out view) != 0)
            {
                return "";
            }

            IntPtr viewWindow;
            view.GetWindow(out viewWindow);

            Guid folderViewId = typeof(IFolderViewP).GUID;
            IntPtr folderViewPointer;
            if (Marshal.QueryInterface(Marshal.GetIUnknownForObject(view), ref folderViewId, out folderViewPointer) != 0 || folderViewPointer == IntPtr.Zero)
            {
                return "";
            }

            IFolderViewP folderView = (IFolderViewP)Marshal.GetObjectForIUnknown(folderViewPointer);
            int bestX = int.MaxValue;
            int bestY = int.MaxValue;
            bool found = false;

            foreach (string path in paths)
            {
                IntPtr absolutePidl;
                uint attributes;
                if (SHParseDisplayName(path, IntPtr.Zero, out absolutePidl, 0, out attributes) != 0 || absolutePidl == IntPtr.Zero)
                {
                    continue;
                }

                try
                {
                    Guid folderId = new Guid("000214E6-0000-0000-C000-000000000046");
                    IntPtr parentFolder;
                    IntPtr childPidl;
                    int hr = SHBindToParent(absolutePidl, ref folderId, out parentFolder, out childPidl);
                    if (parentFolder != IntPtr.Zero)
                    {
                        Marshal.Release(parentFolder);
                    }
                    if (hr != 0)
                    {
                        continue;
                    }

                    POINT point;
                    if (folderView.GetItemPosition(childPidl, out point) != 0)
                    {
                        continue;
                    }
                    ClientToScreen(viewWindow, ref point);

                    if (!found || point.Y < bestY || (point.Y == bestY && point.X < bestX))
                    {
                        bestX = point.X;
                        bestY = point.Y;
                        found = true;
                    }
                }
                finally
                {
                    ILFree(absolutePidl);
                }
            }
            return found ? bestX + "," + bestY : "";
        }
        catch
        {
            return "";
        }
    }

    public static string ExplorerRenameAndPosition(object document, string fullPath, int screenX, int screenY)
    {
        try
        {
            IServiceProviderP serviceProvider = (IServiceProviderP)document;
            Guid service = new Guid("4C96BE40-915C-11CF-99D3-00AA004AE837");
            Guid browserId = typeof(IShellBrowserP).GUID;
            IntPtr browserPointer;
            int hr = serviceProvider.QueryService(ref service, ref browserId, out browserPointer);
            if (hr != 0 || browserPointer == IntPtr.Zero)
            {
                return "QueryService 0x" + hr.ToString("X8");
            }

            IShellBrowserP browser = (IShellBrowserP)Marshal.GetObjectForIUnknown(browserPointer);
            IShellViewP view;
            hr = browser.QueryActiveShellView(out view);
            if (hr != 0)
            {
                return "QueryActiveShellView 0x" + hr.ToString("X8");
            }

            IntPtr viewWindow;
            view.GetWindow(out viewWindow);

            IntPtr topWindow = GetAncestor(viewWindow, GA_ROOT);
            bool activated = false;
            view.Refresh();
            System.Threading.Thread.Sleep(400);
            ShowWindow(topWindow, 9);
            keybd_event(0x12, 0, 0, UIntPtr.Zero);
            keybd_event(0x12, 0, 2, UIntPtr.Zero);
            SetForegroundWindow(topWindow);
            activated = true;
            System.Threading.Thread.Sleep(220);
            view.UIActivate(2);
            System.Threading.Thread.Sleep(320);

            IntPtr absolutePidl;
            uint attributes;
            hr = SHParseDisplayName(fullPath, IntPtr.Zero, out absolutePidl, 0, out attributes);
            if (hr != 0 || absolutePidl == IntPtr.Zero)
            {
                return "SHParseDisplayName 0x" + hr.ToString("X8");
            }

            try
            {
                Guid folderId = new Guid("000214E6-0000-0000-C000-000000000046");
                IntPtr folderPointer;
                IntPtr childPidl;
                hr = SHBindToParent(absolutePidl, ref folderId, out folderPointer, out childPidl);
                if (folderPointer != IntPtr.Zero)
                {
                    Marshal.Release(folderPointer);
                }
                if (hr != 0)
                {
                    return "SHBindToParent 0x" + hr.ToString("X8");
                }

                POINT point = new POINT();
                point.X = screenX;
                point.Y = screenY;
                IntPtr hit = WindowFromPoint(point);
                bool insideView = hit == viewWindow || IsChild(viewWindow, hit);

                if (insideView)
                {
                    RECT rect;
                    GetWindowRect(viewWindow, out rect);
                    if (point.X < rect.L + 6) { point.X = rect.L + 6; }
                    if (point.Y < rect.T + 6) { point.Y = rect.T + 6; }
                    if (point.X > rect.R - 6) { point.X = rect.R - 6; }
                    if (point.Y > rect.B - 6) { point.Y = rect.B - 6; }

                    Guid folderViewId = typeof(IFolderViewP).GUID;
                    IntPtr folderViewPointer;
                    hr = Marshal.QueryInterface(Marshal.GetIUnknownForObject(view), ref folderViewId, out folderViewPointer);
                    if (hr == 0 && folderViewPointer != IntPtr.Zero)
                    {
                        IFolderViewP folderView = (IFolderViewP)Marshal.GetObjectForIUnknown(folderViewPointer);
                        IntPtr pidls = Marshal.AllocHGlobal(IntPtr.Size);
                        Marshal.WriteIntPtr(pidls, childPidl);
                        IntPtr pointMemory = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(POINT)));
                        Marshal.StructureToPtr(point, pointMemory, false);
                        folderView.SelectAndPositionItems(1, pidls, pointMemory, 0x1 | 0x4 | 0x8 | 0x80 | 0x20);
                        Marshal.FreeHGlobal(pointMemory);
                        Marshal.FreeHGlobal(pidls);
                    }
                }

                hr = view.SelectItem(childPidl, 0x3 | 0x4 | 0x8);
                if (hr != 0)
                {
                    System.Threading.Thread.Sleep(260);
                    view.UIActivate(2);
                    hr = view.SelectItem(childPidl, 0x3 | 0x4 | 0x8);
                }
                IntPtr editWindow = FindEditWindow(viewWindow);
                LastDebug = "fg=" + GetForegroundWindow() + ";top=" + topWindow + ";activated=" + activated + ";view=" + viewWindow + ";edit=" + editWindow;
                return hr == 0 ? "ok" : "SelectItem 0x" + hr.ToString("X8");
            }
            finally
            {
                ILFree(absolutePidl);
            }
        }
        catch (Exception ex)
        {
            return "error:" + ex.Message;
        }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHParseDisplayName(string name, IntPtr bindContext, out IntPtr pidl, uint attributesIn, out uint attributesOut);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    public static extern void SHChangeNotify(int eventId, uint flags, string item1, IntPtr item2);
    [DllImport("shell32.dll")]
    static extern int SHBindToParent(IntPtr pidl, ref Guid riid, out IntPtr parent, out IntPtr child);
    [DllImport("shell32.dll")]
    static extern void ILFree(IntPtr pidl);
}

[ComImport, Guid("6D5140C1-7436-11CE-8034-00AA006009FA"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IServiceProviderP
{
    [PreserveSig] int QueryService(ref Guid service, ref Guid riid, out IntPtr result);
}

[ComImport, Guid("000214E2-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IShellBrowserP
{
    [PreserveSig] int GetWindow(out IntPtr hwnd);
    [PreserveSig] int ContextSensitiveHelp([MarshalAs(UnmanagedType.Bool)] bool enterMode);
    [PreserveSig] int InsertMenusSB(IntPtr sharedMenu, IntPtr menuWidths);
    [PreserveSig] int SetMenuSB(IntPtr sharedMenu, IntPtr oleMenu, IntPtr activeObject);
    [PreserveSig] int RemoveMenusSB(IntPtr sharedMenu);
    [PreserveSig] int SetStatusTextSB(IntPtr statusText);
    [PreserveSig] int EnableModelessSB([MarshalAs(UnmanagedType.Bool)] bool enable);
    [PreserveSig] int TranslateAcceleratorSB(IntPtr message, ushort id);
    [PreserveSig] int BrowseObject(IntPtr pidl, uint flags);
    [PreserveSig] int GetViewStateStream(uint mode, out IntPtr stream);
    [PreserveSig] int GetControlWindow(uint id, out IntPtr hwnd);
    [PreserveSig] int SendControlMsg(uint id, uint message, IntPtr wParam, IntPtr lParam, out IntPtr result);
    [PreserveSig] int QueryActiveShellView(out IShellViewP view);
    [PreserveSig] int OnViewWindowActive(IShellViewP view);
    [PreserveSig] int SetToolbarItems(IntPtr buttons, uint count, uint flags);
}

[ComImport, Guid("000214E3-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IShellViewP
{
    [PreserveSig] int GetWindow(out IntPtr hwnd);
    [PreserveSig] int ContextSensitiveHelp([MarshalAs(UnmanagedType.Bool)] bool enterMode);
    [PreserveSig] int TranslateAccelerator(IntPtr message);
    [PreserveSig] int EnableModeless([MarshalAs(UnmanagedType.Bool)] bool enable);
    [PreserveSig] int UIActivate(uint state);
    [PreserveSig] int Refresh();
    [PreserveSig] int CreateViewWindow(IShellViewP previousView, IntPtr folderSettings, IntPtr browser, IntPtr rect, out IntPtr hwnd);
    [PreserveSig] int DestroyViewWindow();
    [PreserveSig] int GetCurrentInfo(IntPtr folderSettings);
    [PreserveSig] int AddPropertySheetPages(uint reserved, IntPtr callback, IntPtr lParam);
    [PreserveSig] int SaveViewState();
    [PreserveSig] int SelectItem(IntPtr pidlItem, uint flags);
    [PreserveSig] int GetItemObject(uint item, ref Guid riid, out IntPtr result);
}

[ComImport, Guid("cde725b0-ccc9-4519-917e-325d72fab4ce"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IFolderViewP
{
    [PreserveSig] int GetCurrentViewMode(out uint viewMode);
    [PreserveSig] int SetCurrentViewMode(uint viewMode);
    [PreserveSig] int GetFolder(ref Guid riid, out IntPtr folder);
    [PreserveSig] int Item(int index, out IntPtr pidl);
    [PreserveSig] int ItemCount(uint flags, out int count);
    [PreserveSig] int Items(uint flags, ref Guid riid, out IntPtr items);
    [PreserveSig] int GetSelectionMarkedItem(out int index);
    [PreserveSig] int GetFocusedItem(out int index);
    [PreserveSig] int GetItemPosition(IntPtr pidl, out PFN.POINT point);
    [PreserveSig] int GetSpacing(out PFN.POINT point);
    [PreserveSig] int GetDefaultSpacing(out PFN.POINT point);
    [PreserveSig] int GetAutoArrange();
    [PreserveSig] int SelectItem(int index, uint flags);
    [PreserveSig] int SelectAndPositionItems(uint count, IntPtr pidls, IntPtr points, uint flags);
}
'@

try { [PFN]::SetProcessDpiAwarenessContext([IntPtr](-4)) | Out-Null } catch { }

function Show-PackMessage([string]$Text, [string]$Title = '打包') {
    if ($Quiet) {
        Write-Log ("message: " + $Text)
        return
    }
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show($Text, $Title, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
}

function Get-UniquePathList([string[]]$Items) {
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $result = New-Object 'System.Collections.Generic.List[string]'
    foreach ($item in $Items) {
        if ([string]::IsNullOrWhiteSpace($item)) { continue }
        if ($item -eq '%*') { continue }
        $candidate = $item.Trim('"')
        if (-not (Test-Path -LiteralPath $candidate)) { continue }
        try { $full = (Resolve-Path -LiteralPath $candidate -ErrorAction Stop).Path } catch { continue }
        if ($seen.Add($full)) { $result.Add($full) }
    }
    return ,$result.ToArray()
}

function Test-ArgsCoveredBySelection([string[]]$ArgumentPaths, [string[]]$SelectionPaths) {
    if (-not $ArgumentPaths -or $ArgumentPaths.Count -eq 0) { return $true }
    if (-not $SelectionPaths -or $SelectionPaths.Count -eq 0) { return $false }
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($sp in $SelectionPaths) {
        try { $set.Add([IO.Path]::GetFullPath($sp)) | Out-Null } catch { }
    }
    foreach ($ap in $ArgumentPaths) {
        try { $full = [IO.Path]::GetFullPath($ap) } catch { return $false }
        if (-not $set.Contains($full)) { return $false }
    }
    return $true
}

function Get-UniqueDestination([string]$Directory, [string]$Name) {
    $candidate = Join-Path $Directory $Name
    if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    $base = [IO.Path]::GetFileNameWithoutExtension($Name)
    $extension = [IO.Path]::GetExtension($Name)
    for ($i = 2; $i -lt 10000; $i++) {
        $candidate = Join-Path $Directory ("$base ($i)$extension")
        if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    throw "无法生成唯一的文件名：$Name"
}

function Move-IntoFolder([string]$Source, [string]$DestinationDirectory, $ErrorList) {
    $name = [IO.Path]::GetFileName($Source)
    if ([string]::IsNullOrEmpty($name)) {
        $ErrorList.Add("无法移动根目录：$Source")
        return $false
    }
    $destination = Get-UniqueDestination $DestinationDirectory $name
    try {
        if ([IO.Directory]::Exists($Source)) {
            [IO.Directory]::Move($Source, $destination)
        } else {
            [IO.File]::Move($Source, $destination)
        }
        return $true
    } catch {
        try {
            if ([IO.Directory]::Exists($Source)) {
                Copy-Item -LiteralPath $Source -Destination $destination -Recurse -Force -ErrorAction Stop
                Remove-Item -LiteralPath $Source -Recurse -Force -ErrorAction Stop
            } else {
                Copy-Item -LiteralPath $Source -Destination $destination -Force -ErrorAction Stop
                Remove-Item -LiteralPath $Source -Force -ErrorAction Stop
            }
            return $true
        } catch {
            # 复制成功但删除原文件失败时，回滚副本，避免留下“看起来像复制”的重复文件
            try {
                if (Test-Path -LiteralPath $destination) {
                    Remove-Item -LiteralPath $destination -Recurse -Force -ErrorAction SilentlyContinue
                }
            } catch { }
            $ErrorList.Add("$name：$($_.Exception.Message)")
            return $false
        }
    }
}

# 1. 记录鼠标位置与调用来源
$cursor = [PFN]::Cursor()
$hit = [PFN]::HitTest($cursor)
$hitRoot = [PFN]::Root($hit)
$foreground = [PFN]::GetForegroundWindow()
$foregroundRoot = [PFN]::Root($foreground)
$desktopClasses = @('Progman', 'WorkerW')
$explorerClasses = @('CabinetWClass', 'ExploreWClass')
$fgClass = [PFN]::ClassOf($foregroundRoot)
$hitClass = [PFN]::ClassOf($hitRoot)
$isDesktop = $desktopClasses -contains $fgClass
if (-not $isDesktop -and $explorerClasses -notcontains $fgClass) {
    $isDesktop = $desktopClasses -contains $hitClass
}

Write-Log ("context: desktop={0}; fgClass={1}; hitClass={2}; foreground={3}" -f $isDesktop, $fgClass, $hitClass, $foreground)

$argPaths = Get-UniquePathList $Paths
$paths = @()
$pathsSource = ''
$effectiveDesktop = $false
$window = $null
$shell = New-Object -ComObject Shell.Application

if (-not $isDesktop) {
    $matching = @()
    foreach ($candidate in @($shell.Windows())) {
        try {
            $handle = [IntPtr]$candidate.HWND
            if ($handle -eq $hitRoot -or $handle -eq $foregroundRoot -or $handle -eq $foreground) {
                $matching += $candidate
            }
        } catch { }
    }

    # 优先读取当前真实选择，但仅当参数是选择的子集时才使用：
    # 既支持“多选时每个文件各启动一个实例”，又不会误打包无关的旧选择。
    foreach ($candidate in $matching) {
        try {
            $selected = @($candidate.Document.SelectedItems())
            if ($selected.Count -gt 0) {
                $selectedPaths = Get-UniquePathList @($selected | ForEach-Object { $_.Path })
                if ($selectedPaths.Count -gt 0 -and (Test-ArgsCoveredBySelection $argPaths $selectedPaths)) {
                    $window = $candidate
                    $paths = $selectedPaths
                    $pathsSource = 'explorer'
                    $effectiveDesktop = $false
                    break
                }
            }
        } catch { }
    }

    if ($paths.Count -eq 0 -and $argPaths.Count -gt 0) {
        $paths = $argPaths
        $pathsSource = 'args'
        $effectiveDesktop = $false
    }

    if ($null -eq $window -and $paths.Count -gt 0) {
        $expectedParent = Split-Path -Parent $paths[0]
        foreach ($candidate in $matching) {
            try {
                if ($candidate.Document.Folder.Self.Path -eq $expectedParent) {
                    $window = $candidate
                    break
                }
            } catch { }
        }
        if ($null -eq $window -and $matching.Count -gt 0) {
            $window = $matching[0]
        }
    }
} else {
    $names = @([PFN]::DesktopSelected())
    if ($names.Count -gt 0) {
        $items = @($shell.Namespace(0).Items())
        $resolved = New-Object 'System.Collections.Generic.List[string]'
        foreach ($name in $names) {
            $item = $items | Where-Object {
                $_.Name -eq $name -or
                [IO.Path]::GetFileName($_.Path) -eq $name -or
                ($_.Name + [IO.Path]::GetExtension($_.Path)) -eq $name
            } | Select-Object -First 1
            if ($null -ne $item) {
                $itemPath = $item.Path
                if ($itemPath -match '^[A-Za-z]:\\' -and (Test-Path -LiteralPath $itemPath)) {
                    $resolved.Add($itemPath)
                }
            }
        }
        if ($resolved.Count -gt 0) {
            $desktopPaths = Get-UniquePathList $resolved.ToArray()
            if (Test-ArgsCoveredBySelection $argPaths $desktopPaths) {
                $paths = $desktopPaths
                $pathsSource = 'desktop'
                $effectiveDesktop = $true
            }
        }
    }
    if ($paths.Count -eq 0 -and $argPaths.Count -gt 0) {
        $paths = $argPaths
        $pathsSource = 'args'
        $effectiveDesktop = $false
    }
}

if ($paths.Count -eq 0) {
    # 并发调用的落败实例或选择已失效：静默退出，不弹窗
    Write-Log 'no paths; silent exit'
    exit 0
}

# 2. 确定目标目录
$parent = $null
if ($effectiveDesktop) {
    $parent = [Environment]::GetFolderPath('Desktop')
} elseif ($pathsSource -eq 'explorer' -and $null -ne $window) {
    try {
        $folderPath = $window.Document.Folder.Self.Path
        if ($folderPath -and [IO.Directory]::Exists($folderPath)) { $parent = $folderPath }
    } catch { }
}
if (-not $parent) {
    $parent = Split-Path -Parent $paths[0]
}

# 如果选中的文件夹本身就是当前窗口目录，或当前目录位于选中文件夹内部，
# 把新文件夹放到该文件夹的父目录，避免出现“把文件夹移进它自己的子文件夹”。
if ($parent) {
    $normalizedParent = [IO.Path]::GetFullPath($parent).TrimEnd('\')
    foreach ($selectedPath in $paths) {
        if ([IO.Directory]::Exists($selectedPath)) {
            $normalizedSelected = [IO.Path]::GetFullPath($selectedPath).TrimEnd('\')
            if ($normalizedParent -eq $normalizedSelected -or
                $normalizedParent.StartsWith($normalizedSelected + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                $candidateParent = Split-Path -Parent $selectedPath
                if ($candidateParent -and [IO.Directory]::Exists($candidateParent)) {
                    $parent = $candidateParent
                    $normalizedParent = [IO.Path]::GetFullPath($parent).TrimEnd('\')
                }
                break
            }
        }
    }
}

if (-not $parent -or -not [IO.Directory]::Exists($parent)) {
    Show-PackMessage "无法确定要放置文件夹的位置：`n$parent"
    exit 1
}

# 记录第一个（最靠左上角）选中项原来的位置，稍后把新文件夹放到那里
$placeX = $cursor.X
$placeY = $cursor.Y
try {
    $firstPoint = ''
    if ($effectiveDesktop) {
        $desktopItems = @($shell.Namespace(0).Items())
        $desktopNames = New-Object 'System.Collections.Generic.List[string]'
        foreach ($itemPath in $paths) {
            $match = $desktopItems | Where-Object { $_.Path -eq $itemPath } | Select-Object -First 1
            if ($null -ne $match) {
                $desktopNames.Add($match.Name)
                $leaf = [IO.Path]::GetFileName($match.Path)
                if ($leaf -ne $match.Name) { $desktopNames.Add($leaf) }
            }
        }
        if ($desktopNames.Count -gt 0) {
            $firstPoint = [PFN]::DesktopFirstPoint($desktopNames.ToArray())
        }
    } elseif ($null -ne $window) {
        $firstPoint = [PFN]::ExplorerFirstPoint($window.Document, [string[]]$paths)
    }
    if ($firstPoint) {
        $parts = $firstPoint.Split(',')
        $placeX = [int]$parts[0]
        $placeY = [int]$parts[1]
    }
} catch { }
Write-Log ("place: {0},{1}" -f $placeX, $placeY)

# 3. 新建文件夹
$systemLocale = ''
try { $systemLocale = (Get-WinSystemLocale).Name } catch { }
if (-not $systemLocale) { $systemLocale = [System.Globalization.CultureInfo]::CurrentCulture.Name }
$baseName = if ($systemLocale -like 'zh*') { '新建文件夹' } else { 'New folder' }
$folderName = $baseName
$index = 2
while (Test-Path -LiteralPath (Join-Path $parent $folderName)) {
    $folderName = "$baseName ($index)"
    $index++
}
$folderPath = Join-Path $parent $folderName
try {
    [IO.Directory]::CreateDirectory($folderPath) | Out-Null
} catch {
    Show-PackMessage "新建文件夹失败：`n$($_.Exception.Message)"
    exit 1
}
try { [PFN]::SHChangeNotify(0x00000008, 0x00001005, $folderPath, [IntPtr]::Zero) } catch { }

Write-Log ("target: parent={0}; folder={1}; windowFound={2}; paths={3}" -f $parent, $folderName, ($null -ne $window), $paths.Count)

# 4. 移入选中项
$moveErrors = New-Object 'System.Collections.Generic.List[string]'
$moved = 0
foreach ($item in $paths) {
    if (Move-IntoFolder $item $folderPath $moveErrors) { $moved++ }
}

if ($moved -eq 0) {
    try { [IO.Directory]::Delete($folderPath, $true) } catch { }
    $detail = if ($moveErrors.Count -gt 0) { $moveErrors -join "`n" } else { '没有可移动的项目。' }
    Show-PackMessage "打包失败：`n$detail"
    exit 1
}

# 主动刷新源目录和目标目录，避免桌面/资源管理器残留旧图标（看起来像“复制”）
$refreshDirs = @($paths | ForEach-Object { Split-Path -Parent $_ }) + @($parent)
foreach ($refreshDir in ($refreshDirs | Where-Object { $_ } | Sort-Object -Unique)) {
    try { [PFN]::SHChangeNotify(0x00001000, 0x00001005, $refreshDir, [IntPtr]::Zero) } catch { }
}

# 5. 在资源管理器 / 桌面上启动原位重命名
if (-not $NoRename) {
    $renameStatus = ''
    try {
        if ($effectiveDesktop) {
            $renameStatus = [PFN]::DesktopRenameAndPosition($folderName, $placeX, $placeY)
        } elseif ($null -ne $window) {
            $renameStatus = [PFN]::ExplorerRenameAndPosition($window.Document, $folderPath, $placeX, $placeY)
        }
    } catch {
        $renameStatus = "error: $($_.Exception.Message)"
    }
    Write-Log ("rename: desktop={0}; window={1}; status={2}" -f $effectiveDesktop, ($null -ne $window), $renameStatus)
    Write-Log ("debug: " + [PFN]::LastDebug)

    if ($renameStatus -ne 'ok' -and -not $NoPrompt) {
        Add-Type -AssemblyName Microsoft.VisualBasic
        $newName = [Microsoft.VisualBasic.Interaction]::InputBox("输入文件夹名称，然后按回车：", "打包", $folderName)
        if ($newName -and $newName.Trim() -ne '' -and $newName.Trim() -ne $folderName) {
            try {
                Rename-Item -LiteralPath $folderPath -NewName $newName.Trim() -ErrorAction Stop
            } catch {
                Show-PackMessage "重命名失败：`n$($_.Exception.Message)"
            }
        }
    }
}

exit 0
