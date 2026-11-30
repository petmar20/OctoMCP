<#
.SYNOPSIS
    Draws the OctoMCP octopus and saves it as octomcp.ico (16, 24, 32, 48 and 256 pixels).
#>
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function New-OctopusBitmap {
    $size = 256
    $bitmap = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)

    $body = [System.Drawing.Color]::FromArgb(255, 139, 92, 246)
    $arm = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 124, 58, 237)), 26
    $arm.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $arm.EndCap = [System.Drawing.Drawing2D.LineCap]::Round

    # Six arms curling out from under the head.
    $arms = @(
        @(70, 140, 30, 170, 20, 210, 40, 236),
        @(96, 160, 80, 190, 70, 220, 92, 240),
        @(120, 166, 116, 196, 112, 224, 124, 244),
        @(136, 166, 140, 196, 144, 224, 132, 244),
        @(160, 160, 176, 190, 186, 220, 164, 240),
        @(186, 140, 226, 170, 236, 210, 216, 236)
    )
    foreach ($a in $arms) {
        $g.DrawBezier($arm, $a[0], $a[1], $a[2], $a[3], $a[4], $a[5], $a[6], $a[7])
    }

    $g.FillEllipse((New-Object System.Drawing.SolidBrush $body), 38, 14, 180, 164)
    $g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 167, 139, 250))), 70, 34, 44, 26)

    $white = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
    $pupil = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 30, 27, 75))
    $g.FillEllipse($white, 78, 84, 40, 40)
    $g.FillEllipse($white, 138, 84, 40, 40)
    $g.FillEllipse($pupil, 90, 96, 20, 20)
    $g.FillEllipse($pupil, 150, 96, 20, 20)

    $g.Dispose()
    return $bitmap
}

function Resize-Bitmap($Source, [int] $Size) {
    $bitmap = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.DrawImage($Source, 0, 0, $Size, $Size)
    $g.Dispose()
    return $bitmap
}

# Small sizes as 32-bit DIBs, which every Windows API reads; 256 as PNG, which Vista and later expect.
function Get-IconImageBytes($Bitmap) {
    $size = $Bitmap.Width
    $stream = New-Object System.IO.MemoryStream
    if ($size -eq 256) {
        $Bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
        # The leading comma stops PowerShell unrolling the byte array into separate objects.
        return , $stream.ToArray()
    }

    $writer = New-Object System.IO.BinaryWriter $stream
    $writer.Write([uint32] 40)
    $writer.Write([int32] $size)
    $writer.Write([int32] ($size * 2))  # Image plus mask.
    $writer.Write([uint16] 1)
    $writer.Write([uint16] 32)
    $writer.Write([uint32] 0)
    $writer.Write([uint32] 0)
    $writer.Write([int32] 0)
    $writer.Write([int32] 0)
    $writer.Write([uint32] 0)
    $writer.Write([uint32] 0)
    for ($y = $size - 1; $y -ge 0; $y--) {
        for ($x = 0; $x -lt $size; $x++) {
            $c = $Bitmap.GetPixel($x, $y)
            $writer.Write([byte[]] @($c.B, $c.G, $c.R, $c.A))
        }
    }
    # The AND mask is unused with an alpha channel, but must be present: 1 bit per pixel, rows padded to 4 bytes.
    $maskRow = [int] ([Math]::Ceiling($size / 32) * 4)
    $writer.Write((New-Object byte[] ($maskRow * $size)))
    $writer.Flush()
    return , $stream.ToArray()
}

$master = New-OctopusBitmap
$images = foreach ($size in 16, 24, 32, 48, 256) {
    $bitmap = if ($size -eq 256) { $master } else { Resize-Bitmap $master $size }
    [pscustomobject]@{ Size = $size; Bytes = (Get-IconImageBytes $bitmap) }
}

$out = New-Object System.IO.MemoryStream
$writer = New-Object System.IO.BinaryWriter $out
$writer.Write([uint16] 0)
$writer.Write([uint16] 1)
$writer.Write([uint16] $images.Count)
$offset = 6 + 16 * $images.Count
foreach ($image in $images) {
    $dimension = if ($image.Size -eq 256) { 0 } else { $image.Size }
    $writer.Write([byte] $dimension)
    $writer.Write([byte] $dimension)
    $writer.Write([byte] 0)
    $writer.Write([byte] 0)
    $writer.Write([uint16] 1)
    $writer.Write([uint16] 32)
    $writer.Write([uint32] $image.Bytes.Length)
    $writer.Write([uint32] $offset)
    $offset += $image.Bytes.Length
}
foreach ($image in $images) {
    $writer.Write([byte[]] $image.Bytes)
}
$writer.Flush()

$icoPath = Join-Path $PSScriptRoot 'octomcp.ico'
[System.IO.File]::WriteAllBytes($icoPath, $out.ToArray())
Write-Host "Saved $icoPath"
