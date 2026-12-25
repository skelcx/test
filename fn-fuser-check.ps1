param([string]$File)
if ($File) {
    [byte[]]$b = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $File -ErrorAction Stop).Path)
} else {
# Windows x64, NVIDIA driver, main display on the RTX 5060 Ti.
# Request the base block and one extension, if present, via NvAPI_I2CRead. No monitor settings changed.
$ErrorActionPreference = 'Stop'
if ([IntPtr]::Size -ne 8) { throw 'Use 64-bit Windows PowerShell.' }
if (-not ('FnFuserCompare' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class FnFuserCompare {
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
                if(offset==128 && result[126]==0) {
                    Array.Resize(ref result,128); break;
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
[byte[]]$b = [FnFuserCompare]::Run()
 }
$ErrorActionPreference = 'Stop'
if ($b.Length -ne 128 -and $b.Length -ne 256) { throw 'Expected a raw 128 or 256 byte file' }
if (-not $File) {
    $path = Join-Path (Get-Location).Path ('fn-fuser-raw-{0}.bin' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    $out = [IO.File]::Open($path,[IO.FileMode]::CreateNew)
    try { $out.Write($b,0,$b.Length) } finally { $out.Dispose() }
    "Saved raw bytes: $path"
}
$ref = [Convert]::FromBase64String('AP///////wAcVAEkZA4AACMfAQOANh54Kg+VrlJDsCYPUFS/7wDRwIGAMWgxfEVoRXxhaGF8AjqAGHE4LUBYLEUAIC8hAAAeDN+AoHA4QEAwQDUAIC8hAAAeAAAA/ABBT1JVUyBGSTI1RgogAAAA/QAw8B7/PAAKICAgICAgAUUCA0PxTRAfBRQEEwMSAhEBP0wjCQcHgwEAAGcDDAAQADhEZ9hdxAF4gABtGgAAAgEw8OYAAAAAAOMFwwHmBgcBYVYdN3+AiHA4FEAYIDUAIC8hAAAehm+AoHA4QEAwIDUAIC8hAAAe/luAoHA4NUAwIDUAIC8hAAAeAAAAAAAAnA==')
$base = ($b[0..127] | Measure-Object -Sum).Sum % 256
$hasHeader = ([BitConverter]::ToString($b,0,8) -eq '00-FF-FF-FF-FF-FF-FF-00')
'bytes={0} serial={1} base_remainder={2} extensions={3} header={4}' -f $b.Length,[BitConverter]::ToUInt32($b,12),$base,$b[126],$hasHeader
if ($b.Length -eq 256) {
    $ext = ($b[128..255] | Measure-Object -Sum).Sum % 256
    $expected = (256 - (($b[128..254] | Measure-Object -Sum).Sum % 256)) % 256
    'byte[205]={0} byte[255]={1} expected[255]={2} extension_remainder={3}' -f $b[205],$b[255],$expected,$ext
}
'Decimal differences vs archive (zero-based):'
$diff=0
for ($n=0; $n -lt $b.Length; $n++) {
    if ($b[$n] -ne $ref[$n]) {
        'byte[{0}] {1} -> {2}' -f $n,$ref[$n],$b[$n]
        $diff++
    }
}
"differences=$diff"
if ($b.Length -ne 256 -or $b[126] -ne 1 -or $base -ne 0 -or $ext -ne 0 -or -not $hasHeader) {
    Write-Warning 'Unexpected block count, header or checksum. Raw data is for diagnosis only. Do not install.'
}
