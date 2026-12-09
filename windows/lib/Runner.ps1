#Requires -Version 5.1
<#
.SYNOPSIS
  Process runner helpers for the M2TW Windows build manager.

.DESCRIPTION
  Small, PowerShell 5.1-compatible layer that starts a child process, streams
  its stdout/stderr into log files (so the WinForms timer can read them
  incrementally by offset without blocking the UI), returns a reliable exit
  code, cancels the process tree, and runs short one-shot commands with a
  timeout (git queries, robocopy, 7-Zip).

  IMPORTANT (v0.0006 fix): `Start-Process -PassThru` without `-Wait` returns a
  Process object whose `.ExitCode` stays empty on Windows PowerShell 5.1, even
  after WaitForExit()/Refresh(). That made failed child processes (build
  engine!) look like they exited 0. Children are therefore started with
  System.Diagnostics.Process + ProcessStartInfo directly (UseShellExecute=false,
  redirected output), and two small .NET reader threads copy stdout/stderr into
  the log files. The direct .NET Process object exposes the real ExitCode on
  Windows PowerShell 5.1 and on PowerShell 7 (Linux/macOS), as exercised by
  windows/tests/validate.ps1.

  The engine (powershell.exe running pipeline\guest\provision-and-build.ps1) and
  the assistant commands are always started through this module, never through a
  shell, so quoting stays predictable.

.NOTES
  Part of the M2TW build tool (Windows-only, no VM/SSH). PowerShell 5.1+.
  No third-party dependencies: the helper class is compiled at module load with
  Add-Type (CodeDom on Windows PowerShell 5.1, Roslyn on PowerShell 7).
#>

# ---------------------------------------------------------------------------
# Managed process host (C#): correct ExitCode on Windows PowerShell 5.1 while
# still streaming stdout/stderr to the log files incrementally.
# ---------------------------------------------------------------------------
if (-not ('M2TW.ManagedProcessHost' -as [type])) {
    $managedProcessTypeDefinition = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;

namespace M2TW
{
    /// <summary>
    /// Starts a child process with redirected stdout/stderr, copies both streams
    /// to log files on background threads, and reports the real ExitCode (which
    /// Start-Process -PassThru without -Wait cannot do on Windows PowerShell 5.1).
    /// </summary>
    public sealed class ManagedProcessHost
    {
        private const int ExitObservationMilliseconds = 5000;
        private const int PumpJoinMilliseconds = 15000;

        private Process process;
        private Thread stdoutThread;
        private Thread stderrThread;
        private volatile bool stdoutDone;
        private volatile bool stderrDone;
        private volatile bool forcedComplete;
        private DateTime exitObservedUtc = DateTime.MinValue;
        private readonly object joinGate = new object();

        private ManagedProcessHost()
        {
        }

        public int Id
        {
            get { return this.process.Id; }
        }

        public bool HasExited
        {
            get
            {
                try { return this.process.HasExited; }
                catch { return false; }
            }
        }

        /// <summary>
        /// True once the process has exited AND both output-pump threads have
        /// flushed the remaining output (or a short grace period has passed with
        /// a lingering inherited stream handle, so the manager never hangs).
        /// </summary>
        public bool IsFinished
        {
            get
            {
                if (!this.HasExited)
                {
                    this.exitObservedUtc = DateTime.MinValue;
                    return false;
                }
                if (this.exitObservedUtc == DateTime.MinValue)
                {
                    this.exitObservedUtc = DateTime.UtcNow;
                }
                if (this.stdoutDone && this.stderrDone)
                {
                    return true;
                }
                if (this.forcedComplete)
                {
                    return true;
                }
                if ((DateTime.UtcNow - this.exitObservedUtc).TotalMilliseconds >= ExitObservationMilliseconds)
                {
                    // A grandchild may still hold an inherited pipe handle; do not
                    // block the UI forever waiting for an EOF that may not come.
                    this.forcedComplete = true;
                    return true;
                }
                return false;
            }
        }

        public int ExitCode
        {
            get
            {
                this.JoinPumps(PumpJoinMilliseconds);
                if (!this.HasExited)
                {
                    throw new InvalidOperationException("The child process has not exited yet.");
                }
                return this.process.ExitCode;
            }
        }

        public static ManagedProcessHost Start(string fileName, string arguments, string workingDirectory,
            string stdoutPath, string stderrPath)
        {
            if (String.IsNullOrEmpty(fileName))
            {
                throw new ArgumentException("fileName must not be empty", "fileName");
            }
            ManagedProcessHost host = new ManagedProcessHost();
            ProcessStartInfo startInfo = new ProcessStartInfo();
            startInfo.FileName = fileName;
            startInfo.Arguments = arguments == null ? String.Empty : arguments;
            startInfo.UseShellExecute = false;
            startInfo.CreateNoWindow = true;
            startInfo.RedirectStandardOutput = true;
            startInfo.RedirectStandardError = true;
            if (!String.IsNullOrEmpty(workingDirectory))
            {
                startInfo.WorkingDirectory = workingDirectory;
            }
            Process child = new Process();
            child.StartInfo = startInfo;
            host.process = child;
            child.Start();
            host.stdoutThread = new Thread(delegate() { host.Pump(child.StandardOutput, stdoutPath, true); });
            host.stdoutThread.IsBackground = true;
            host.stdoutThread.Name = "m2tw-stdout";
            host.stderrThread = new Thread(delegate() { host.Pump(child.StandardError, stderrPath, false); });
            host.stderrThread.IsBackground = true;
            host.stderrThread.Name = "m2tw-stderr";
            host.stdoutThread.Start();
            host.stderrThread.Start();
            return host;
        }

        private void Pump(StreamReader reader, string path, bool isStdout)
        {
            StreamWriter writer = null;
            try
            {
                writer = new StreamWriter(
                    new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.ReadWrite),
                    new UTF8Encoding(false));
                writer.AutoFlush = true;
                string line;
                while ((line = reader.ReadLine()) != null)
                {
                    writer.Write(line);
                    writer.Write("\r\n");
                }
            }
            catch
            {
                // Reading/writing a log file must never crash the manager.
            }
            finally
            {
                try
                {
                    if (writer != null)
                    {
                        writer.Flush();
                        writer.Dispose();
                    }
                }
                catch
                {
                }
                try { reader.Dispose(); } catch { }
                if (isStdout)
                {
                    this.stdoutDone = true;
                }
                else
                {
                    this.stderrDone = true;
                }
            }
        }

        public bool WaitForExit()
        {
            try { this.process.WaitForExit(); } catch { }
            return this.WaitForFinished(PumpJoinMilliseconds * 2);
        }

        public bool WaitForExit(int milliseconds)
        {
            if (milliseconds < 0)
            {
                return this.WaitForExit();
            }
            bool exited = false;
            try { exited = this.process.WaitForExit(milliseconds); } catch { exited = this.HasExited; }
            if (!exited)
            {
                return this.IsFinished;
            }
            return this.WaitForFinished(PumpJoinMilliseconds);
        }

        private bool WaitForFinished(int timeoutMilliseconds)
        {
            DateTime deadline = DateTime.UtcNow.AddMilliseconds(Math.Max(1, timeoutMilliseconds));
            while (!this.IsFinished && DateTime.UtcNow < deadline)
            {
                Thread.Sleep(20);
            }
            return this.IsFinished;
        }

        private void JoinPumps(int timeoutMilliseconds)
        {
            lock (this.joinGate)
            {
                try
                {
                    if (this.stdoutThread != null) { this.stdoutThread.Join(timeoutMilliseconds); }
                    if (this.stderrThread != null) { this.stderrThread.Join(timeoutMilliseconds); }
                }
                catch
                {
                }
            }
        }

        public void Kill()
        {
            try
            {
                if (!this.process.HasExited)
                {
                    this.process.Kill();
                }
            }
            catch
            {
            }
        }
    }
}
'@
    try {
        Add-Type -TypeDefinition $managedProcessTypeDefinition -ErrorAction Stop
    } catch {
        throw ('The manager could not compile its process helper (Add-Type). Exit codes and log streaming need it. ' + $_.Exception.Message)
    }
}

function Test-RunnerWindowsHost {
    if ($env:OS -eq 'Windows_NT') { return $true }
    try { return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) } catch { return $false }
}

function ConvertTo-ProcessArgumentString {
    <#
    .SYNOPSIS
      Formats an argument array as one Windows command line, following the
      quoting rules used by CreateProcess / .NET ProcessStartInfo.Arguments:
      arguments containing spaces or quotes are wrapped in double quotes, inner
      quotes are escaped with a backslash, and backslashes before a quote (or at
      the end of a quoted argument) are doubled.
    .EXAMPLE
      ConvertTo-ProcessArgumentString @('x','-oC:\my dir\out','has"quote')
      # -> x "-oC:\my dir\out" "has\"quote"
    #>
    param([string[]]$Arguments = @())
    $parts = @()
    foreach ($argument in @($Arguments)) {
        if ($null -eq $argument) { continue }
        $text = [string]$argument
        if ($text.Length -eq 0) { $parts += '""'; continue }
        if ($text -notmatch '[\s"]') { $parts += $text; continue }
        $builder = New-Object System.Text.StringBuilder
        [void]$builder.Append('"')
        $backslashes = 0
        foreach ($character in $text.ToCharArray()) {
            if ($character -eq [char]'\') {
                $backslashes++
                continue
            }
            if ($character -eq [char]'"') {
                if ($backslashes -gt 0) { [void]$builder.Append((('\' * (($backslashes * 2) + 1)) -join '')) }
                else { [void]$builder.Append('\') }
                [void]$builder.Append('"')
                $backslashes = 0
                continue
            }
            if ($backslashes -gt 0) {
                [void]$builder.Append((('\' * $backslashes) -join ''))
                $backslashes = 0
            }
            [void]$builder.Append($character)
        }
        if ($backslashes -gt 0) { [void]$builder.Append((('\' * ($backslashes * 2)) -join '')) }
        [void]$builder.Append('"')
        $parts += $builder.ToString()
    }
    return ($parts -join ' ')
}

function New-ManagedProcessLogPaths {
    <#
    .SYNOPSIS
      Returns unique stdout/stderr file paths for one run.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$LogDirectory
    )
    $safeName = ($Name -replace '[^A-Za-z0-9._-]', '-')
    if (-not $safeName) { $safeName = 'run' }
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmss')
    $baseName = '{0}-{1}-{2}' -f $stamp, $safeName, ([guid]::NewGuid().ToString('N').Substring(0, 6))
    $base = Join-Path $LogDirectory $baseName
    return [pscustomobject]@{
        StdOutPath = ($base + '.out.log')
        StdErrPath = ($base + '.err.log')
        BasePath   = $base
    }
}

function Get-EnginePowerShellPath {
    <#
    .SYNOPSIS
      Locates the PowerShell executable used to run the Windows build engine.
      Windows PowerShell 5.1 is preferred (the engine targets it); pwsh.exe is a
      fallback for hosts without it.
    #>
    $windowsPowerShell = ''
    if ($env:SystemRoot) {
        $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    }
    if ($windowsPowerShell -and (Test-Path -LiteralPath $windowsPowerShell)) { return $windowsPowerShell }
    $command = Get-Command powershell.exe -ErrorAction SilentlyContinue
    if ($command -and $command.Source) { return $command.Source }
    $command = Get-Command pwsh.exe -ErrorAction SilentlyContinue
    if ($command -and $command.Source) { return $command.Source }
    $command = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($command -and $command.Source) { return $command.Source }
    return ''
}

function Start-ManagedProcess {
    <#
    .SYNOPSIS
      Starts a child process and returns a runner object. stdout/stderr are
      copied line by line into the given files while the process runs; the
      underlying .NET System.Diagnostics.Process object (Runner.Process)
      reports the real exit code reliably on Windows PowerShell 5.1 and
      PowerShell 7.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [Parameter(Mandatory = $true)][string]$StdOutPath,
        [Parameter(Mandatory = $true)][string]$StdErrPath,
        [string]$WorkingDirectory = '',
        [hashtable]$Environment = @{},
        [switch]$NoWindow,
        $Tag
    )
    if (-not (Test-Path -LiteralPath $FilePath)) { throw "executable not found: $FilePath" }
    $stdoutFull = [IO.Path]::GetFullPath($StdOutPath)
    $stderrFull = [IO.Path]::GetFullPath($StdErrPath)
    if ($stdoutFull -eq $stderrFull) { throw 'stdout and stderr must be different files' }
    foreach ($path in @($stdoutFull, $stderrFull)) {
        $directory = Split-Path -Parent $path
        if ($directory -and -not (Test-Path -LiteralPath $directory)) {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
        }
    }
    $argumentString = ConvertTo-ProcessArgumentString -Arguments $Arguments

    # The child inherits the environment at Start(). Set the overrides for the
    # duration of the start call only, then restore them (single-threaded UI).
    $savedEnvironment = @{}
    foreach ($key in @($Environment.Keys)) {
        $savedEnvironment[$key] = [Environment]::GetEnvironmentVariable([string]$key)
        [Environment]::SetEnvironmentVariable([string]$key, [string]$Environment[$key])
    }
    try {
        # NOTE: $Host is a read-only automatic variable in PowerShell, hence the name.
        $managedHost = [M2TW.ManagedProcessHost]::Start($FilePath, $argumentString, $WorkingDirectory, $stdoutFull, $stderrFull)
    } finally {
        foreach ($key in @($savedEnvironment.Keys)) {
            [Environment]::SetEnvironmentVariable([string]$key, $savedEnvironment[$key])
        }
    }
    if (-not $managedHost) { throw "could not start process: $FilePath" }
    return [pscustomobject]@{
        Name            = $Name
        FilePath        = $FilePath
        Arguments       = @($Arguments)
        ArgumentString  = $argumentString
        Process         = $managedHost
        StdOutPath      = $stdoutFull
        StdErrPath      = $stderrFull
        StdOutOffset    = [long]0
        StdErrOffset    = [long]0
        StdOutRemainder = ''
        StdErrRemainder = ''
        StartedUtc      = (Get-Date).ToUniversalTime()
        Tag             = $Tag
    }
}

function Read-NewProcessFileLines {
    <#
    .SYNOPSIS
      Reads bytes appended to a redirected output file since the last read and
      returns complete lines (an incomplete trailing line is kept in Remainder).
    #>
    param(
        [string]$Path,
        [long]$Offset = 0,
        [string]$Remainder = '',
        [int]$MaxBytes = 262144
    )
    $result = [pscustomobject]@{
        Lines     = @()
        Offset    = $Offset
        Remainder = $Remainder
    }
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $result }
    try {
        $length = (Get-Item -LiteralPath $Path -ErrorAction Stop).Length
    } catch {
        return $result
    }
    if ($length -lt $Offset) {
        # The file was truncated or replaced; start over.
        $result.Offset = [long]0
        $result.Remainder = ''
        $Offset = 0
        $Remainder = ''
    }
    if ($length -le $Offset) { return $result }
    $count = [int]([Math]::Min([long]($length - $Offset), [long]$MaxBytes))
    $bytes = New-Object byte[] $count
    $stream = $null
    try {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        [void]$stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
        $read = $stream.Read($bytes, 0, $count)
    } catch {
        return $result
    } finally {
        if ($stream) { try { $stream.Dispose() } catch { } }
    }
    if ($read -le 0) { return $result }
    $text = [System.Text.Encoding]::UTF8.GetString($bytes, 0, $read)
    if ($text.IndexOf([char]0xFFFD) -ge 0) {
        # The child wrote in the ANSI/OEM code page; decode again with the host default.
        $text = [System.Text.Encoding]::Default.GetString($bytes, 0, $read)
    }
    $combined = $Remainder + $text
    $parts = [regex]::Split($combined, '\r?\n')
    $completeLines = @()
    if ($parts.Length -gt 1) { $completeLines = @($parts[0..($parts.Length - 2)]) }
    $result.Lines = $completeLines
    $result.Remainder = [string]$parts[$parts.Length - 1]
    $result.Offset = $Offset + $read
    return $result
}

function Read-ManagedProcessOutput {
    <#
    .SYNOPSIS
      Returns the new output lines of a managed process (stderr lines get a
      '[stderr] ' prefix). Call repeatedly from a UI timer while it runs.
    .PARAMETER Flush
      Also emit any unterminated trailing line (used once the process exited).
    #>
    param(
        [Parameter(Mandatory = $true)]$Runner,
        [switch]$Flush
    )
    $lines = @()
    if (-not $Runner) { return [pscustomobject]@{ Lines = @(); StdErrCount = 0 } }

    $stdout = Read-NewProcessFileLines -Path $Runner.StdOutPath -Offset $Runner.StdOutOffset -Remainder $Runner.StdOutRemainder
    $Runner.StdOutOffset = $stdout.Offset
    $Runner.StdOutRemainder = $stdout.Remainder
    foreach ($line in @($stdout.Lines)) { $lines += [string]$line }

    $stderr = Read-NewProcessFileLines -Path $Runner.StdErrPath -Offset $Runner.StdErrOffset -Remainder $Runner.StdErrRemainder
    $Runner.StdErrOffset = $stderr.Offset
    $Runner.StdErrRemainder = $stderr.Remainder
    $stderrCount = 0
    foreach ($line in @($stderr.Lines)) {
        $text = [string]$line
        if ($text -match '\S') {
            $lines += ('[stderr] ' + $text)
            $stderrCount++
        }
    }
    if ($Flush) {
        if ($Runner.StdOutRemainder -and $Runner.StdOutRemainder.Trim()) {
            $lines += [string]$Runner.StdOutRemainder
            $Runner.StdOutRemainder = ''
        }
        if ($Runner.StdErrRemainder -and $Runner.StdErrRemainder.Trim()) {
            $lines += ('[stderr] ' + [string]$Runner.StdErrRemainder)
            $Runner.StdErrRemainder = ''
        }
    }
    return [pscustomobject]@{ Lines = @($lines); StdErrCount = $stderrCount }
}

function Test-ManagedProcessRunning {
    param($Runner)
    if (-not $Runner -or -not $Runner.Process) { return $false }
    $process = $Runner.Process
    try {
        $finishedProperty = $process.PSObject.Properties['IsFinished']
        if ($finishedProperty) { return (-not [bool]$finishedProperty.Value) }
        return (-not $process.HasExited)
    } catch { return $false }
}

function Wait-ManagedProcess {
    <#
    .SYNOPSIS
      Waits up to TimeoutMilliseconds for the process to exit (and for the
      output pumps to flush); returns $true when it is fully finished.
    #>
    param(
        [Parameter(Mandatory = $true)]$Runner,
        [int]$TimeoutMilliseconds = 30000
    )
    if (-not $Runner -or -not $Runner.Process) { return $true }
    $process = $Runner.Process
    try {
        $finishedProperty = $process.PSObject.Properties['IsFinished']
        if ($finishedProperty) {
            if ([bool]$finishedProperty.Value) { return $true }
            $done = $false
            try { $done = [bool]$process.WaitForExit($TimeoutMilliseconds) } catch { $done = $false }
            if (-not $done) { return $false }
            return [bool]$finishedProperty.Value
        }
        # Fallback for a plain .NET Process (should not happen through this module).
        if ($process.HasExited) { return $true }
        $exited = $process.WaitForExit($TimeoutMilliseconds)
        if (-not $exited) { return $false }
        $process.WaitForExit()
        return $true
    } catch { return $false }
}

function Get-ManagedProcessExitCode {
    <#
    .SYNOPSIS
      Real child exit code once the process is fully finished, otherwise $null.
      Returns the correct value on Windows PowerShell 5.1 (the reason this
      module uses System.Diagnostics.Process instead of Start-Process).
    #>
    param($Runner)
    if (-not $Runner -or -not $Runner.Process) { return $null }
    $process = $Runner.Process
    try {
        $finishedProperty = $process.PSObject.Properties['IsFinished']
        if ($finishedProperty) {
            if (-not [bool]$finishedProperty.Value) { return $null }
            return [int]$process.ExitCode
        }
        if (-not $process.HasExited) { return $null }
        return [int]$process.ExitCode
    } catch { return $null }
}

function Stop-ManagedProcess {
    <#
    .SYNOPSIS
      Cancels a managed process and, on Windows, its child tree (MSBuild etc.).
    #>
    param(
        [Parameter(Mandatory = $true)]$Runner,
        [int]$TimeoutMilliseconds = 10000
    )
    if (-not $Runner -or -not $Runner.Process) { return }
    $process = $Runner.Process
    try {
        if ($process.HasExited) { return }
    } catch { return }
    $processId = $null
    try { $processId = $process.Id } catch { $processId = $null }
    if ($processId -and (Test-RunnerWindowsHost)) {
        $taskkill = Get-Command taskkill.exe -ErrorAction SilentlyContinue
        if ($taskkill -and $taskkill.Source) {
            try {
                & $taskkill.Source /PID $processId /T /F 2>&1 | Out-Null
            } catch { }
        }
    }
    try {
        if (-not $process.HasExited) {
            $process.Kill()
        }
    } catch { }
    try {
        if (-not $process.WaitForExit($TimeoutMilliseconds)) { $process.Kill() }
    } catch { }
}

function Get-RunnerCapturedText {
    <#
    .SYNOPSIS
      Reads the full captured stdout (and optionally stderr) of a finished run.
      Used for short successful commands (git ls-remote output).
    #>
    param(
        [Parameter(Mandatory = $true)]$Runner,
        [switch]$IncludeStdErr
    )
    $parts = @()
    foreach ($path in @($Runner.StdOutPath)) {
        if ($path -and (Test-Path -LiteralPath $path)) {
            try { $parts += [string](Get-Content -LiteralPath $path -Raw -ErrorAction SilentlyContinue) } catch { }
        }
    }
    if ($IncludeStdErr -and $Runner.StdErrPath -and (Test-Path -LiteralPath $Runner.StdErrPath)) {
        try {
            $stderrText = [string](Get-Content -LiteralPath $Runner.StdErrPath -Raw -ErrorAction SilentlyContinue)
            if ($stderrText -and $stderrText.Trim()) { $parts += $stderrText }
        } catch { }
    }
    return ($parts -join "`r`n")
}

function Start-EngineScriptProcess {
    <#
    .SYNOPSIS
      Starts one of the pipeline PowerShell scripts (the provisioner) in a child
      Windows PowerShell with the given script arguments.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$ScriptArguments = @(),
        [Parameter(Mandatory = $true)][string]$StdOutPath,
        [Parameter(Mandatory = $true)][string]$StdErrPath,
        [string]$WorkingDirectory = '',
        [hashtable]$Environment = @{},
        $Tag
    )
    if (-not (Test-Path -LiteralPath $ScriptPath)) { throw "script not found: $ScriptPath" }
    $powerShell = Get-EnginePowerShellPath
    if (-not $powerShell) { throw 'no PowerShell executable found to run the build engine' }
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + @($ScriptArguments)
    return Start-ManagedProcess -Name $Name -FilePath $powerShell -Arguments $arguments `
        -StdOutPath $StdOutPath -StdErrPath $StdErrPath -WorkingDirectory $WorkingDirectory `
        -Environment $Environment -Tag $Tag
}

function Invoke-CapturedProcess {
    <#
    .SYNOPSIS
      Runs a short command to completion with a timeout and returns its exit
      code, stdout and stderr. Returns a result object; when AllowedExitCodes is
      set and the exit code is not in it, throws.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = '',
        [int]$TimeoutSeconds = 120,
        [hashtable]$Environment = @{},
        [int[]]$AllowedExitCodes = @()
    )
    $base = Join-Path ([IO.Path]::GetTempPath()) ('m2tw-capture-' + [guid]::NewGuid().ToString('N'))
    $stdoutPath = "$base.out.log"
    $stderrPath = "$base.err.log"
    try {
        $runner = Start-ManagedProcess -Name 'capture' -FilePath $FilePath -Arguments $Arguments `
            -StdOutPath $stdoutPath -StdErrPath $stderrPath -WorkingDirectory $WorkingDirectory -Environment $Environment
        $exited = Wait-ManagedProcess -Runner $runner -TimeoutMilliseconds ([Math]::Max(1, $TimeoutSeconds) * 1000)
        if (-not $exited) { Stop-ManagedProcess -Runner $runner | Out-Null }
        $exitCode = Get-ManagedProcessExitCode -Runner $runner
        $stdout = ''
        $stderr = ''
        if (Test-Path -LiteralPath $stdoutPath) { try { $stdout = [string](Get-Content -LiteralPath $stdoutPath -Raw -ErrorAction SilentlyContinue) } catch { } }
        if (Test-Path -LiteralPath $stderrPath) { try { $stderr = [string](Get-Content -LiteralPath $stderrPath -Raw -ErrorAction SilentlyContinue) } catch { } }
        $result = [pscustomobject]@{
            FilePath       = $FilePath
            ArgumentString = $runner.ArgumentString
            ExitCode       = $exitCode
            TimedOut       = (-not $exited)
            StdOut         = $stdout
            StdErr         = $stderr
        }
        if (@($AllowedExitCodes).Count -gt 0) {
            if (($exitCode -eq $null) -or (@($AllowedExitCodes) -notcontains [int]$exitCode)) {
                throw ("command failed (exit {0}): {1} {2}`n{3}" -f $exitCode, $FilePath, $result.ArgumentString, $result.StdErr)
            }
        }
        return $result
    } finally {
        foreach ($path in @($stdoutPath, $stderrPath)) {
            try { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force } } catch { }
        }
    }
}
