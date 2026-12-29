"""Windows: every program this process starts from now on ends with it, however it ends (also when it is killed). Elsewhere: nothing.

    import child_job
    child_job.end_children_with_me()

The process puts itself into a job object of its own that ends all its members once the last handle to it closes; the only handle is
this process's. Programs a member starts are members too. (A member may still start one outside with CREATE_BREAKAWAY_FROM_JOB.)"""
from __future__ import annotations

import ctypes
import os

KILL_ON_JOB_CLOSE, BREAKAWAY_OK = 0x2000, 0x0800
EXTENDED_LIMITS = 9
_job = None  # held for as long as the process lives


class _Basic(ctypes.Structure):
    _fields_ = [("process_time", ctypes.c_longlong), ("job_time", ctypes.c_longlong), ("flags", ctypes.c_ulong), ("min_set", ctypes.c_size_t),
                ("max_set", ctypes.c_size_t), ("active", ctypes.c_ulong), ("affinity", ctypes.c_size_t), ("priority", ctypes.c_ulong),
                ("scheduling", ctypes.c_ulong)]


class _Extended(ctypes.Structure):
    _fields_ = [("basic", _Basic), ("io", ctypes.c_ulonglong * 6), ("process_memory", ctypes.c_size_t), ("job_memory", ctypes.c_size_t),
                ("peak_process", ctypes.c_size_t), ("peak_job", ctypes.c_size_t)]


def end_children_with_me() -> bool:
    """False when Windows would not (then nothing changed)."""
    global _job
    if os.name != "nt":
        return False
    if _job is not None:
        return True
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateJobObjectW.restype = ctypes.c_void_p
    k.GetCurrentProcess.restype = ctypes.c_void_p
    k.SetInformationJobObject.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, ctypes.c_ulong]
    k.AssignProcessToJobObject.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    k.CloseHandle.argtypes = [ctypes.c_void_p]
    job = k.CreateJobObjectW(None, None)
    if not job:
        return False
    limits = _Extended()
    limits.basic.flags = KILL_ON_JOB_CLOSE | BREAKAWAY_OK
    if k.SetInformationJobObject(job, EXTENDED_LIMITS, ctypes.byref(limits), ctypes.sizeof(limits)) \
            and k.AssignProcessToJobObject(job, k.GetCurrentProcess()):
        _job = job
        return True
    k.CloseHandle(job)
    return False
