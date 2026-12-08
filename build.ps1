# Rebuilds the zip for offline PCs.
$files = 'Prompter.html', 'Start-Prompter.ps1', 'Set up Word Prompter.cmd', 'Sample Script.docx', 'Sample Newscast.docx' | ForEach-Object { Join-Path $PSScriptRoot $_ }
Compress-Archive -LiteralPath $files -DestinationPath (Join-Path $PSScriptRoot 'WordPrompter.zip') -Force
