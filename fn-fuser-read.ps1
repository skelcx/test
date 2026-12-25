# Windows x64, NVIDIA driver, main display on the RTX 5060 Ti.
# Request the base block and one extension, if present, via NvAPI_I2CRead. No monitor settings changed.
$ErrorActionPreference = 'Stop'
if ([IntPtr]::Size -ne 8) { throw 'Use 64-bit Windows PowerShell.' }
if (-not ('FnFuserDdc256' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class FnFuserDdc256 {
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
    public static byte[] Run() {
        if(Marshal.SizeOf(typeof(Info))!=64 || Marshal.OffsetOf(typeof(Info),"data").ToInt32()!=32)
            throw new Exception("Unexpected NV_I2C_INFO_V3 layout");
        Simple unload=Api<Simple>(0xd22bdd7e);
        Check(Api<Simple>(0x0150e828)(),"Initialize");
        IntPtr mem=IntPtr.Zero;
        try {
            uint display, mask;
            IntPtr gpu;
            Check(Api<Primary>(0x1e9d8a31)(out display),"Primary display");
            Check(Api<Output>(0x112ba1a5)(display,out gpu,out mask),"Display mapping");
            if(gpu==IntPtr.Zero || mask==0 || (mask & (mask-1))!=0) throw new Exception("Invalid output");
            mem=Marshal.AllocHGlobal(256);
            Marshal.Copy(new byte[256],0,mem,256);
            Check(Api<Model>(0xceee8e9f)(gpu,mem),"GPU model");
            string model=Marshal.PtrToStringAnsi(mem);
            Console.WriteLine("GPU={0} primary=0x{1:X} mask=0x{2:X}",model,display,mask);
            if(model.IndexOf("5060 Ti",StringComparison.OrdinalIgnoreCase)<0)
                throw new Exception("The primary display is not on the RTX 5060 Ti.");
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
        } finally {
            if(mem!=IntPtr.Zero) Marshal.FreeHGlobal(mem);
            unload();
        }
    }
}
'@
}
[byte[]]$b = [FnFuserDdc256]::Run()
$head = [BitConverter]::ToString($b,0,8)
$sum = ($b[0..127] | Measure-Object -Sum).Sum % 256
if ($head -ne '00-FF-FF-FF-FF-FF-FF-00' -or $sum -ne 0) {
    throw "Invalid base block. Header=$head checksum remainder=$sum"
}
$monitor = ''
foreach ($pos in 54,72,90,108) {
    if ($b[$pos] -eq 0 -and $b[($pos+1)] -eq 0 -and $b[($pos+3)] -eq 252) {
        $monitor = [Text.Encoding]::ASCII.GetString($b,$pos+5,13).Trim()
    }
}
if ((($b[128..255] | Measure-Object -Sum).Sum % 256) -ne 0) {throw 'Bad extension checksum.'}
$hasher=[System.Security.Cryptography.SHA256]::Create()
try { $hash=[BitConverter]::ToString($hasher.ComputeHash($b)).Replace('-','').ToLowerInvariant() }
finally { $hasher.Dispose() }
$profile=switch ($hash) {
    '59718fa4a40906b30d42a3f289af63274b919a05f12d7f731b36e5263b8c3f2f' { 'archive' }
    '1a55707585e724ff637acf103ea58536c27ac898d16df66bb983e0a439d72caf' { 'first' }
    '8c60fa2930c80ff5b8d39bd05291fc46687adaf52b29262cf832fa30f83b8ca3' { 'archive-test-serial' }
    'dea4789f8bb073250ca6f5af2bd8864c04511aaeffed916cc0096ce65dc7e660' { 'first-test-serial' }
    default { 'different' }
}
'NVAPI base=OK ext=OK bytes=256 monitor={0} serial={1}' -f $monitor,[BitConverter]::ToUInt32($b,12)
'profile={0} byte[205]={1} byte[255]={2} SHA256={3}' -f $profile,$b[205],$b[255],$hash
$path = Join-Path (Get-Location).Path ('fn-edid-{0}.bin' -f $hash.Substring(0,12))
if (-not (Test-Path -LiteralPath $path)) {
    $out = [IO.File]::Open($path,[IO.FileMode]::CreateNew)
    try { $out.Write($b,0,256) } finally { $out.Dispose() }
    "Saved $path"
} else { "Already exists, no overwrite: $path" }
