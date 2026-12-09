"""Subprocess helpers: one-shot captures and a cancellable streaming runner.

Pieces exposed here:

* :func:`run_capture` — synchronous ``subprocess.run`` wrapper returning a
  :class:`CommandResult`.  Used for short probes and by background workers.
  ``stdin_text`` feeds a secret (e.g. a GitHub token) to the child's **stdin
  only**; it is never placed in argv or the environment.
* :class:`StreamingRunner` — Qt integration around ``QProcess`` whose output is
  emitted line/chunk by chunk into a log widget; :meth:`StreamingRunner.stop`
  terminates (then kills) a running child.
* :class:`AsyncCall` — ``QThread`` wrapper so a blocking capture never freezes
  the GUI event loop.
* :class:`AsyncTask` — generic ``QThread`` wrapper for a callable that returns
  a result off the GUI thread (used by the GitHub sign-in dialog for API calls
  and the token store); exceptions become a :class:`TaskError`.

The GUI never runs a child with a shell; every command is an argv list.
"""

from __future__ import annotations

import os
import shlex
import subprocess
import sys

from PyQt5.QtCore import QObject, QProcess, QProcessEnvironment, QThread, QTimer, pyqtSignal


# ---------------------------------------------------------------------------
# one-shot capture
# ---------------------------------------------------------------------------
class CommandResult:
    """Outcome of one captured command."""

    def __init__(self, argv, returncode: int = -1, stdout: str = '',
                 stderr: str = '', timed_out: bool = False,
                 error: str = ''):
        self.argv = [str(item) for item in argv]
        self.returncode = returncode
        self.stdout = stdout or ''
        self.stderr = stderr or ''
        self.timed_out = timed_out
        self.error = error or ''

    @property
    def ok(self) -> bool:
        return self.returncode == 0 and not self.timed_out and not self.error

    @property
    def output(self) -> str:
        return self.stdout if self.stdout else self.stderr

    def tail(self, lines: int = 12, chars: int = 4000) -> str:
        text = (self.stderr or self.stdout or self.error or '').strip()
        if not text:
            return ''
        tail = '\n'.join(text.splitlines()[-lines:])
        return tail[-chars:]

    def describe(self) -> str:
        """One-line human summary used in status labels."""
        if self.error:
            return self.error
        if self.timed_out:
            return 'command timed out'
        if self.ok:
            return 'ok'
        detail = self.tail(lines=2).replace('\n', ' ').strip()
        return 'exit %s%s' % (self.returncode, (': ' + detail) if detail else '')

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<CommandResult rc=%s ok=%s>' % (self.returncode, self.ok)


def merge_env(env_extra: dict | None = None) -> dict[str, str]:
    """Current environment plus *env_extra* (string values)."""
    env = os.environ.copy()
    for key, value in (env_extra or {}).items():
        if value is None:
            continue
        env[str(key)] = str(value)
    return env


def run_capture(argv, env_extra: dict | None = None, cwd: str | None = None,
                timeout: float = 60.0, stdin_text: str | None = None) -> CommandResult:
    """Run *argv* with no shell, capture stdout/stderr, never raise.

    ``stdin_text`` is written to the child's stdin (e.g. a token for
    ``gh auth login --with-token``) and is **never** echoed into argv, the
    environment, :class:`CommandResult` or error text.
    """
    argv = [str(item) for item in argv]
    if not argv:
        return CommandResult(argv, error='empty command')
    run_kwargs: dict = dict(
        cwd=cwd,
        env=merge_env(env_extra),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors='replace',
        timeout=timeout,
    )
    if stdin_text is None:
        run_kwargs['stdin'] = subprocess.DEVNULL
    else:
        # input= keeps the secret out of the OS argv and the environment.
        run_kwargs['input'] = str(stdin_text)
    try:
        completed = subprocess.run(argv, **run_kwargs)
    except FileNotFoundError as exc:
        return CommandResult(argv, returncode=127,
                             error='command not found: %s' % exc.filename)
    except PermissionError as exc:
        return CommandResult(argv, returncode=126,
                             error='permission denied: %s' % exc.filename)
    except subprocess.TimeoutExpired as exc:
        stdout = _decode(exc.stdout)
        stderr = _decode(exc.stderr)
        return CommandResult(argv, returncode=-9, stdout=stdout, stderr=stderr,
                             timed_out=True)
    except OSError as exc:
        return CommandResult(argv, returncode=126, error=str(exc))
    finally:
        run_kwargs.pop('input', None)
    return CommandResult(argv, returncode=completed.returncode,
                         stdout=completed.stdout or '',
                         stderr=completed.stderr or '')


def _decode(value) -> str:
    if value is None:
        return ''
    if isinstance(value, bytes):
        return value.decode('utf-8', 'replace')
    return str(value)


def describe_argv(argv) -> str:
    try:
        return shlex.join([str(item) for item in argv])
    except Exception:  # pragma: no cover
        return ' '.join(str(item) for item in argv)


# ---------------------------------------------------------------------------
# Qt streaming runner
# ---------------------------------------------------------------------------
class StreamingRunner(QObject):
    """Run one child process, streaming its merged output to the GUI.

    Signals:
        started()             the child was started
        output(str)           a chunk of merged stdout/stderr
        finished(int)         exit code (``-1`` = failed to start)
        failed(str)           human-readable failure message
    """

    started = pyqtSignal()
    output = pyqtSignal(str)
    finished = pyqtSignal(int)
    failed = pyqtSignal(str)

    #: Grace period between SIGTERM and SIGKILL when the user hits Stop.
    kill_grace_ms = 4000

    def __init__(self, parent=None):
        super().__init__(parent)
        self._process: QProcess | None = None
        self._argv: list[str] = []
        self._stop_requested = False
        self._kill_timer: QTimer | None = None
        self._finished_emitted = False

    # -- state ------------------------------------------------------------
    @property
    def command(self) -> list[str]:
        return list(self._argv)

    def is_running(self) -> bool:
        return (self._process is not None
                and self._process.state() == QProcess.Running)

    # -- control ----------------------------------------------------------
    def start(self, argv, env_extra: dict | None = None, cwd: str | None = None) -> bool:
        if self.is_running():
            self.failed.emit('a command is already running')
            return False
        argv = [str(item) for item in argv]
        if not argv:
            self.failed.emit('empty command')
            return False
        self._argv = argv
        self._stop_requested = False
        self._finished_emitted = False

        process = QProcess(self)
        process.setProgram(argv[0])
        process.setArguments(argv[1:])
        process.setProcessChannelMode(QProcess.MergedChannels)
        if cwd:
            process.setWorkingDirectory(cwd)
        environment = QProcessEnvironment.systemEnvironment()
        for key, value in (env_extra or {}).items():
            if value is not None:
                environment.insert(str(key), str(value))
        process.setProcessEnvironment(environment)

        process.readyReadStandardOutput.connect(self._flush_output)
        process.finished.connect(self._on_finished)
        process.errorOccurred.connect(self._on_error)
        self._process = process
        process.start()
        self.started.emit()
        return True

    def stop(self) -> bool:
        """Ask the child to exit; escalate to kill after a grace period."""
        if not self.is_running():
            return False
        self._stop_requested = True
        self._process.terminate()
        timer = QTimer(self)
        timer.setSingleShot(True)
        timer.setInterval(self.kill_grace_ms)
        timer.timeout.connect(self._force_kill)
        timer.start()
        self._kill_timer = timer
        return True

    def _force_kill(self) -> None:
        if self.is_running():
            self._process.kill()

    # -- QProcess slots ---------------------------------------------------
    def _flush_output(self) -> None:
        if self._process is None:
            return
        chunk = bytes(self._process.readAllStandardOutput())
        if chunk:
            self.output.emit(chunk.decode('utf-8', 'replace'))

    def _on_finished(self, exit_code: int, exit_status) -> None:
        self._flush_output()
        if self._kill_timer is not None:
            self._kill_timer.stop()
            self._kill_timer = None
        if self._finished_emitted:
            return
        self._finished_emitted = True
        if exit_status == QProcess.CrashExit and self._stop_requested:
            exit_code = 130
        elif exit_status == QProcess.CrashExit:
            exit_code = -1
        self._process = None
        self.finished.emit(int(exit_code))

    def _on_error(self, error) -> None:
        if error == QProcess.FailedToStart:
            self._finished_emitted = True
            self._process = None
            message = 'failed to start %s' % describe_argv(self._argv)
            self.failed.emit(message)
            self.finished.emit(-1)
            return
        self.failed.emit('process error: %s' % error)


# ---------------------------------------------------------------------------
# background one-shot call
# ---------------------------------------------------------------------------
class AsyncCall(QThread):
    """Run :func:`run_capture` off the GUI thread; emits :attr:`completed`.

    The caller must keep a reference to the thread until ``completed`` fires
    (the GUI keeps them in a list and drops them in the handler).
    """

    completed = pyqtSignal(object)

    def __init__(self, argv, env_extra: dict | None = None,
                 cwd: str | None = None, timeout: float = 60.0, parent=None):
        super().__init__(parent)
        self._argv = [str(item) for item in argv]
        self._env_extra = dict(env_extra or {})
        self._cwd = cwd
        self._timeout = timeout
        self.result: CommandResult | None = None

    @property
    def argv(self) -> list[str]:
        return list(self._argv)

    def run(self) -> None:  # noqa: D401 - QThread entry point
        try:
            self.result = run_capture(self._argv, self._env_extra, self._cwd,
                                      self._timeout)
        except Exception as exc:  # pragma: no cover - defensive
            self.result = CommandResult(self._argv, error='internal error: %s' % exc)
        self.completed.emit(self.result)


# ---------------------------------------------------------------------------
# background callable
# ---------------------------------------------------------------------------
class TaskError:
    """Safe failure wrapper emitted by :class:`AsyncTask` instead of raising.

    ``message`` is a short, displayable string; callers that handle secrets
    must still redact it defensively.
    """

    def __init__(self, message: str = 'the operation failed'):
        self.message = str(message or 'the operation failed')[:400]

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<TaskError %r>' % self.message


class AsyncTask(QThread):
    """Run an arbitrary callable off the GUI thread; emits :attr:`completed`.

    The callable's return value is emitted as-is; an exception becomes a
    :class:`TaskError` so the GUI never sees an unhandled thread crash.
    Callers keep a reference to the task until ``completed`` fires.
    """

    completed = pyqtSignal(object)

    def __init__(self, func, parent=None):
        super().__init__(parent)
        self._func = func

    def run(self) -> None:  # noqa: D401 - QThread entry point
        func, self._func = self._func, None
        try:
            result = func()
        except Exception as exc:
            result = TaskError(str(exc))
        self.completed.emit(result)


def python_version_string() -> str:
    return sys.version.split()[0]
