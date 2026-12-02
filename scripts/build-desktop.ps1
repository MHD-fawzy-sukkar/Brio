$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root
$packageOutput = & pnpm lan:package
if ($LASTEXITCODE -ne 0) { throw 'LAN packaging failed' }
$package = [string]($packageOutput | Select-Object -Last 1)
$package = [IO.Path]::GetFullPath($package.Trim())
if (-not $package.StartsWith((Join-Path $root 'releases') + [IO.Path]::DirectorySeparatorChar)) { throw 'Invalid package path' }
$compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { throw '.NET Framework C# compiler required' }
Add-Type -AssemblyName System.Drawing
$iconPath = Join-Path $package 'Brio.ico'
$iconSource = [Drawing.Image]::FromFile((Join-Path $root 'apps/web/public/favicon.png'))
try {
    # Write 32-bit bitmap frames for Windows Explorer and WinForms.
    $iconFrames = foreach ($size in 16, 24, 32, 48, 64, 128, 256) {
        $frame = [Drawing.Bitmap]::new($size, $size, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $frameStream = [IO.MemoryStream]::new()
        $frameWriter = [IO.BinaryWriter]::new($frameStream)
        try {
            $graphics = [Drawing.Graphics]::FromImage($frame)
            try {
                $graphics.CompositingMode = [Drawing.Drawing2D.CompositingMode]::SourceCopy
                $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $graphics.DrawImage($iconSource, 0, 0, $size, $size)
            } finally { $graphics.Dispose() }
            $bounds = [Drawing.Rectangle]::new(0, 0, $size, $size)
            $bitmapData = $frame.LockBits($bounds, [Drawing.Imaging.ImageLockMode]::ReadOnly, $frame.PixelFormat)
            try {
                $rowBytes = $size * 4
                $maskStride = [int]([Math]::Ceiling($size / 32) * 4)
                $row = [byte[]]::new($rowBytes)
                $mask = [byte[]]::new($maskStride * $size)
                $frameWriter.Write([int32]40) # BITMAPINFOHEADER size
                $frameWriter.Write([int32]$size)
                $frameWriter.Write([int32]($size * 2)) # Includes the color bitmap and its AND mask.
                $frameWriter.Write([uint16]1)
                $frameWriter.Write([uint16]32)
                $frameWriter.Write([int32]0) # BI_RGB
                $frameWriter.Write([int32](($rowBytes + $maskStride) * $size))
                for ($field = 0; $field -lt 4; $field++) { $frameWriter.Write([int32]0) }
                for ($y = 0; $y -lt $size; $y++) {
                    $sourceRow = [IntPtr]::Add($bitmapData.Scan0, ($size - 1 - $y) * $bitmapData.Stride)
                    [Runtime.InteropServices.Marshal]::Copy($sourceRow, $row, 0, $rowBytes)
                    $frameWriter.Write($row)
                    for ($x = 0; $x -lt $size; $x++) {
                        if ($row[$x * 4 + 3] -eq 0) {
                            $maskIndex = $y * $maskStride + ($x -shr 3)
                            $mask[$maskIndex] = $mask[$maskIndex] -bor (128 -shr ($x % 8))
                        }
                    }
                }
                $frameWriter.Write($mask)
            } finally { $frame.UnlockBits($bitmapData) }
            [pscustomobject]@{ Size = $size; Bytes = $frameStream.ToArray() }
        } finally { $frameWriter.Dispose(); $frame.Dispose() }
    }
} finally { $iconSource.Dispose() }
$iconWriter = [IO.BinaryWriter]::new([IO.File]::Create($iconPath))
try {
    $iconWriter.Write([uint16]0)
    $iconWriter.Write([uint16]1)
    $iconWriter.Write([uint16]$iconFrames.Count)
    $frameOffset = 6 + 16 * $iconFrames.Count
    foreach ($frame in $iconFrames) {
        $dimension = [byte]($frame.Size % 256)
        $iconWriter.Write($dimension)
        $iconWriter.Write($dimension)
        $iconWriter.Write([uint16]0)
        $iconWriter.Write([uint16]1)
        $iconWriter.Write([uint16]32)
        $iconWriter.Write([uint32]$frame.Bytes.Length)
        $iconWriter.Write([uint32]$frameOffset)
        $frameOffset += $frame.Bytes.Length
    }
    foreach ($frame in $iconFrames) { $iconWriter.Write($frame.Bytes) }
} finally { $iconWriter.Dispose() }
$logoPath = Join-Path $root 'apps/web/public/bolt-original.png'
$appearanceSource = Join-Path $root 'apps/desktop/BrioAppearance.cs'
$launcherSources = Get-ChildItem -LiteralPath (Join-Path $root 'apps/desktop') -Filter 'BrioLauncher*.cs' | ForEach-Object { $_.FullName }
& $compiler /nologo /target:winexe /platform:x64 /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/win32icon:$iconPath" "/resource:$iconPath,Brio.Icon" "/resource:$logoPath,Brio.Logo" "/out:$package/Brio.exe" $launcherSources $appearanceSource
if ($LASTEXITCODE -ne 0) { throw 'Launcher compilation failed' }
& $compiler /nologo /target:winexe /platform:x64 /reference:System.Windows.Forms.dll "/win32icon:$iconPath" "/out:$package/Uninstall.exe" (Join-Path $root 'apps\desktop\BrioUninstall.cs')
if ($LASTEXITCODE -ne 0) { throw 'Uninstaller compilation failed' }
Remove-Item -LiteralPath (Join-Path $package 'Start-Brio.cmd')
Set-Content -LiteralPath (Join-Path $package 'README.txt') -Encoding utf8 -Value 'Brio LAN for Windows 10/11 x64. Open Brio.exe. Use Start, Open dashboard and Stop. Quizzes and results are in %LOCALAPPDATA%/Brio/data. Phones join the same trusted Wi-Fi by QR. This pilot application is unsigned; never bypass a security warning. Third-party licenses are included.'
$id = Split-Path -Leaf $package
$payload = Join-Path $root "releases/$id-payload.zip"
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($package, $payload, [IO.Compression.CompressionLevel]::Optimal, $false)
$installer = Join-Path $root "releases/$id-Setup.exe"
$setupSources = Get-ChildItem -LiteralPath (Join-Path $root 'apps/desktop') -Filter 'BrioSetup*.cs' | ForEach-Object { $_.FullName }
& $compiler /nologo /target:winexe /platform:x64 /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll "/win32icon:$iconPath" "/resource:$iconPath,Brio.Icon" "/resource:$logoPath,Brio.Logo" "/resource:$payload,Brio.Payload" "/out:$installer" $setupSources $appearanceSource
if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed' }
node scripts/stage-desktop-download.mjs $installer
if ($LASTEXITCODE -ne 0) { throw 'Download staging failed' }
Write-Output "Installer: $installer"

