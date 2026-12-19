# build-s20.ps1 - builds the S20-patched iDroid APK (dev.idroid.panel, version 0.10-s20).
#
# What it does:
#   - Compiles the Java app layer from the patched source in C:\idroid-s20-build\src\app
#     (Gpu.java FORCE_CPU + start() host skip, SetupActivity GPU step without probe,
#     gpu_required.xml strings), exactly the way scripts/build-apk.sh does it:
#     aapt2 -> javac --release 8 -> d8 -> zip -> zipalign -> apksigner.
#   - Reuses every native part and asset verbatim from the official v0.10 APK, extracted to
#     C:\idroid-s20-build\official: libikernel, gpu-host, libreims_vgpu(+compile), fwprep,
#     display relay/panel, Vulkan shim/drivers, Metal bundles, guest daemons, camera ISP.
#     Building those needs NDK/Rust/Xcode - not on this machine, and not needed: the patch
#     touches only the Java layer, and the CPU-forced build never launches the GPU parts.
#   - Signs with a local key (the project's key is private - KNOWN-ISSUES.md "The signing
#     key"): the result installs only OVER AN UNINSTALL of the official app, not as an update.
#
# One-time prerequisites (from downloads\):
#   jdk17.zip        extracted to C:\idroid-s20-build\jdk        (the inner jdk-17* dir renamed)
#   cmdline-tools.zip extracted to C:\idroid-s20-build\sdk\cmdline-tools\latest
#   idroid-v0.10.apk copied to official.zip and extracted to C:\idroid-s20-build\official
# The SDK packages (platforms;android-37.0, build-tools;36.0.0) are installed by this script
# on first run via sdkmanager.

$ErrorActionPreference = 'Stop'
$Root = 'C:\idroid-s20-build'
$Src  = "$Root\src-v11"
$Jdk  = "$Root\jdk"
$Sdk  = "$Root\sdk"
$Off  = "$Root\official-v11"
$O    = "$Root\work-v11"
$VersionName = '0.11.0-s20'
$VersionCode = '900011'

function Step($msg) { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }
function Check($code, $what) { if ($code -ne 0) { throw "$what failed (exit $code)" } }

Step "toolchain"
if (-not (Test-Path "$Jdk\bin\javac.exe")) { throw "JDK not found at $Jdk - extract downloads\jdk17.zip there first" }
$env:JAVA_HOME = $Jdk
$env:PATH = "$Jdk\bin;$env:PATH"
javac -version

Step "SDK packages (first run only)"
if (-not (Test-Path "$Sdk\platforms")) {
    $ct = Get-ChildItem "$Sdk\cmdline-tools" -Directory -ErrorAction SilentlyContinue |
          Where-Object { Test-Path "$($_.FullName)\bin\sdkmanager.bat" } | Select-Object -First 1
    if (-not $ct) { throw "sdkmanager not found under $Sdk\cmdline-tools" }
    $env:PATH = "$($ct.FullName)\bin;$env:PATH"
    Step "accepting licenses"
    # sdkmanager writes its progress to stderr; under Stop a redirected stderr would throw, so
    # relax here and check the exit code by hand afterwards.
    $ErrorActionPreference = 'Continue'
    (("y`n" * 60) | sdkmanager --sdk_root="$Sdk" --licenses)
    Step "installing platforms;android-37.0 + build-tools;36.0.0"
    (("y`n" * 60) | sdkmanager --sdk_root="$Sdk" "platforms;android-37.0" "build-tools;36.0.0")
    $sdkCode = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    Check $sdkCode "sdkmanager install"
}
$BT = (Get-ChildItem "$Sdk\build-tools" -Directory | Sort-Object Name -Descending | Select-Object -First 1).FullName
if (-not $BT) { throw "no build-tools installed under $Sdk" }
$Jar = "$Sdk\platforms\android-37.0\android.jar"
if (-not (Test-Path $Jar)) { $Jar = "$Sdk\platforms\android-37\android.jar" }
if (-not (Test-Path $Jar)) { throw "android.jar (platform 37) not found under $Sdk\platforms" }
Step "using: $BT"
Step "android.jar: $Jar"

Step "official APK parts (reused verbatim)"
if (-not (Test-Path "$Off\lib\arm64-v8a\libikernel.so")) { throw "official APK not extracted to $Off" }
Get-ChildItem "$Off\lib\arm64-v8a" -File | ForEach-Object { "  {0,-32} {1,12:N0}" -f $_.Name, $_.Length }
$offAssets = "$Off\assets"
if (Test-Path $offAssets) {
    $n = (Get-ChildItem $offAssets -Recurse -File | Measure-Object).Count
    "  assets: $n files"
} else { throw "no assets\ in $Off" }

Step "clean work dir"
if (Test-Path $O) { Remove-Item $O -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$O\classes", "$O\hidden-classes", "$O\dex", "$O\gen" | Out-Null

Step "aapt2 compile + link"
& "$BT\aapt2.exe" compile --dir "$Src\app\res" -o "$O\res.zip"; Check $LASTEXITCODE "aapt2 compile"
& "$BT\aapt2.exe" link --debug-mode -o "$O\base.apk" -I $Jar --manifest "$Src\app\AndroidManifest.xml" --java "$O\gen" --version-code $VersionCode --version-name $VersionName "$O\res.zip"
Check $LASTEXITCODE "aapt2 link"

Step "hidden-api stubs"
$hiddenFiles = @(Get-ChildItem "$Src\app\hidden-api" -Recurse -Filter *.java -ErrorAction SilentlyContinue | ForEach-Object FullName)
"  $($hiddenFiles.Count) files"
if ($hiddenFiles.Count) {
    & javac --release 8 -encoding UTF-8 -Xlint:-options -cp $Jar -d "$O\hidden-classes" @hiddenFiles; Check $LASTEXITCODE "javac hidden-api"
}

Step "javac app"
$cp = (@($Jar, "$O\hidden-classes") + @(Get-ChildItem "$Src\app\libs\runtime\*.jar" | ForEach-Object FullName)) -join ';'
$sources = @(Get-ChildItem "$Src\app\src", "$O\gen" -Recurse -Filter *.java | ForEach-Object FullName)
"  $($sources.Count) java files"
& javac --release 8 -encoding UTF-8 -Xlint:-options -cp $cp -d "$O\classes" @sources; Check $LASTEXITCODE "javac app"

Step "d8"
$dexInputs = @(Get-ChildItem "$O\classes" -Recurse -Filter *.class | ForEach-Object FullName) +
             @(Get-ChildItem "$Src\app\libs\runtime\*.jar" | ForEach-Object FullName)
Set-Content "$O\dex-args.txt" $dexInputs -Encoding ASCII
& "$BT\d8.bat" --lib $Jar --min-api 26 --output "$O\dex" "@$O\dex-args.txt"; Check $LASTEXITCODE "d8"
if (-not (Test-Path "$O\dex\classes.dex")) { throw "d8 produced no classes.dex" }

Step "package: dex + official natives + official assets into base.apk"
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::Open("$O\base.apk", [System.IO.Compression.ZipArchiveMode]::Update)
try {
    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, "$O\dex\classes.dex", 'classes.dex') | Out-Null
    Get-ChildItem "$Off\lib\arm64-v8a" -File | ForEach-Object {
        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $_.FullName, "lib/arm64-v8a/$($_.Name)") | Out-Null
    }
    Get-ChildItem $offAssets -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($offAssets.Length + 1) -replace '\\', '/'
        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $_.FullName, "assets/$rel") | Out-Null
    }
} finally { $zip.Dispose() }

Step "zipalign"
& "$BT\zipalign.exe" -f 4 "$O\base.apk" "$O\aligned.apk"; Check $LASTEXITCODE "zipalign"

Step "sign with the local key"
$Ks = "$Root\s20.keystore"
if (-not (Test-Path $Ks)) {
    & "$Jdk\bin\keytool.exe" -genkeypair -keystore $Ks -storepass s20build -keypass s20build -alias s20 -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=iDroid S20 build"
    Check $LASTEXITCODE "keytool"
}
$OutApk = "$Root\idroid-$VersionName.apk"
if (Test-Path $OutApk) { Remove-Item $OutApk -Force }
& "$BT\apksigner.bat" sign --ks $Ks --ks-pass pass:s20build --key-pass pass:s20build --out $OutApk "$O\aligned.apk"
Check $LASTEXITCODE "apksigner sign"
& "$BT\apksigner.bat" verify --print-certs $OutApk

Step "done"
$fi = Get-Item $OutApk
"APK:    $($fi.FullName)"
"Size:   {0:N1} MB" -f ($fi.Length / 1MB)
"SHA256: $((Get-FileHash $OutApk -Algorithm SHA256).Hash)"