"""Web terminal: PTY on the server (or in a container) via WebSocket."""
import asyncio
import codecs
import json
import os
import re
import signal

from fastapi import APIRouter, WebSocket, WebSocketDisconnect

import core

router = APIRouter()

CONTAINER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$")


def _spawn(container, cwd, cols, rows):
    import fcntl
    import pty
    import struct
    import termios

    if container:
        argv = ["docker", "exec", "-it", "-e", "TERM=xterm-256color", container, "sh", "-c",
                "if command -v bash >/dev/null 2>&1; then exec bash; else exec sh; fi"]
    else:
        shell = os.environ.get("SHELL") or "/bin/bash"
        if not os.path.exists(shell):
            shell = "/bin/sh"
        argv = [shell, "-l"]
    env = dict(os.environ)
    env.update(TERM="xterm-256color", COLORTERM="truecolor", HOME=env.get("HOME") or "/root")
    env.setdefault("LANG", "C.UTF-8")
    pid, fd = pty.fork()
    if pid == 0:  # gyermekfolyamat
        try:
            if cwd and os.path.isdir(cwd):
                os.chdir(cwd)
            elif os.path.isdir(env["HOME"]):
                os.chdir(env["HOME"])
            os.execvpe(argv[0], argv, env)
        finally:
            os._exit(1)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    return pid, fd


def _resize(fd, cols, rows):
    import fcntl
    import struct
    import termios
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))


@router.websocket("/api/terminal/ws")
async def terminal_ws(ws: WebSocket):
    await ws.accept()
    if not core.IS_LINUX:
        await ws.send_text("The terminal is only available on Linux.")
        await ws.close()
        return
    container = ws.query_params.get("container") or ""
    if container and not CONTAINER_RE.match(container):
        await ws.close(code=4400)
        return
    cwd = ws.query_params.get("cwd") or ""
    try:
        cols = max(10, min(int(ws.query_params.get("cols", 100)), 500))
        rows = max(5, min(int(ws.query_params.get("rows", 30)), 200))
    except ValueError:
        cols, rows = 100, 30

    loop = asyncio.get_event_loop()
    try:
        pid, fd = _spawn(container, cwd, cols, rows)
    except Exception as e:
        await ws.send_text("Failed to start the terminal: %s" % e)
        await ws.close()
        return

    queue = asyncio.Queue()
    decoder = codecs.getincrementaldecoder("utf-8")("replace")

    def on_readable():
        try:
            data = os.read(fd, 65536)
        except OSError:
            data = b""
        if not data:
            loop.remove_reader(fd)
            queue.put_nowait(None)
        else:
            queue.put_nowait(data)

    loop.add_reader(fd, on_readable)

    async def pump_out():
        while True:
            data = await queue.get()
            if data is None:
                break
            # multiple items merged into fewer messages
            chunks = [data]
            while not queue.empty() and len(chunks) < 64:
                nxt = queue.get_nowait()
                if nxt is None:
                    queue.put_nowait(None)
                    break
                chunks.append(nxt)
            await ws.send_text(decoder.decode(b"".join(chunks)))
        try:
            await ws.send_text("Session has ended")
            await ws.close()
        except Exception:
            pass

    out_task = asyncio.ensure_future(pump_out())
    try:
        while True:
            msg = await ws.receive_text()
            try:
                m = json.loads(msg)
            except ValueError:
                continue
            if m.get("t") == "i":
                data = str(m.get("d", "")).encode("utf-8")
                while data:
                    try:
                        n = os.write(fd, data)
                    except BlockingIOError:
                        await asyncio.sleep(0.01)
                        continue
                    except OSError:
                        data = b""
                        break
                    data = data[n:]
            elif m.get("t") == "r":
                try:
                    _resize(fd, max(10, min(int(m.get("c", 80)), 500)), max(5, min(int(m.get("r", 24)), 200)))
                except (ValueError, OSError):
                    pass
    except (WebSocketDisconnect, RuntimeError):
        pass
    finally:
        try:
            loop.remove_reader(fd)
        except Exception:
            pass
        out_task.cancel()
        for sig in (signal.SIGHUP, signal.SIGTERM):
            try:
                os.kill(pid, sig)
            except OSError:
                break
        try:
            os.close(fd)
        except OSError:
            pass

        def reap():
            import time
            for _ in range(30):
                try:
                    done, _status = os.waitpid(pid, os.WNOHANG)
                except ChildProcessError:
                    return
                if done:
                    return
                time.sleep(0.1)
            try:
                os.kill(pid, signal.SIGKILL)
                os.waitpid(pid, 0)
            except OSError:
                pass

        await loop.run_in_executor(None, reap)
