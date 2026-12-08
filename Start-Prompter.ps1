# Opens a Word document in the prompter. Normally started by the "Word Prompter" shortcut:
# drop a .docx on the shortcut, or double-click it to choose one.
# Serves the page and that one document to this computer only, and stops after the page is closed.
param(
    [string]$Document,
    [switch]$NoBrowser,
    # Used by "Set up Word Prompter.cmd": copies the prompter to this PC and puts the shortcut on the desktop.
    [switch]$Setup,
    [string]$InstallFolder = (Join-Path $env:LOCALAPPDATA 'WordPrompter'),
    [string]$ShortcutFolder = [Environment]::GetFolderPath('Desktop')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms

function Show-Message([string]$Text) {
    if ($NoBrowser) { Write-Output "MESSAGE: $Text" }
    else { [void][Windows.Forms.MessageBox]::Show($Text, 'Word Prompter') }
}

# Word keeps the document open, so allow for other programs reading, writing or replacing it.
function Read-Shared([string]$Path) {
    $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
        ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $copy = New-Object IO.MemoryStream
        $stream.CopyTo($copy)
        return , $copy.ToArray()
    } finally { $stream.Dispose() }
}

function Send-Reply($Context, [int]$Status, [string]$Type, [byte[]]$Body) {
    $reply = $Context.Response
    $reply.StatusCode = $Status
    $reply.ContentType = $Type
    $reply.Headers.Add('Cache-Control', 'no-store')
    $reply.ContentLength64 = $Body.Length
    $reply.OutputStream.Write($Body, 0, $Body.Length)
    $reply.Close()
}

# Keeps the latest version of the document in memory, so the USB stick can be taken out while reading.
$latest = @{ Info = $null; Bytes = $null }
function Update-Latest {
    if (-not (Test-Path -LiteralPath $Document -PathType Leaf)) { return }
    $item = Get-Item -LiteralPath $Document
    $epoch = New-Object DateTime(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
    $info = @{ name = $item.Name; size = $item.Length
        modified = [long][Math]::Floor(($item.LastWriteTimeUtc - $epoch).TotalMilliseconds) }
    if ($latest.Info -and $latest.Info.size -eq $info.size -and $latest.Info.modified -eq $info.modified) { return }
    $latest.Bytes = Read-Shared $Document
    $latest.Info = $info
}

# Listens to the default microphone with the speech recognizer built into Windows.
# It works offline. Nothing is recorded: the words go only to the prompter page.
$earCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Speech.Recognition;

public class PrompterEar : IDisposable {
    readonly SpeechRecognitionEngine engine;
    readonly Queue<string> heard = new Queue<string>();
    string problem;
    volatile int loudest;

    public int TakeLevel() {   // the loudest sound since the last time, 0 to 100, for the meter
        int level = loudest;
        loudest = engine.AudioLevel;
        return level;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MicInfo {
        public short Maker, Product; public int Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        public int Formats; public short Channels, Reserved;
    }
    [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
    static extern int waveInGetDevCapsW(IntPtr id, out MicInfo info, int size);
    public static string MicName() {   // Windows lists the default microphone first, and cuts names to 31 letters
        MicInfo info;
        return waveInGetDevCapsW(IntPtr.Zero, out info, Marshal.SizeOf(typeof(MicInfo))) == 0 ? info.Name : "";
    }

    public static RecognizerInfo FindRecognizer() {
        RecognizerInfo english = null;
        foreach (RecognizerInfo r in SpeechRecognitionEngine.InstalledRecognizers()) {
            if (r.Culture.Equals(System.Globalization.CultureInfo.CurrentUICulture)) return r;
            if (english == null && r.Culture.TwoLetterISOLanguageName == "en") english = r;
        }
        return english;
    }

    public PrompterEar() {
        RecognizerInfo info = FindRecognizer();
        if (info == null) throw new Exception("Windows speech recognition is not installed on this PC.");
        engine = new SpeechRecognitionEngine(info);
        try {
            engine.LoadGrammar(new DictationGrammar());
            try { engine.SetInputToDefaultAudioDevice(); }
            catch (Exception) { throw new Exception("Windows can't use a microphone. Check that one is connected and allowed in Privacy settings."); }
            engine.SpeechHypothesized += delegate(object o, SpeechHypothesizedEventArgs e) { Add("h" + e.Result.Text); };
            engine.SpeechRecognized += delegate(object o, SpeechRecognizedEventArgs e) { Add("F" + e.Result.Text); };
            engine.SpeechRecognitionRejected += delegate(object o, SpeechRecognitionRejectedEventArgs e) { Add("F" + e.Result.Text); };
            engine.AudioLevelUpdated += delegate(object o, AudioLevelUpdatedEventArgs e) { if (e.AudioLevel > loudest) loudest = e.AudioLevel; };
            engine.RecognizeCompleted += delegate(object o, RecognizeCompletedEventArgs e) {
                if (!e.Cancelled) lock (heard) problem = "The microphone stopped working.";
            };
            engine.RecognizeAsync(RecognizeMode.Multiple);
        } catch { engine.Dispose(); throw; }
    }

    void Add(string item) {
        lock (heard) { heard.Enqueue(item); if (heard.Count > 200) heard.Dequeue(); }
    }

    public string[] Take() {
        lock (heard) {
            if (problem != null) throw new Exception(problem);
            string[] items = heard.ToArray();
            heard.Clear();
            return items;
        }
    }

    public void Dispose() { engine.RecognizeAsyncCancel(); engine.Dispose(); }
}
'@
$voice = @{ Ear = $null; Used = [Diagnostics.Stopwatch]::StartNew() }
function Initialize-Voice {
    if (-not ('PrompterEar' -as [type])) {
        Add-Type -AssemblyName System.Speech
        Add-Type -TypeDefinition $earCode -ReferencedAssemblies System.Speech
    }
}
function Stop-Voice {
    if ($voice.Ear) { $voice.Ear.Dispose(); $voice.Ear = $null }
}

function Install-Prompter {
    [void](New-Item -ItemType Directory -Force -Path $InstallFolder)
    foreach ($name in 'Prompter.html', 'Start-Prompter.ps1') {
        $from = Join-Path $PSScriptRoot $name
        $to = Join-Path $InstallFolder $name
        if ($from -ne $to) { Copy-Item -LiteralPath $from -Destination $to -Force }
    }
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $ShortcutFolder 'Word Prompter.lnk'))
    $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $InstallFolder 'Start-Prompter.ps1')
    $shortcut.WorkingDirectory = $InstallFolder
    $shortcut.WindowStyle = 7
    $shortcut.IconLocation = Join-Path $env:SystemRoot 'System32\imageres.dll,14'
    $shortcut.Description = 'Drop a Word document here to open it in the prompter'
    $shortcut.Save()
}

$settingsFile = Join-Path $InstallFolder 'settings.json'
$listener = $null
try {
    if ($Setup) {
        Install-Prompter
        $canListen = try { Initialize-Voice; $null -ne [PrompterEar]::FindRecognizer() } catch { $false }
        $voiceNote = if ($canListen) { 'Follow voice is available on this PC.' }
            else { 'Follow voice is not available, because Windows speech recognition could not be used on this PC. Everything else works.' }
        Show-Message "Word Prompter is ready. Drop a Word document on the Word Prompter shortcut on the desktop.`n`n$voiceNote"
        return
    }
    if (-not $Document) {
        $dialog = New-Object Windows.Forms.OpenFileDialog
        $dialog.Title = 'Choose a script'
        $dialog.Filter = 'Word documents (*.docx)|*.docx'
        if ($dialog.ShowDialog() -ne 'OK') { return }
        $Document = $dialog.FileName
    }
    if (-not (Test-Path -LiteralPath $Document -PathType Leaf)) { Show-Message "Can't find $Document"; return }
    $Document = (Get-Item -LiteralPath $Document).FullName
    if ([IO.Path]::GetExtension($Document) -ne '.docx') {
        Show-Message 'The prompter opens .docx files. In Word, use Save As and choose Word Document (.docx).'
        return
    }
    Update-Latest

    # The same port each time keeps the saved speed and text size. Others are for a second prompter.
    foreach ($port in 47613..47622) {
        $try = New-Object Net.HttpListener
        $try.Prefixes.Add("http://localhost:$port/")
        try { $try.Start(); $listener = $try; break } catch { $try.Close() }
    }
    if (-not $listener) { Show-Message 'Too many prompters are open. Close one and try again.'; return }

    # The random part of the address stops other pages from guessing it.
    $base = '/' + [Guid]::NewGuid().ToString('N') + '/'
    $url = "http://localhost:$port${base}prompter"
    if ($NoBrowser) { Write-Output $url }
    else { try { Start-Process msedge.exe "--no-first-run --new-window $url" } catch { Start-Process $url } }

    $utf8 = New-Object Text.UTF8Encoding($false)
    $idle = 0
    $pending = $listener.GetContextAsync()
    # An open page asks every second, or about once a minute when hidden. Stop after 10 quiet minutes.
    while ($idle -lt 120) {
        $asked = $pending.Wait(5000)
        # Turn the microphone off if the page has stopped listening, for example after a reload.
        if ($voice.Ear -and $voice.Used.Elapsed.TotalSeconds -gt 5) { Stop-Voice }
        if (-not $asked) { $idle++; continue }
        $idle = 0
        $context = $pending.Result
        $pending = $listener.GetContextAsync()
        try {
            switch -CaseSensitive ($context.Request.Url.AbsolutePath) {
                "${base}prompter" {
                    Send-Reply $context 200 'text/html; charset=utf-8' (Read-Shared (Join-Path $PSScriptRoot 'Prompter.html'))
                }
                "${base}info" {
                    Update-Latest
                    Send-Reply $context 200 'application/json; charset=utf-8' ($utf8.GetBytes(($latest.Info | ConvertTo-Json -Compress)))
                }
                "${base}settings" {
                    # Speed, text size and presenters' read rates, kept for the next script.
                    if ($context.Request.HttpMethod -eq 'POST') {
                        if ($context.Request.ContentLength64 -gt 100000) { throw 'Settings are too large' }
                        $reader = New-Object IO.StreamReader($context.Request.InputStream, $utf8)
                        $text = $reader.ReadToEnd()
                        [void]($text | ConvertFrom-Json)
                        [void](New-Item -ItemType Directory -Force -Path $InstallFolder)
                        [IO.File]::WriteAllText($settingsFile, $text, $utf8)
                        Send-Reply $context 200 'text/plain' ($utf8.GetBytes('Saved'))
                    } elseif (Test-Path -LiteralPath $settingsFile) {
                        Send-Reply $context 200 'application/json; charset=utf-8' (Read-Shared $settingsFile)
                    } else { Send-Reply $context 200 'application/json; charset=utf-8' ($utf8.GetBytes('{}')) }
                }
                "${base}listen" {
                    $reader = New-Object IO.StreamReader($context.Request.InputStream, $utf8)
                    $start = $context.Request.HttpMethod -eq 'POST' -and $reader.ReadToEnd() -eq 'start'
                    Stop-Voice
                    $problem = $null
                    if ($start) {
                        try { Initialize-Voice; $voice.Ear = New-Object PrompterEar; $voice.Used.Restart() }
                        catch { $problem = $_.Exception.GetBaseException().Message }
                    }
                    if ($problem) { Send-Reply $context 409 'text/plain; charset=utf-8' ($utf8.GetBytes($problem)) }
                    else { Send-Reply $context 200 'text/plain' ($utf8.GetBytes('OK')) }
                }
                "${base}heard" {
                    $voice.Used.Restart()
                    $problem = $null
                    $items = @()
                    if (-not $voice.Ear) { $problem = 'The microphone was turned off.' }
                    else { try { $items = @($voice.Ear.Take()) } catch { $problem = $_.Exception.GetBaseException().Message } }
                    if ($problem) { Send-Reply $context 409 'text/plain; charset=utf-8' ($utf8.GetBytes($problem)) }
                    else { Send-Reply $context 200 'application/json; charset=utf-8' ($utf8.GetBytes((@{ heard = $items; level = $voice.Ear.TakeLevel(); mic = [PrompterEar]::MicName() } | ConvertTo-Json -Compress))) }
                }
                "${base}document" { Send-Reply $context 200 'application/octet-stream' $latest.Bytes }
                default { Send-Reply $context 404 'text/plain' ($utf8.GetBytes('Not found')) }
            }
        } catch {
            # Usually the document is being saved at this moment. The page asks again in a second.
            try { Send-Reply $context 503 'text/plain' ($utf8.GetBytes('Not available')) } catch { $context.Response.Abort() }
        }
    }
} catch {
    Show-Message "Something went wrong. $($_.Exception.Message)"
} finally {
    Stop-Voice
    if ($listener) { $listener.Close() }
}
