# SPDX-License-Identifier: MIT

[CmdletBinding(DefaultParameterSetName = 'Watch', SupportsShouldProcess)]
param(
    [Parameter(ParameterSetName = 'Watch')]
    [ValidateRange(1, 600)]
    [int] $DurationSeconds = 30,

    [Parameter(ParameterSetName = 'Watch')]
    [ValidateRange(50, 2000)]
    [int] $SampleIntervalMilliseconds = 100,

    [Parameter(Mandatory, ParameterSetName = 'List')]
    [switch] $ListOutputs,

    [Parameter(Mandatory, ParameterSetName = 'SetMute')]
    [ValidateNotNullOrEmpty()]
    [string] $OutputName,

    [Parameter(Mandatory, ParameterSetName = 'SetMute')]
    [bool] $OutputMuted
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
        [return: MarshalAs(UnmanagedType.IUnknown)]
        object Activate(ref Guid iid, uint clsContext, IntPtr activationParams);
        IPropertyStore OpenPropertyStore(uint access);
        [return: MarshalAs(UnmanagedType.LPWStr)] string GetId();
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKey
    {
        public Guid FormatId;
        public uint PropertyId;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct CountedPointer
    {
        public uint Count;
        public IntPtr Pointer;
    }

    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant
    {
        [FieldOffset(0)] public ushort Type;
        [FieldOffset(8)] public IntPtr Value;
        // Retain the native union size on both 32-bit and 64-bit Windows.
        [FieldOffset(8)] public CountedPointer CountedValue;
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),
        InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore
    {
        void GetCount();
        void GetAt();
        void GetValue(ref PropertyKey key, out PropVariant value);
    }

    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"),
        InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IEndpointVolume
    {
        // Unused entries preserve the native vtable order.
        void RegisterControlChangeNotify();
        void UnregisterControlChangeNotify();
        void GetChannelCount();
        void SetMasterVolumeLevel();
        void SetMasterVolumeLevelScalar();
        void GetMasterVolumeLevel();
        void GetMasterVolumeLevelScalar();
        void SetChannelVolumeLevel();
        void SetChannelVolumeLevelScalar();
        void GetChannelVolumeLevel();
        void GetChannelVolumeLevelScalar();
        void SetMute([MarshalAs(UnmanagedType.Bool)] bool muted, ref Guid context);
        [return: MarshalAs(UnmanagedType.Bool)] bool GetMute();
    }

    public sealed class OutputInfo
    {
        public string Name { get; set; }
        public bool Default { get; set; }
        public bool Muted { get; set; }
    }

    public sealed class RenderDevices : IDisposable
    {
        const int Render = 0;
        const int Multimedia = 1;
        const uint Active = 1;
        const int DeviceNotFound = unchecked((int)0x80070490);
        [DllImport("ole32.dll")]
        static extern int PropVariantClear(ref PropVariant value);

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

        IDevice DefaultDevice()
        {
            IDevice device;
            int result = enumerator.GetDefaultAudioEndpoint(Render, Multimedia, out device);
            if (result == DeviceNotFound)
                return null;
            Marshal.ThrowExceptionForHR(result);
            return device;
        }

        public string Snapshot()
        {
            IDevice device = DefaultDevice();
            string defaultOutput = device == null ? "none" : Alias(device);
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

        static string Name(IDevice device)
        {
            var friendlyName = new PropertyKey {
                FormatId = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0"),
                PropertyId = 14
            };
            const ushort UnicodeString = 31;
            IPropertyStore properties = device.OpenPropertyStore(0);
            var value = new PropVariant();
            try
            {
                properties.GetValue(ref friendlyName, out value);
                return value.Type == UnicodeString ? Marshal.PtrToStringUni(value.Value) : null;
            }
            finally
            {
                PropVariantClear(ref value);
                Marshal.ReleaseComObject(properties);
            }
        }

        static IEndpointVolume Volume(IDevice device)
        {
            const uint AllContexts = 23;
            Guid iid = typeof(IEndpointVolume).GUID;
            return (IEndpointVolume)device.Activate(ref iid, AllContexts, IntPtr.Zero);
        }

        public OutputInfo[] List()
        {
            string defaultId = null;
            IDevice defaultDevice = DefaultDevice();
            if (defaultDevice != null)
            {
                try { defaultId = defaultDevice.GetId(); }
                finally { Marshal.ReleaseComObject(defaultDevice); }
            }

            var outputs = new List<OutputInfo>();
            IDeviceCollection devices = enumerator.EnumAudioEndpoints(Render, Active);
            try
            {
                uint count = devices.GetCount();
                for (uint index = 0; index < count; index++)
                {
                    IDevice device = devices.Item(index);
                    try
                    {
                        IEndpointVolume volume = Volume(device);
                        try
                        {
                            outputs.Add(new OutputInfo {
                                Name = Name(device),
                                Default = device.GetId() == defaultId,
                                Muted = volume.GetMute()
                            });
                        }
                        finally { Marshal.ReleaseComObject(volume); }
                    }
                    finally { Marshal.ReleaseComObject(device); }
                }
            }
            finally { Marshal.ReleaseComObject(devices); }

            return outputs.ToArray();
        }

        public void SetMute(string outputName, bool muted)
        {
            IDevice match = null;
            IDeviceCollection devices = enumerator.EnumAudioEndpoints(Render, Active);
            try
            {
                uint count = devices.GetCount();
                for (uint index = 0; index < count; index++)
                {
                    IDevice device = devices.Item(index);
                    try
                    {
                        if (!String.Equals(Name(device), outputName, StringComparison.OrdinalIgnoreCase))
                            continue;
                        if (match != null)
                            throw new InvalidOperationException("More than one active output has this name.");
                        match = device;
                        device = null;
                    }
                    finally
                    {
                        if (device != null)
                            Marshal.ReleaseComObject(device);
                    }
                }

                if (match == null)
                    throw new InvalidOperationException("No active output has this exact name. Use -ListOutputs.");

                IEndpointVolume volume = Volume(match);
                try
                {
                    Guid context = Guid.Empty;
                    if (volume.GetMute() != muted)
                        volume.SetMute(muted, ref context);
                    if (volume.GetMute() != muted)
                        throw new InvalidOperationException("Windows did not apply the requested mute state.");
                }
                finally { Marshal.ReleaseComObject(volume); }
            }
            finally
            {
                if (match != null)
                    Marshal.ReleaseComObject(match);
                Marshal.ReleaseComObject(devices);
            }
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
    if ($ListOutputs) {
        $devices.List()
        return
    }

    if ($PSCmdlet.ParameterSetName -eq 'SetMute') {
        $action = if ($OutputMuted) { 'Mute playback' } else { 'Unmute playback' }
        if ($PSCmdlet.ShouldProcess($OutputName, $action)) {
            $devices.SetMute($OutputName, $OutputMuted)
        }
        return
    }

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

        try {
            $snapshot = $devices.Snapshot()
        }
        catch [System.Management.Automation.MethodInvocationException] {
            $inner = $_.Exception.InnerException
            $transientErrors = @(-2004287484, -2147023728)
            if ($inner -isnot [System.Runtime.InteropServices.COMException] -or
                $inner.ErrorCode -notin $transientErrors) {
                throw
            }
            Write-Warning 'An audio endpoint changed while being read. Retrying.'
            Start-Sleep -Milliseconds $SampleIntervalMilliseconds
            continue
        }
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
