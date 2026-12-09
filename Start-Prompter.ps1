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

# Turns the sound from the page's microphone into words, on this PC. Nothing is recorded or sent anywhere:
# the words go only to the prompter page. Uses sherpa-onnx with the model in the "speech" folder.
$speechFolder = Join-Path $PSScriptRoot 'speech'
$earCode = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using SherpaOnnx;

public class PrompterEar : IDisposable {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr LoadLibraryExW(string file, IntPtr reserved, int flags);

    static OnlineRecognizer recognizer;
    readonly OnlineStream stream;
    readonly Queue<byte[]> sound = new Queue<byte[]>();
    readonly Queue<string> heard = new Queue<string>();
    readonly Thread worker;
    string problem;
    bool closed;

    // Takes a second or two, so it is done once, when the prompter opens.
    public static void Load(string folder) {
        if (recognizer != null) return;
        // By full path and in this order, so another program's copy of onnxruntime is never used.
        foreach (string name in new[] { "onnxruntime.dll", "sherpa-onnx-c-api.dll" })
            if (LoadLibraryExW(Path.Combine(folder, name), IntPtr.Zero, 8) == IntPtr.Zero)
                throw new Exception("Follow voice could not load " + name + " (error " + Marshal.GetLastWin32Error() + ").");
        foreach (string name in new[] { "encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt" })
            if (!File.Exists(Path.Combine(folder, name))) throw new Exception("Follow voice is missing " + name + ". Set up Word Prompter again.");
        var c = new OnlineRecognizerConfig();
        c.FeatConfig.SampleRate = 16000;
        c.FeatConfig.FeatureDim = 80;
        c.ModelConfig.Transducer.Encoder = Path.Combine(folder, "encoder.int8.onnx");
        c.ModelConfig.Transducer.Decoder = Path.Combine(folder, "decoder.int8.onnx");
        c.ModelConfig.Transducer.Joiner = Path.Combine(folder, "joiner.int8.onnx");
        c.ModelConfig.Tokens = Path.Combine(folder, "tokens.txt");
        c.ModelConfig.NumThreads = 2;
        c.ModelConfig.Provider = "cpu";
        c.DecodingMethod = "greedy_search";
        c.EnableEndpoint = 1;
        c.Rule1MinTrailingSilence = 2.4f;
        c.Rule2MinTrailingSilence = 1.0f;
        c.Rule3MinUtteranceLength = 30;
        recognizer = new OnlineRecognizer(c);
    }

    public PrompterEar() {
        stream = recognizer.CreateStream();
        worker = new Thread(Work);
        worker.IsBackground = true;
        worker.Start();
    }

    public void Hear(byte[] piece) {   // 16 kHz, 16-bit, mono
        if (piece.Length < 2) return;
        lock (sound) { sound.Enqueue(piece); Monitor.Pulse(sound); }
    }

    void Work() {
        try {
            string last = "";
            while (true) {
                byte[] piece;
                lock (sound) {
                    while (sound.Count == 0 && !closed) Monitor.Wait(sound);
                    if (closed) return;
                    piece = sound.Dequeue();
                }
                var samples = new float[piece.Length / 2];
                for (int i = 0; i < samples.Length; i++) samples[i] = BitConverter.ToInt16(piece, i * 2) / 32768f;
                stream.AcceptWaveform(16000, samples);
                while (recognizer.IsReady(stream)) recognizer.Decode(stream);
                string text = recognizer.GetResult(stream).Text.Trim();
                bool ended = recognizer.IsEndpoint(stream);
                if (text != "" && (ended || text != last)) Add((ended ? "F" : "h") + text);
                last = text;
                if (ended) { recognizer.Reset(stream); last = ""; }
            }
        } catch (Exception e) { lock (heard) problem = "Follow voice stopped working. " + e.Message; }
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

    public void Dispose() {
        lock (sound) { closed = true; Monitor.Pulse(sound); }
        worker.Join();
        stream.Dispose();
    }
}
'@

# Without the speech folder, the recognizer built into Windows is used. It understands far less.
$windowsEarCode = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Speech.AudioFormat;
using System.Speech.Recognition;
using System.Threading;

// Sound arrives from the page in small pieces. The recognizer waits here for the next one.
public class SoundPipe : Stream {
    readonly Queue<byte[]> pieces = new Queue<byte[]>();
    int used;
    bool closed;

    public void Add(byte[] piece) {
        if (piece.Length == 0) return;
        lock (pieces) { pieces.Enqueue(piece); Monitor.PulseAll(pieces); }
    }
    public void End() { lock (pieces) { closed = true; Monitor.PulseAll(pieces); } }

    public override int Read(byte[] buffer, int offset, int count) {
        int done = 0;
        lock (pieces) {
            while (done < count) {
                while (pieces.Count == 0 && !closed) Monitor.Wait(pieces);
                if (closed) break;
                byte[] piece = pieces.Peek();
                int n = Math.Min(count - done, piece.Length - used);
                Buffer.BlockCopy(piece, used, buffer, offset + done, n);
                done += n;
                used += n;
                if (used == piece.Length) { pieces.Dequeue(); used = 0; }
            }
        }
        return done;
    }
    public override bool CanRead { get { return true; } }
    public override bool CanSeek { get { return false; } }
    public override bool CanWrite { get { return false; } }
    public override long Length { get { return -1; } }
    public override long Position { get { return 0; } set { } }
    public override long Seek(long offset, SeekOrigin origin) { return 0; }
    public override void SetLength(long value) { }
    public override void Write(byte[] buffer, int offset, int count) { }
    public override void Flush() { }
}

public class PrompterEar : IDisposable {
    readonly SpeechRecognitionEngine engine;
    readonly Queue<string> heard = new Queue<string>();
    string problem;
    readonly SoundPipe sound = new SoundPipe();

    public void Hear(byte[] piece) { sound.Add(piece); }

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
            engine.SetInputToAudioStream(sound, new SpeechAudioFormatInfo(16000, AudioBitsPerSample.Sixteen, AudioChannel.Mono));
            engine.SpeechHypothesized += delegate(object o, SpeechHypothesizedEventArgs e) { Add("h" + e.Result.Text); };
            engine.SpeechRecognized += delegate(object o, SpeechRecognizedEventArgs e) { Add("F" + e.Result.Text); };
            engine.SpeechRecognitionRejected += delegate(object o, SpeechRecognitionRejectedEventArgs e) { Add("F" + e.Result.Text); };
            engine.RecognizeCompleted += delegate(object o, RecognizeCompletedEventArgs e) {
                if (!e.Cancelled) lock (heard) problem = "Windows speech recognition stopped working.";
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

    public void Dispose() { sound.End(); engine.RecognizeAsyncCancel(); engine.Dispose(); }
}
'@
$voice = @{ Ear = $null; Used = [Diagnostics.Stopwatch]::StartNew() }
function Initialize-Voice {
    if (Test-Path -LiteralPath $speechFolder) {
        if (-not ('PrompterEar' -as [type])) {
            $library = Join-Path $speechFolder 'sherpa-onnx.dll'
            Add-Type -LiteralPath $library
            Add-Type -TypeDefinition $earCode -ReferencedAssemblies $library
        }
        [PrompterEar]::Load($speechFolder)
    } elseif (-not ('PrompterEar' -as [type])) {
        Add-Type -AssemblyName System.Speech
        Add-Type -TypeDefinition $windowsEarCode -ReferencedAssemblies System.Speech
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
    $speechTo = Join-Path $InstallFolder 'speech'
    if ((Test-Path -LiteralPath $speechFolder) -and $speechFolder -ne $speechTo) {
        [void](New-Item -ItemType Directory -Force -Path $speechTo)
        Get-ChildItem -LiteralPath $speechFolder -File | Copy-Item -Destination $speechTo -Force
        # Windows refuses to load program files that are marked as coming from another computer.
        Get-ChildItem -LiteralPath $speechTo -File | Unblock-File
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
        $script:speechFolder = Join-Path $InstallFolder 'speech'
        $voiceNote = try {
            Initialize-Voice
            if (Test-Path -LiteralPath $speechFolder) { 'Follow voice is ready.' }
            elseif ([PrompterEar]::FindRecognizer()) { 'Follow voice will use the recognizer built into Windows, which often mishears. The offline bundle has a better one.' }
            else { 'Follow voice is not available, because this PC has no speech recognizer. Everything else works.' }
        } catch { "Follow voice is not available. Everything else works.`n$($_.Exception.GetBaseException().Message)" }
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
        # Stop recognizing if the page has stopped listening, for example after a reload.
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
                    if (-not $voice.Ear) { $problem = 'Listening was stopped.' }
                    elseif ($context.Request.ContentLength64 -gt 4000000) { throw 'Too much sound at once' }
                    else {
                        $sound = New-Object IO.MemoryStream
                        $context.Request.InputStream.CopyTo($sound)
                        $voice.Ear.Hear($sound.ToArray())
                        try { $items = @($voice.Ear.Take()) }
                        catch { $problem = $_.Exception.GetBaseException().Message }
                    }
                    if ($problem) { Send-Reply $context 409 'text/plain; charset=utf-8' ($utf8.GetBytes($problem)) }
                    else { Send-Reply $context 200 'application/json; charset=utf-8' ($utf8.GetBytes((@{ heard = $items } | ConvertTo-Json -Compress))) }
                }
                "${base}document" {
                    Send-Reply $context 200 'application/octet-stream' $latest.Bytes
                    # The script is on screen, so get ready to listen. If this fails, the page is told when it asks to listen.
                    try { Initialize-Voice } catch { }
                }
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
