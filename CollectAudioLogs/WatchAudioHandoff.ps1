# SPDX-License-Identifier: MIT

[CmdletBinding()]
param(
    [ValidateRange(1, 600)]
    [int] $DurationSeconds = 30,

    [ValidateRange(50, 2000)]
    [int] $SampleIntervalMilliseconds = 100
)

$ErrorActionPreference = 'Stop'

if (-not ('AudioHandoff.RenderDevices' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace AudioHandoff
{
    // MMDevice API, https://learn.microsoft.com/windows/win32/coreaudio/mmdevice-api
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"),
        InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDeviceEnumerator
    {
        IDeviceCollection EnumAudioEndpoints(int flow, uint stateMask);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IDevice endpoint);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"),
        InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDeviceCollection
    {
        uint GetCount();
        IDevice Item(uint index);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"),
        InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDevice
    {
        // The unused slots preserve the IMMDevice vtable layout.
        void Activate();
        void OpenPropertyStore();
        [return: MarshalAs(UnmanagedType.LPWStr)] string GetId();
    }

    public sealed class RenderDevices : IDisposable
    {
        const int Render = 0;
        const int Multimedia = 1;
        const uint Active = 1;
        const int DeviceNotFound = unchecked((int)0x80070490);
        readonly IDeviceEnumerator enumerator;
        readonly Dictionary<string, int> aliases = new Dictionary<string, int>();

        public RenderDevices()
        {
            var clsid = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
            enumerator = (IDeviceEnumerator)Activator.CreateInstance(Type.GetTypeFromCLSID(clsid));
        }

        string Alias(IDevice device)
        {
            try
            {
                string id = device.GetId();
                int alias;
                if (!aliases.TryGetValue(id, out alias))
                {
                    alias = aliases.Count + 1;
                    aliases.Add(id, alias);
                }
                return "output-" + alias;
            }
            finally
            {
                Marshal.ReleaseComObject(device);
            }
        }

        public string Snapshot()
        {
            IDevice device;
            int result = enumerator.GetDefaultAudioEndpoint(Render, Multimedia, out device);
            string defaultOutput = "none";
            if (result != DeviceNotFound)
            {
                Marshal.ThrowExceptionForHR(result);
                defaultOutput = Alias(device);
            }

            var active = new SortedSet<string>(StringComparer.Ordinal);
            IDeviceCollection devices = enumerator.EnumAudioEndpoints(Render, Active);
            try
            {
                uint count = devices.GetCount();
                for (uint index = 0; index < count; index++)
                    active.Add(Alias(devices.Item(index)));
            }
            finally
            {
                Marshal.ReleaseComObject(devices);
            }

            return "Default=" + defaultOutput + " Active=[" + String.Join(", ", active) + "]";
        }

        public void Dispose()
        {
            Marshal.ReleaseComObject(enumerator);
        }
    }
}
'@ -ErrorAction Stop
}

$devices = New-Object AudioHandoff.RenderDevices
try {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $canReadKeys = -not [Console]::IsInputRedirected -and $Host.Name -eq 'ConsoleHost'
    Write-Output 'Monitoring Windows multimedia outputs.'
    if ($canReadKeys) {
        Write-Output 'Press M when Windows shows Connected.'
    }
    $previous = $null
    while ($clock.Elapsed.TotalSeconds -lt $DurationSeconds) {
        while ($canReadKeys -and [Console]::KeyAvailable) {
            if ([Console]::ReadKey($true).Key -eq [ConsoleKey]::M) {
                Write-Output ('{0,7} ms  Connected (manual marker)' -f $clock.ElapsedMilliseconds)
            }
        }

        $snapshot = $devices.Snapshot()
        if ($snapshot -ne $previous) {
            Write-Output ('{0,7} ms  {1}' -f $clock.ElapsedMilliseconds, $snapshot)
            $previous = $snapshot
        }

        $remaining = ($DurationSeconds * 1000) - $clock.ElapsedMilliseconds
        if ($remaining -gt 0) {
            Start-Sleep -Milliseconds ([Math]::Min($SampleIntervalMilliseconds, $remaining))
        }
    }
}
finally {
    $devices.Dispose()
}
