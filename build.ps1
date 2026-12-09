# Rebuilds the zip on the website, and the offline bundle that also has the speech engine and model.
$ErrorActionPreference = 'Stop'
$files = 'Prompter.html', 'Start-Prompter.ps1', 'Set up Word Prompter.cmd', 'Sample Script.docx', 'Sample Newscast.docx' | ForEach-Object { Join-Path $PSScriptRoot $_ }
Compress-Archive -LiteralPath $files -DestinationPath (Join-Path $PSScriptRoot 'WordPrompter.zip') -Force
$speech = Join-Path $PSScriptRoot 'speech'
if (Test-Path -LiteralPath $speech) {
    # A prompter that is open keeps some of these files locked, so zip a copy.
    $copy = Join-Path ([IO.Path]::GetTempPath()) ('WordPrompter-' + [Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $copy)
    try {
        Copy-Item -LiteralPath $speech -Destination (Join-Path $copy 'speech') -Recurse -Container -Force
        Compress-Archive -LiteralPath ($files + (Join-Path $copy 'speech')) -DestinationPath (Join-Path $PSScriptRoot 'WordPrompter-offline.zip') -Force
    } finally { if (Test-Path -LiteralPath $copy) { Remove-Item -LiteralPath $copy -Recurse -Force } }
}
