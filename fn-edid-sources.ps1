# Windows x64, NVIDIA driver, main display on the RTX 5060 Ti.
# Compare current driver EDID, hardware EDID, I2C and the active Windows monitor(s). Read only.
$ErrorActionPreference = 'Stop'
if ([IntPtr]::Size -ne 8) { throw 'Use 64-bit Windows PowerShell.' }
if (-not ('FnEdidSources' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class FnEdidSources {
    [StructLayout(LayoutKind.Sequential, Pack=8)]
    private struct Info {
        public uint version, mask;
        public byte ddc, dev;
        public IntPtr address;
        public uint addressSize;
        public IntPtr data;
        public uint count, speed, speedKHz;
        public byte port;
        public uint portSet;
    }
    [DllImport("nvapi64.dll", EntryPoint="nvapi_QueryInterface", ExactSpelling=true, CallingConvention=CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern IntPtr Query(uint id);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int Simple();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int Primary(out uint display);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int Output(uint display, out IntPtr gpu, out uint mask);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int Model(IntPtr gpu, IntPtr text);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int Read(IntPtr gpu, ref Info info);
    private static T Api<T>(uint id) where T:class {
        IntPtr p=Query(id);
        if(p==IntPtr.Zero) throw new Exception("NVAPI function unavailable: 0x"+id.ToString("X8"));
        return (T)(object)Marshal.GetDelegateForFunctionPointer(p,typeof(T));
    }
    private static void Check(int rc, string what) {
        if(rc!=0) throw new Exception(what+" NVAPI status="+rc);
    }
    [StructLayout(LayoutKind.Sequential, Pack=8)]
    private struct Edid {
        public uint version;
        public IntPtr bytes;
        public uint size;
        public uint r0,r1,r2,r3,r4,r5,r6,r7;
    }
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int GetEdid(uint display, ref Edid e, ref uint flag);
    private static uint id, mask;
    private static IntPtr gpu;
    private static Simple unload;
    private static bool initialized;
    public static string Start() {
        if (Marshal.SizeOf(typeof(Edid))!=56 || Marshal.SizeOf(typeof(Info))!=64)
            throw new Exception("Unexpected NVAPI structure layout");
        unload=Api<Simple>(0xd22bdd7e);
        Check(Api<Simple>(0x0150e828)(),"Initialize");
        initialized=true;
        Check(Api<Primary>(0x1e9d8a31)(out id),"Primary display");
        Check(Api<Output>(0x112ba1a5)(id,out gpu,out mask),"Display mapping");
        if(gpu==IntPtr.Zero || mask==0 || (mask & (mask-1))!=0) throw new Exception("Invalid output");
        IntPtr buf=Marshal.AllocHGlobal(256);
        try {
            Marshal.Copy(new byte[256],0,buf,256);
            Check(Api<Model>(0xceee8e9f)(gpu,buf),"GPU model");
            string model=Marshal.PtrToStringAnsi(buf);
            if(model.IndexOf("5060 Ti",StringComparison.OrdinalIgnoreCase)<0)
                throw new Exception("Primary display is not on RTX 5060 Ti.");
            return "GPU="+model+" primary="+id+" mask="+mask;
        } finally { Marshal.FreeHGlobal(buf); }
    }
    public static void Stop() {
        if(initialized) {
            initialized=false;
            unload();
        }
    }
    public static uint ReturnedFlag;
    public static byte[] Driver(uint mode) {
        GetEdid get=Api<GetEdid>(0x436ced76);
        uint flag=mode;
        Edid e=new Edid();
        e.version=0x20038;
        int code=get(id,ref e,ref flag);
        if(code==-9) {
            e=new Edid(); e.version=0x10018; flag=mode;
            code=get(id,ref e,ref flag);
        }
        Check(code,"EDID size");
        if(e.size<128 || e.size>1024 || e.size%128!=0)
            throw new Exception("Invalid size "+e.size);
        uint len=e.size;
        IntPtr mem=Marshal.AllocHGlobal((int)len);
        try {
            Marshal.Copy(new byte[len],0,mem,(int)len);
            e.bytes=mem;
            flag=mode;
            Check(get(id,ref e,ref flag),"EDID data");
            if(e.size>len || e.size<128 || e.size%128!=0 || e.bytes!=mem)
                throw new Exception("Inconsistent EDID buffer");
            ReturnedFlag=flag;
            byte[] data=new byte[e.size];
            Marshal.Copy(mem,data,0,data.Length);
            return data;
        } finally { Marshal.FreeHGlobal(mem); }
    }
    public static byte[] Ddc() {
        IntPtr mem=Marshal.AllocHGlobal(256);
        try {
            Read read=Api<Read>(0x2fde12c5);
            byte[] result=new byte[256];
            for(int offset=0;offset<256;offset+=16) {
                if(offset==128 && result[126]!=1) {
                    throw new Exception("Expected 1 EDID extension. Found "+result[126]+". Please export the full EDID separately.");
                }
                Info i=new Info();
                i.version=0x30040; i.mask=mask; i.ddc=1; i.dev=0xA0;
                i.address=mem; i.addressSize=1; i.data=IntPtr.Add(mem,16);
                i.count=16; i.speed=0xffff; i.speedKHz=0;
                Marshal.WriteByte(mem,(byte)offset);
                Marshal.Copy(new byte[16],0,i.data,16);
                Check(read(gpu,ref i),"I2CRead offset="+offset);
                if(i.count!=16) throw new Exception("Short read at "+offset);
                Marshal.Copy(IntPtr.Add(mem,16),result,offset,16);
            }
            return result;
        } finally { Marshal.FreeHGlobal(mem); }
    }
}
'@
}

function Show-Block([string]$Source,[byte[]]$Data) {
    if($Data.Length -lt 128 -or ([BitConverter]::ToString($Data,0,8) -ne '00-FF-FF-FF-FF-FF-FF-00')) {
        throw 'Missing or invalid EDID header'
    }
    $n = [BitConverter]::ToUInt32($Data,12)
    $model = [BitConverter]::ToString($Data,8,4)
    $base = ($Data[0..127] | Measure-Object -Sum).Sum % 256
    $info = "serial=$n id=$model bytes=$($Data.Length) baseSum=$base"
    if($Data.Length -ge 256) {
        $ext = ($Data[128..255] | Measure-Object -Sum).Sum % 256
        $info += " extSum=$ext [158,205,255]=$($Data[158]),$($Data[205]),$($Data[255])"
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $hash=[BitConverter]::ToString($sha.ComputeHash($Data)).Replace('-','').ToLowerInvariant() }
        finally { $sha.Dispose() }
        $who = switch($hash) {
            '0b7db534f40958d98bb4beabc6166c20c9ce4718205678b931aeaac49ed4b56a' { 'FUSER-original' }
            'd776f00d570e7851c4b371be06c7aacd53f0cedd0af00a0f656ec03897927ee3' { 'FUSER-custom' }
            '59718fa4a40906b30d42a3f289af63274b919a05f12d7f731b36e5263b8c3f2f' { 'DIRECT-original' }
            '8c60fa2930c80ff5b8d39bd05291fc46687adaf52b29262cf832fa30f83b8ca3' { 'DIRECT-custom' }
            '1a55707585e724ff637acf103ea58536c27ac898d16df66bb983e0a439d72caf' { 'FIRST-original' }
            'dea4789f8bb073250ca6f5af2bd8864c04511aaeffed916cc0096ce65dc7e660' { 'FIRST-custom' }
            default { 'other-'+$hash.Substring(0,12) }
        }
        $info += " match=$who"
    }
    "$Source $info"
}
function Read-NvidiaEdid([string]$Label,[uint32]$Flag) {
    try {
        $block = [FnEdidSources]::Driver($Flag)
        $flagName = @('DEFAULT','RAW','COOKED','FORCED','INF','HW')[[FnEdidSources]::ReturnedFlag]
        Show-Block "$Label(reply=$flagName)" $block
    } catch { "$Label error=$($_.Exception.GetBaseException().Message)" }
}
function Read-WindowsEdid {
    try {
        $targets = @(Get-CimInstance -Namespace root/wmi -ClassName WmiMonitorDescriptorMethods | Where-Object Active)
        if(!$targets.Count) { 'No active WMI monitors' }
    } catch { "WMI error=$($_.Exception.Message)"; return }
    $i=0
    foreach($t in $targets) {
        $i++
        try {
            $instance=$t.InstanceName -replace '_[0-9]+$',''
            if($instance -notmatch '^DISPLAY\\[^\\]+\\[^\\]+$') { throw 'Unexpected display instance' }
            $key="HKLM:\SYSTEM\CurrentControlSet\Enum\$instance\Device Parameters"
            $reg=(Get-ItemProperty -LiteralPath $key -Name EDID -ErrorAction Stop).EDID
            Show-Block "REGISTRY#$i" $reg
        } catch { "REGISTRY#$i unavailable" }
        try {
            [byte[]]$data=@()
            $count=1
            for($k=0;$k -lt $count;$k++) {
                $r=Invoke-CimMethod -InputObject $t -MethodName WmiGetMonitorRawEEdidV1Block -Arguments @{BlockId=[byte]$k}
                if($r.ReturnValue -ne 0 -or $r.BlockContent.Length -ne 128) {
                    if($k -eq 1) {break}
                    throw 'No base EDID'
                }
                $data += [byte[]]$r.BlockContent
                if($k -eq 0 -and $data[126] -gt 0) { $count=2 }
            }
            Show-Block "WMI#$i" $data
        } catch { "WMI#$i error=$($_.Exception.Message)" }
    }
}
'Read-only comparison. NVIDIA queries use the primary display. Sum 0 = OK.'
$started=$false
try {
    try {
        [FnEdidSources]::Start()
        $started=$true
        Read-NvidiaEdid 'DEFAULT.before' 0
    } catch { "NVAPI error=$($_.Exception.GetBaseException().Message)" }
    Read-WindowsEdid
    if($started) {
        Read-NvidiaEdid 'HW' 5
        try { Show-Block 'I2C' ([FnEdidSources]::Ddc()) }
        catch { "I2C error=$($_.Exception.GetBaseException().Message)" }
        Read-NvidiaEdid 'DEFAULT.after' 0
    }
} finally { [FnEdidSources]::Stop() }
