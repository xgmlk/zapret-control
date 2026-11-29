using System;
using System.Threading;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Principal;
using Microsoft.Win32;

namespace ZapretControl
{
    // Opt-in autostart for the logged-on user, even when another administrator
    // supplies UAC credentials. Setup and services never touch this setting.
    internal static class AutostartManager
    {
        private const string RunKey =
            @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string ValueName = "ZapretControl";
        private const int WtsUserName = 5;
        private const int WtsDomainName = 7;

        [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool WTSQuerySessionInformation(
            IntPtr server, int sessionId, int infoClass,
            out IntPtr buffer, out int bytes);

        [DllImport("wtsapi32.dll")]
        private static extern void WTSFreeMemory(IntPtr buffer);

        private static string SessionField(int sessionId, int field)
        {
            IntPtr buffer;
            int bytes;
            if (!WTSQuerySessionInformation(
                    IntPtr.Zero, sessionId, field, out buffer, out bytes))
            {
                throw new InvalidOperationException("Не удалось определить пользователя сеанса.");
            }
            try
            {
                return Marshal.PtrToStringUni(buffer) ?? string.Empty;
            }
            finally
            {
                WTSFreeMemory(buffer);
            }
        }

        internal static string InteractiveUserSid()
        {
            int session = Process.GetCurrentProcess().SessionId;
            string user = SessionField(session, WtsUserName);
            string domain = SessionField(session, WtsDomainName);
            if (string.IsNullOrEmpty(user))
            {
                throw new InvalidOperationException("Интерактивный пользователь не найден.");
            }
            NTAccount account = new NTAccount(
                string.IsNullOrEmpty(domain) ? user : domain + "\\" + user);
            return ((SecurityIdentifier)account.Translate(
                typeof(SecurityIdentifier))).Value;
        }

        internal static bool SetEnabled(bool enabled, string executablePath)
        {
            if (string.IsNullOrEmpty(executablePath))
            {
                return false;
            }
            try
            {
                // HKCU of an elevated process may belong to the administrator
                // who supplied UAC credentials, not the logged-on user.
                return SetEnabledForSid(
                    enabled, executablePath, InteractiveUserSid());
            }
            catch (Exception)
            {
                return false;
            }
        }

        internal static bool SetEnabledForSid(
            bool enabled, string executablePath, string sid)
        {
            return SetEnabledForSidAt(
                enabled, executablePath, sid, RunKey, ValueName);
        }

        // The alternate path lets the selftest exercise the real HKEY_USERS
        // write without touching the user's actual Run key.
        internal static bool SetEnabledForSidAt(
            bool enabled, string executablePath, string sid,
            string keyPath, string valueName)
        {
            if (string.IsNullOrEmpty(executablePath) ||
                string.IsNullOrEmpty(sid) ||
                string.IsNullOrEmpty(keyPath) ||
                string.IsNullOrEmpty(valueName))
            {
                return false;
            }
            try
            {
                if (!string.Equals(new SecurityIdentifier(sid).Value, sid,
                        StringComparison.Ordinal))
                {
                    return false;
                }
                // The interactive user's hive is mounted under HKEY_USERS
                // while they are logged on. Never silently fall back to HKCU.
                using (RegistryKey hive = Registry.Users.OpenSubKey(sid, true))
                {
                    if (hive == null)
                    {
                        return false;
                    }
                    using (RegistryKey key = hive.CreateSubKey(keyPath))
                    {
                        if (key == null)
                        {
                            return false;
                        }
                        if (enabled)
                        {
                            key.SetValue(valueName,
                                "\"" + executablePath + "\" --autostart",
                                RegistryValueKind.String);
                        }
                        else
                        {
                            key.DeleteValue(valueName, false);
                        }
                        return true;
                    }
                }
            }
            catch (Exception)
            {
                return false;
            }
        }
    }

    // Cross-process handshake between GUI, its second launch and Setup.
    // The GUI owns the mutex and listens for the two events; a second launch
    // asks the first window to come forward, Setup asks it to exit before
    // replacing files. Names are local to the interactive session on purpose:
    // a service/session-0 process must never signal a user's window.
    internal static class TrayIntegration
    {
        internal const string MutexName = @"Local\ZapretControl.Gui";
        internal const string ShowEventName = @"Local\ZapretControl.Gui.Show";
        internal const string ExitEventName = @"Local\ZapretControl.Gui.Exit";

        internal static bool TryAcquire(out Mutex mutex)
        {
            mutex = null;
            try
            {
                bool created;
                Mutex candidate = new Mutex(true, MutexName, out created);
                if (!created)
                {
                    candidate.Dispose();
                    return false;
                }
                mutex = candidate;
                return true;
            }
            catch (Exception)
            {
                // A restricted token may forbid the named mutex. Running
                // without single-instance protection is better than refusing
                // to start at all; Setup still has the exit event.
                return true;
            }
        }

        // Opens an existing event without creating it: a signal must never
        // leave a stray kernel object behind when no GUI is running.
        internal static bool Signal(string name)
        {
            if (string.IsNullOrEmpty(name))
            {
                return false;
            }
            try
            {
                using (EventWaitHandle handle = EventWaitHandle.OpenExisting(name))
                {
                    handle.Set();
                    return true;
                }
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                return false;
            }
            catch (UnauthorizedAccessException)
            {
                return false;
            }
            catch (Exception)
            {
                return false;
            }
        }

        internal static bool SignalShow()
        {
            return Signal(ShowEventName);
        }

        // Setup calls this before waiting for the process. Returns false when
        // no GUI with the event exists (older build or app not running).
        internal static bool RequestExit()
        {
            return Signal(ExitEventName);
        }
    }
}
